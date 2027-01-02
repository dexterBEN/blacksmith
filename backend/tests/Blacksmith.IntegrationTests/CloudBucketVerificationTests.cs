using System.Net;
using Blacksmith.Application.Interfaces;
using Google;
using Google.Api.Gax;
using Google.Apis.Storage.v1.Data;
using Google.Cloud.Storage.V1;
using Providers.GoogleCloud;
using Xunit;

namespace Blacksmith.IntegrationTests;

public sealed class CloudBucketVerificationTests
{
    private static readonly CloudBucketTarget Target = new(Guid.NewGuid(), "example-project-123", "blacksmith-verification", "europe-west9");
    private const string Marker = "private-fixture-ownership";
    private static Bucket Owned()
    {
        var bucket = GoogleCloudStorageService.BuildBucket(Target, Marker);
        bucket.ProjectNumber = 123456789; bucket.Metageneration = 3; return bucket;
    }

    [Theory]
    [InlineData("none", "succeeded")][InlineData("project", "failed")][InlineData("name", "failed")]
    [InlineData("owner", "failed")][InlineData("resource", "failed")][InlineData("location", "failed")]
    [InlineData("uniform", "failed")][InlineData("public", "failed")][InlineData("class", "failed")]
    [InlineData("generation", "failed")]
    public async Task Verification_checks_managed_project_labels_and_settings_using_only_bucket_get(string mismatch, string expected)
    {
        var bucket = Owned();
        switch (mismatch)
        {
            case "project": bucket.ProjectNumber = 42; break;
            case "name": bucket.Name = "unrelated"; break;
            case "owner": bucket.Labels["blacksmith-owner"] = "other"; break;
            case "resource": bucket.Labels.Remove("blacksmith-resource"); break;
            case "location": bucket.Location = "us-central1"; break;
            case "uniform": bucket.IamConfiguration.UniformBucketLevelAccess.Enabled = false; break;
            case "public": bucket.IamConfiguration.PublicAccessPrevention = "inherited"; break;
            case "class": bucket.StorageClass = "NEARLINE"; break;
            case "generation": bucket.Metageneration = null; break;
        }
        var client = new ReadOnlyStorage { Bucket = bucket };
        var provider = new GoogleCloudStorageService(client, (project, ct) => {
            Assert.Equal(Target.ProjectId, project); ct.ThrowIfCancellationRequested(); return Task.FromResult<string?>("123456789");
        });
        var result = await provider.VerifyAsync(Target, Marker, default);
        Assert.Equal(expected, result.Status); Assert.Equal(Target.BucketName, client.ReadName);
        Assert.Equal(1, client.Reads); Assert.Equal(0, client.Mutations); Assert.Equal(0, client.Listings);
        Assert.DoesNotContain(Marker, result.ToString());
    }

    [Theory]
    [InlineData(404, "bucket_not_found")][InlineData(403, "provider_access_denied")]
    [InlineData(401, "provider_unavailable")][InlineData(503, "provider_unavailable")]
    public async Task Missing_forbidden_and_provider_errors_are_sanitized_without_project_wide_fallback(int status, string code)
    {
        var client = new ReadOnlyStorage { Error = new GoogleApiException("storage", Marker) { HttpStatusCode = (HttpStatusCode)status } };
        var result = await new GoogleCloudStorageService(client, (_, _) => Task.FromResult<string?>("123456789"))
            .VerifyAsync(Target, Marker, default);
        Assert.Equal(code, result.Code); Assert.Equal(0, client.Mutations); Assert.Equal(0, client.Listings);
        Assert.DoesNotContain(Marker, result.ToString());
    }

    [Fact]
    public async Task Cancellation_and_unverified_project_do_not_allow_access()
    {
        var client = new ReadOnlyStorage { Bucket = Owned() };
        var result = await new GoogleCloudStorageService(client, (_, _) => Task.FromResult<string?>(null)).VerifyAsync(Target, Marker, default);
        Assert.Equal("project_identity_unverified", result.Code); Assert.Equal(0, client.Reads);
        using var cancellation = new CancellationTokenSource(); cancellation.Cancel();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => new GoogleCloudStorageService(client,
            (_, _) => Task.FromResult<string?>("123456789")).VerifyAsync(Target, Marker, cancellation.Token));
        Assert.Equal(0, client.Reads);
    }

    private sealed class ReadOnlyStorage : StorageClient
    {
        public Bucket Bucket { get; init; } = null!;
        public Exception? Error { get; init; }
        public int Reads { get; private set; }
        public int Mutations { get; private set; }
        public int Listings { get; private set; }
        public string? ReadName { get; private set; }
        public override Task<Bucket> GetBucketAsync(string bucket, GetBucketOptions? options = null, CancellationToken cancellationToken = default)
        {
            Reads++; ReadName = bucket; cancellationToken.ThrowIfCancellationRequested();
            return Error is null ? Task.FromResult(Bucket) : Task.FromException<Bucket>(Error);
        }
        public override Task<Bucket> CreateBucketAsync(string projectId, Bucket bucket, CreateBucketOptions? options = null, CancellationToken cancellationToken = default)
        { Mutations++; throw new InvalidOperationException("Verification attempted a mutation"); }
        public override Task DeleteBucketAsync(string bucket, DeleteBucketOptions? options = null, CancellationToken cancellationToken = default)
        { Mutations++; throw new InvalidOperationException("Verification attempted a mutation"); }
        public override PagedAsyncEnumerable<Buckets, Bucket> ListBucketsAsync(string projectId, ListBucketsOptions? options = null)
        { Listings++; throw new InvalidOperationException("Strict verification must not enumerate a project"); }
    }
}
