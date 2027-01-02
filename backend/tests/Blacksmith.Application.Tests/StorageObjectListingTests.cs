using Blacksmith.Application.DTOs;
using Blacksmith.Application.Exceptions;
using Blacksmith.Application.Interfaces;
using Blacksmith.Application.Services;
using Blacksmith.TestSupport;
using Xunit;

namespace Blacksmith.Application.Tests;

public sealed class StorageObjectListingTests
{
    private readonly ObjectAccessFixture _fixture = new();
    private readonly RecordingObjectLister _provider = new();
    private readonly Cursors _cursors = new();
    private StorageObjectListing Listing => new(_fixture.Access(), _provider, _cursors);

    [Theory]
    [InlineData(null, 50)][InlineData("", 50)][InlineData("文档/ +%#? /", 1)][InlineData(" x ", 200)]
    public async Task Effective_options_exact_metadata_and_precision_are_preserved(string? prefix, int size)
    {
        var metadata = new StorageObjectMetadata("文档/ +%#? /", 15240, null, null, "9007199254740993");
        _provider.Pages.Enqueue(new([metadata], null));
        var page = await Listing.ListAsync(_fixture.Resource.Id, new(prefix, size), default);
        Assert.Equal(metadata, Assert.Single(page.Objects)); Assert.Null(page.NextPageToken);
        Assert.Equal(prefix ?? "", _provider.Prefix); Assert.Equal(size, _provider.PageSize);
        Assert.Equal(_fixture.Resource.Id, _provider.Target!.Bucket.ResourceId);
        Assert.Equal(_fixture.Resource.Deployments.Single().Id, _provider.Target.DeploymentId);
        Assert.True(_provider.Token.CanBeCanceled); Assert.True(_fixture.LastLease!.Released);
    }

    [Theory]
    [InlineData(0)][InlineData(-1)][InlineData(201)]
    public async Task Invalid_page_sizes_do_not_admit_or_call_provider(int size)
    {
        var error = await Assert.ThrowsAsync<ResourceConflictException>(() => Listing.ListAsync(_fixture.Resource.Id, new(PageSize: size), default));
        Assert.Equal("invalid_object_listing", error.Code); Assert.Equal(400, error.Status);
        Assert.Equal(0, _fixture.Acquisitions); Assert.Equal(0, _provider.Calls);
    }

    [Theory]
    [InlineData("prefix")][InlineData("utf8-prefix")][InlineData("surrogate")][InlineData("newline")]
    [InlineData("oversized-token")][InlineData("empty-token")][InlineData("malformed-token")]
    public async Task Syntax_and_lengths_fail_before_admission(string invalid)
    {
        var request = invalid switch {
            "prefix" => new StorageObjectListRequest(new string('a', 1025)),
            "utf8-prefix" => new(new string('文', 342)),
            "surrogate" => new("\ud800"), "newline" => new("x\ny"),
            "oversized-token" => new(PageToken: new string('a', 8193)),
            "empty-token" => new(PageToken: ""), _ => new(PageToken: "raw+provider=")
        };
        Assert.Equal(400, (await Assert.ThrowsAsync<ResourceConflictException>(() => Listing.ListAsync(_fixture.Resource.Id, request, default))).Status);
        Assert.Equal(0, _fixture.Acquisitions); Assert.Equal(0, _provider.Calls);
    }

    [Theory]
    [InlineData(0)][InlineData(1)][InlineData(2)]
    public async Task Empty_short_and_full_pages_retain_actual_provider_continuation(int count)
    {
        var objects = Enumerable.Range(0, count).Select(i => new StorageObjectMetadata($"object-{i}", i, null, null, "1")).ToArray();
        _provider.Pages.Enqueue(new(objects, "private-provider-cursor"));
        _provider.Pages.Enqueue(new([], null));
        var first = await Listing.ListAsync(_fixture.Resource.Id, new(PageSize: 2), default);
        Assert.Equal(count, first.Objects.Count); Assert.Equal("protected", first.NextPageToken);
        Assert.Equal("private-provider-cursor", _cursors.Raw);
        var second = await Listing.ListAsync(_fixture.Resource.Id, new("", 2, first.NextPageToken), default);
        Assert.Empty(second.Objects); Assert.Null(second.NextPageToken); Assert.Equal("private-provider-cursor", _provider.RawToken);
        Assert.Equal(2, _fixture.Verifications); Assert.Equal(2, _provider.Calls);
    }

    [Fact]
    public async Task Contextual_cursor_is_checked_inside_admission_before_listing()
    {
        _cursors.Reject = true;
        var error = await Assert.ThrowsAsync<ResourceConflictException>(() => Listing.ListAsync(_fixture.Resource.Id, new(PageToken: "protected"), default));
        Assert.Equal("invalid_page_token", error.Code); Assert.Equal(1, _fixture.Verifications);
        Assert.Equal(0, _provider.Calls); Assert.True(_fixture.LastLease!.Released);
    }

    [Fact]
    public async Task Ineligible_resource_never_reaches_lister()
    {
        _fixture.Resource.Revision++;
        Assert.Equal("resource_not_eligible", (await Assert.ThrowsAsync<ResourceConflictException>(() =>
            Listing.ListAsync(_fixture.Resource.Id, new(), default))).Code);
        Assert.Equal(0, _provider.Calls); Assert.True(_fixture.LastLease!.Released);
    }

    [Fact]
    public async Task Awaited_provider_cancellation_and_failure_release_admission_without_success()
    {
        using var request = new CancellationTokenSource();
        _provider.BeforeReturn = ct => {
            Assert.False(_fixture.LastLease!.Released); Assert.NotEqual(request.Token, ct);
            request.Cancel(); return Task.Delay(Timeout.Infinite, ct);
        };
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => Listing.ListAsync(_fixture.Resource.Id, new(), request.Token));
        Assert.True(_fixture.LastLease!.Released);
        _provider.BeforeReturn = _ => throw new ResourceConflictException("provider_unavailable", "safe", 503);
        Assert.Equal(503, (await Assert.ThrowsAsync<ResourceConflictException>(() => Listing.ListAsync(_fixture.Resource.Id, new(), default))).Status);
        Assert.True(_fixture.LastLease!.Released);
    }

    [Fact]
    public async Task An_overfull_provider_page_is_not_returned_as_success()
    {
        _provider.Pages.Enqueue(new([new("a", 0, null, null, "1"), new("b", 0, null, null, "2")], null));
        Assert.Equal(503, (await Assert.ThrowsAsync<ResourceConflictException>(() => Listing.ListAsync(_fixture.Resource.Id, new(PageSize: 1), default))).Status);
        Assert.True(_fixture.LastLease!.Released);
    }

    private sealed class Cursors : IStorageObjectCursor
    {
        public string Raw { get; private set; } = "";
        public bool Reject { get; set; }
        public string Protect(StorageObjectListingContext context, string raw) { Raw = raw; return "protected"; }
        public string Unprotect(StorageObjectListingContext context, string token) => Reject
            ? throw new ResourceConflictException("invalid_page_token", "safe", 400) : Raw;
    }
}
