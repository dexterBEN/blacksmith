using System.Net;
using Blacksmith.Application.Exceptions;
using Google;
using Google.Api.Gax;
using Google.Apis.Storage.v1.Data;
using Google.Cloud.Storage.V1;
using Providers.GoogleCloud;
using Xunit;
using GcsObject = Google.Apis.Storage.v1.Data.Object;

namespace Blacksmith.IntegrationTests;

public sealed class CloudStorageObjectListingTests
{
    [Theory]
    [InlineData(0)][InlineData(1)][InlineData(2)]
    public async Task Exactly_one_natural_page_is_consumed_and_disposed_even_if_it_is_short_or_empty(int count)
    {
        var source = new Source { Page = new() {
            Items = Enumerable.Range(0, count).Select(_ => Object()).ToArray(), NextPageToken = "next-raw"
        }};
        var client = new Client(source); var context = StorageObjectCursorTests.Context();
        var page = await new GoogleCloudStorageService(client, (_, _) => throw new InvalidOperationException())
            .ListAsync(context.Target, context.Prefix, 2, "previous-raw", default);
        Assert.Equal(count, page.Objects.Count); Assert.Equal("next-raw", page.ProviderPageToken);
        Assert.Equal(context.Target.Bucket.BucketName, client.Bucket); Assert.Equal(context.Prefix, client.Prefix);
        Assert.Equal(2, client.Options!.PageSize); Assert.Equal("previous-raw", client.Options.PageToken);
        Assert.Equal(false, client.Options.Versions); Assert.Equal(false, client.Options.SoftDeletedOnly);
        Assert.Null(client.Options.Delimiter); Assert.Equal(1, source.Moves); Assert.True(source.Disposed);
        foreach (var item in page.Objects)
        {
            Assert.Equal("文档/ x +%#? /", item.Name); Assert.Equal(15240, item.SizeBytes);
            Assert.Equal("application/pdf", item.ContentType); Assert.Equal("9007199254740993", item.Generation);
            Assert.Equal(new DateTimeOffset(2027, 1, 2, 12, 0, 0, TimeSpan.Zero), item.UpdatedAt);
        }
        Assert.Equal(0, client.Writes);
    }

    [Fact]
    public async Task Empty_null_items_and_nullable_metadata_are_not_fabricated()
    {
        var source = new Source { Page = new() };
        var provider = new GoogleCloudStorageService(new Client(source), (_, _) => throw new InvalidOperationException());
        var empty = await provider.ListAsync(StorageObjectCursorTests.Context().Target, "", 50, null, default);
        Assert.Empty(empty.Objects); Assert.Null(empty.ProviderPageToken);
        source = new() { Page = new() { Items = [new() { Name = " a ", Size = 0, Generation = 1 }] } };
        provider = new(new Client(source), (_, _) => throw new InvalidOperationException());
        var item = Assert.Single((await provider.ListAsync(StorageObjectCursorTests.Context().Target, "", 50, null, default)).Objects);
        Assert.Equal(" a ", item.Name); Assert.Null(item.ContentType); Assert.Null(item.UpdatedAt);
    }

    [Theory]
    [InlineData(403, true, 403, "provider_access_denied")][InlineData(404, false, 404, "bucket_not_found")]
    [InlineData(429, false, 503, "provider_unavailable")][InlineData(503, false, 503, "provider_unavailable")]
    [InlineData(401, false, 503, "provider_unavailable")]
    [InlineData(400, true, 400, "invalid_page_token")][InlineData(400, false, 503, "provider_unavailable")]
    public async Task Provider_failures_are_sanitized_and_cursor_rejection_is_distinct_from_a_bad_first_request(
        int status, bool cursor, int expected, string code)
    {
        var source = new Source { Error = new GoogleApiException("storage", "credentials/private-token") { HttpStatusCode = (HttpStatusCode)status } };
        var error = await Assert.ThrowsAsync<ResourceConflictException>(() => new GoogleCloudStorageService(new Client(source), (_, _) => throw new InvalidOperationException())
            .ListAsync(StorageObjectCursorTests.Context().Target, "", 50, cursor ? "private-token" : null, default));
        Assert.Equal(expected, error.Status); Assert.Equal(code, error.Code);
        Assert.DoesNotContain("private-token", error.Message); Assert.True(source.Disposed);
    }

    [Fact]
    public async Task Cancellation_is_forwarded_to_retrieval_and_disposes_the_iterator()
    {
        var entered = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var source = new Source { BeforeMove = ct => { entered.SetResult(); return Task.Delay(Timeout.Infinite, ct); } };
        using var cancellation = new CancellationTokenSource();
        var listing = new GoogleCloudStorageService(new Client(source), (_, _) => throw new InvalidOperationException())
            .ListAsync(StorageObjectCursorTests.Context().Target, "", 50, null, cancellation.Token);
        await entered.Task.WaitAsync(TimeSpan.FromSeconds(5)); cancellation.Cancel();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => listing);
        Assert.Equal(cancellation.Token, source.Token); Assert.Equal(1, source.Moves); Assert.True(source.Disposed);
    }

    [Theory]
    [InlineData("generation")][InlineData("size")][InlineData("name")][InlineData("overfull")]
    public async Task Incomplete_or_unbounded_provider_metadata_is_rejected(string invalid)
    {
        var item = Object();
        if (invalid == "generation") item.Generation = 0;
        if (invalid == "size") item.Size = null;
        if (invalid == "name") item.Name = null;
        var source = new Source { Page = new() { Items = invalid == "overfull" ? [item, item] : [item] } };
        Assert.Equal(503, (await Assert.ThrowsAsync<ResourceConflictException>(() =>
            new GoogleCloudStorageService(new Client(source), (_, _) => throw new InvalidOperationException())
                .ListAsync(StorageObjectCursorTests.Context().Target, "", 1, null, default))).Status);
        Assert.True(source.Disposed);
    }

    private static GcsObject Object() => new() { Name = "文档/ x +%#? /", Size = 15240, ContentType = "application/pdf",
        Generation = 9007199254740993, UpdatedDateTimeOffset = new(2027, 1, 2, 14, 0, 0, TimeSpan.FromHours(2)) };
    private sealed class Client(Source source) : StorageClient
    {
        public string? Bucket { get; private set; }
        public string? Prefix { get; private set; }
        public ListObjectsOptions? Options { get; private set; }
        public int Writes { get; private set; }
        public override PagedAsyncEnumerable<Objects, GcsObject> ListObjectsAsync(string bucket, string? prefix = null, ListObjectsOptions? options = null)
        { Bucket = bucket; Prefix = prefix; Options = options; return source; }
        public override Task<Bucket> CreateBucketAsync(string projectId, Bucket bucket, CreateBucketOptions? options = null, CancellationToken cancellationToken = default)
        { Writes++; throw new InvalidOperationException("Listing attempted a cloud write"); }
        public override Task DeleteBucketAsync(string bucket, DeleteBucketOptions? options = null, CancellationToken cancellationToken = default)
        { Writes++; throw new InvalidOperationException("Listing attempted a cloud write"); }
    }
    private sealed class Source : PagedAsyncEnumerable<Objects, GcsObject>, IAsyncEnumerable<Objects>, IAsyncEnumerator<Objects>
    {
        public Objects Page { get; set; } = new();
        public Exception? Error { get; init; }
        public Func<CancellationToken, Task>? BeforeMove { get; init; }
        public int Moves { get; private set; }
        public bool Disposed { get; private set; }
        public CancellationToken Token { get; private set; }
        public Objects Current => Page;
        public override IAsyncEnumerable<Objects> AsRawResponses() => this;
        IAsyncEnumerator<Objects> IAsyncEnumerable<Objects>.GetAsyncEnumerator(CancellationToken cancellationToken)
        { Token = cancellationToken; return this; }
        public async ValueTask<bool> MoveNextAsync()
        {
            Moves++; Assert.Equal(1, Moves); // A second page exists but must never be requested.
            if (BeforeMove is not null) await BeforeMove(Token);
            Token.ThrowIfCancellationRequested(); if (Error is not null) throw Error;
            return true;
        }
        public ValueTask DisposeAsync() { Disposed = true; return ValueTask.CompletedTask; }
    }
}
