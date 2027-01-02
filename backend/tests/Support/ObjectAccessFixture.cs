using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Blacksmith.Application.Interfaces;
using Blacksmith.Application.Services;
using Blacksmith.Application.Validation;
using Blacksmith.Domain.Entities;

namespace Blacksmith.TestSupport;

// No SDK, database or request context. Any accidental persistence/mutation path fails the test.
public sealed class ObjectAccessFixture : IResourceRepository, IDesignRepository, IStorageDeletionStore,
    IStorageObjectAdmission, IStorageObjectAccessPolicy, IDeploymentTargetPolicy, ICloudBucketVerifier
{
    public ResourceEntity Resource { get; } = CreateResource();
    public bool DesignExists { get; set; } = true;
    public StorageDeletion? Deletion { get; set; }
    public int Acquisitions { get; private set; }
    public int Verifications { get; private set; }
    public string? ApprovedProject { get; private set; }
    public CloudBucketTarget? VerifiedTarget { get; private set; }
    public string? VerifiedMarker { get; private set; }
    public Func<CancellationToken, Task>? BeforeAcquire { get; set; }
    public Func<CancellationToken, Task>? BeforeVerify { get; set; }
    public CloudBucketResult? VerificationResult { get; set; }
    public TestLease? LastLease { get; private set; }
    public StorageObjectAccess Access(StorageObjectAccessLimits? limits = null) => new(this, this, this, this, this, this, this,
        limits ?? new(4, TimeSpan.FromSeconds(5), TimeSpan.FromSeconds(30)));

    public static ResourceEntity CreateResource(string bucketName = "blacksmith-object-fixture")
    {
        var resource = new ResourceEntity { Id = Guid.NewGuid(), DesignId = LegacyDesign.Id,
            Name = "Object fixture", Type = "gcp.storage.bucket" };
        var config = CloudStorageConfigurationV1.Normalize(JsonSerializer.SerializeToElement(new {
            projectId = "example-project-123", bucketName, location = "europe-west9"
        })).GetRawText();
        resource.Configuration = new() { ResourceId = resource.Id, SchemaVersion = 1, Configuration = config };
        resource.Deployments.Add(new() {
            Id = Guid.NewGuid(), ResourceId = resource.Id, DesignId = resource.DesignId, ResourceRevision = 1,
            Configuration = config,
            ConfigurationHash = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(config))).ToLowerInvariant(),
            RequestHash = new string('a', 64), ProjectId = "example-project-123", BucketName = bucketName,
            Location = "europe-west9", OwnershipMarker = Guid.NewGuid().ToString("N"),
            Status = "succeeded", Code = "verified", CurrentAttemptId = Guid.NewGuid(), OwnershipVerified = true,
            RemoteProjectNumber = "123456789", RemoteBucketId = bucketName, RemoteMetageneration = "1"
        });
        return resource;
    }

    public void RequireAccess() { }
    public void RequireApprovedProject(string projectId) => ApprovedProject = projectId;
    public async ValueTask<IStorageObjectLease> AcquireAsync(Guid resourceId, CancellationToken ct)
    {
        Acquisitions++;
        if (BeforeAcquire is not null) await BeforeAcquire(ct);
        ct.ThrowIfCancellationRequested();
        return LastLease = new();
    }
    public async Task<CloudBucketResult> VerifyAsync(CloudBucketTarget target, string marker, CancellationToken ct)
    {
        Verifications++; VerifiedTarget = target; VerifiedMarker = marker;
        if (BeforeVerify is not null) await BeforeVerify(ct);
        ct.ThrowIfCancellationRequested();
        return VerificationResult ?? new("succeeded", "verified", new("123456789", target.BucketName, "1"));
    }
    public Task<ResourceEntity?> GetAggregateAsync(Guid id, CancellationToken ct) =>
        Task.FromResult(id == Resource.Id ? Resource : null);
    public Task<bool> ExistsAsync(Guid id, CancellationToken ct) => Task.FromResult(DesignExists && id == Resource.DesignId);
    public Task<StorageDeletion?> FindDeletionAsync(Guid id, CancellationToken ct) => Task.FromResult(Deletion);

    public sealed class TestLease : IStorageObjectLease
    {
        public CancellationTokenSource LostSource { get; } = new();
        public CancellationToken Lost => LostSource.Token;
        public bool Released { get; private set; }
        public ValueTask DisposeAsync() { Released = true; return ValueTask.CompletedTask; }
    }

    Task<IReadOnlyList<ResourceEntity>> IResourceRepository.ListAsync(CancellationToken ct) => throw new NotSupportedException();
    Task<IReadOnlyList<ResourceEntity>> IResourceRepository.ListByDesignIdAsync(Guid id, CancellationToken ct) => throw new NotSupportedException();
    Task<ResourceEntity?> IResourceRepository.GetByIdAsync(Guid id, CancellationToken ct) => throw new NotSupportedException();
    Task<ResourceEntity?> IResourceRepository.GetForUpdateAsync(Guid id, CancellationToken ct) => throw new NotSupportedException();
    Task<ResourceConfiguration?> IResourceRepository.GetConfigurationAsync(Guid id, CancellationToken ct) => throw new NotSupportedException();
    Task<bool> IResourceRepository.HasConfigurationAsync(Guid id, CancellationToken ct) => throw new NotSupportedException();
    Task<IReadOnlyList<ResourceEntity>> IResourceRepository.ListAggregatesAsync(Guid id, CancellationToken ct) => throw new NotSupportedException();
    public void AddConfiguration(ResourceConfiguration configuration) => throw new NotSupportedException();
    public void Add(ResourceEntity resource) => throw new NotSupportedException();
    public void Remove(ResourceEntity resource) => throw new NotSupportedException();
    public Task SaveChangesAsync(CancellationToken ct) => throw new NotSupportedException();
    Task<IReadOnlyList<DesignEntity>> IDesignRepository.ListAsync(CancellationToken ct) => throw new NotSupportedException();
    Task<DesignEntity?> IDesignRepository.GetByIdAsync(Guid id, CancellationToken ct) => throw new NotSupportedException();
    public Task<bool> DeleteUndeployedAsync(Guid id, CancellationToken ct) => throw new NotSupportedException();
    public Task EnsureLegacyDesignAsync(CancellationToken ct) => throw new NotSupportedException();
    public void Add(DesignEntity design) => throw new NotSupportedException();
    public Task<ResourceEntity?> DeletionResourceAsync(Guid id, CancellationToken ct) => throw new NotSupportedException();
    public Task<bool> HasDeletionAttemptAsync(Guid id, CancellationToken ct) => throw new NotSupportedException();
    public void AddDeletion(StorageDeletion deletion) => throw new NotSupportedException();
    public void AddDeletionAttempt(StorageDeletionAttempt attempt) => throw new NotSupportedException();
    public Task RemoveDeletedResourceAsync(Guid id, CancellationToken ct) => throw new NotSupportedException();
}
