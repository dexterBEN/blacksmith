using System.Diagnostics;
using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Blacksmith.Application.Exceptions;
using Blacksmith.Application.Interfaces;
using Blacksmith.Application.Validation;
using Blacksmith.Domain.Entities;

namespace Blacksmith.Application.Services;

/// No target escapes before verification; the lease outlives the entire awaited callback.
public sealed class StorageObjectAccess(IStorageObjectAccessPolicy access, IStorageObjectAdmission admission,
    IResourceRepository resources, IDesignRepository designs, IStorageDeletionStore deletions,
    IDeploymentTargetPolicy projects, ICloudBucketVerifier verifier, StorageObjectAccessLimits limits)
    : IStorageObjectAccess
{
    public async Task<T> ExecuteAsync<T>(Guid resourceId,
        Func<StorageObjectTarget, CancellationToken, Task<T>> operation, CancellationToken ct)
    {
        access.RequireAccess();
        ArgumentNullException.ThrowIfNull(operation);
        ct.ThrowIfCancellationRequested();
        var started = Stopwatch.GetTimestamp();
        try
        {
            IStorageObjectLease lease;
            using (var waiting = CancellationTokenSource.CreateLinkedTokenSource(ct))
            {
                waiting.CancelAfter(limits.AdmissionTimeout);
                try { lease = await admission.AcquireAsync(resourceId, waiting.Token); }
                catch (OperationCanceledException) when (!ct.IsCancellationRequested)
                { throw Error("object_access_busy", "Object access admission timed out.", 503); }
            }
            T result;
            await using (lease)
            {
                using var execution = CancellationTokenSource.CreateLinkedTokenSource(ct, lease.Lost);
                execution.CancelAfter(limits.OperationTimeout);
                try
                {
                    var binding = await ResolveAsync(resourceId, execution.Token);
                    Activity.Current?.SetTag("blacksmith.storage.deployment_id", binding.Target.DeploymentId);
                    projects.RequireApprovedProject(binding.Target.Bucket.ProjectId);
                    var observed = await verifier.VerifyAsync(binding.Target.Bucket, binding.Marker, execution.Token);
                    execution.Token.ThrowIfCancellationRequested();
                    RequireVerified(binding.Target.Identity, observed);
                    result = await operation(binding.Target with { Identity = observed.Identity! }, execution.Token);
                    execution.Token.ThrowIfCancellationRequested();
                }
                catch (OperationCanceledException) when (lease.Lost.IsCancellationRequested)
                { throw Error("object_access_lost", "Object access coordination was lost.", 503); }
                catch (OperationCanceledException) when (!ct.IsCancellationRequested)
                { throw Error("object_access_timeout", "Object access execution timed out.", 503); }
            }
            Record(resourceId, "succeeded", started);
            return result;
        }
        catch (ResourceConflictException error) { Record(resourceId, error.Code, started); throw; }
        catch (OperationCanceledException) { Record(resourceId, "cancelled", started); throw; }
        catch (Exception)
        {
            Record(resourceId, "provider_unavailable", started);
            // Do not leak database connections, private metadata or SDK exception payloads.
            throw Error("provider_unavailable", "Object access could not be confirmed.", 503);
        }
    }

    private async Task<Binding> ResolveAsync(Guid id, CancellationToken ct)
    {
        // One no-tracking aggregate query includes config, classification and all deployment history.
        var resource = await resources.GetAggregateAsync(id, ct)
            ?? throw Error("resource_not_found", "Resource not found.", 404);
        if (resource.DesignId == Guid.Empty || !await designs.ExistsAsync(resource.DesignId, ct)) throw Ineligible();
        if (resource.Type != CloudStorageConfigurationV1.ResourceType || resource.Revision <= 0 ||
            resource.ResourceTypeId is not null && resource.ResourceType?.Code != CloudStorageConfigurationV1.CatalogCode)
            throw Ineligible();
        if (await deletions.FindDeletionAsync(id, ct) is not null) throw Ineligible();
        if (resource.Deployments.Any(x => x.Status is not ("succeeded" or "failed"))) throw Ineligible();
        var current = resource.Deployments.Where(x => x.ResourceRevision == resource.Revision).ToArray();
        if (current.Length != 1 || current[0].Status != "succeeded" || !current[0].OwnershipVerified) throw Ineligible();
        var deployed = current[0];
        if (deployed.Id == Guid.Empty || deployed.CurrentAttemptId is null || deployed.CurrentAttemptId == Guid.Empty || deployed.LeaseUntilUtc is not null ||
            !Guid.TryParseExact(deployed.OwnershipMarker, "N", out var marker) || marker == Guid.Empty ||
            !PositiveNumber(deployed.RemoteProjectNumber) || !PositiveNumber(deployed.RemoteMetageneration) ||
            deployed.RemoteBucketId != deployed.BucketName) throw Ineligible();
        if (resource.Deployments.Any(x => x.ResourceId != id || x.DesignId != resource.DesignId ||
            x.ResourceRevision <= 0 || x.ResourceRevision > resource.Revision || x.ProjectId != deployed.ProjectId ||
            x.BucketName != deployed.BucketName || x.Location != deployed.Location || x.OwnershipMarker != deployed.OwnershipMarker))
            throw Ineligible();
        RequireConfiguration(resource, deployed);
        return new(new(resource.DesignId, deployed.Id, resource.Revision,
            new(id, deployed.ProjectId, deployed.BucketName, deployed.Location),
            new(deployed.RemoteProjectNumber!, deployed.RemoteBucketId!, deployed.RemoteMetageneration!)), deployed.OwnershipMarker);
    }

    private static void RequireConfiguration(ResourceEntity resource, StorageDeployment deployed)
    {
        try
        {
            if (resource.Configuration?.SchemaVersion != 1 || resource.Configuration.ResourceId != resource.Id) throw Ineligible();
            using var desired = JsonDocument.Parse(resource.Configuration.Configuration);
            using var frozen = JsonDocument.Parse(deployed.Configuration);
            var configuration = CloudStorageConfigurationV1.Normalize(frozen.RootElement);
            var canonical = configuration.GetRawText();
            var hash = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(canonical))).ToLowerInvariant();
            if (CloudStorageConfigurationV1.Normalize(desired.RootElement).GetRawText() != canonical ||
                deployed.ConfigurationHash != hash || configuration.GetProperty("projectId").GetString() != deployed.ProjectId ||
                configuration.GetProperty("bucketName").GetString() != deployed.BucketName ||
                configuration.GetProperty("location").GetString() != deployed.Location) throw Ineligible();
        }
        catch (Exception error) when (error is JsonException or ResourceValidationException)
        { throw Ineligible(); }
    }

    private static void RequireVerified(CloudBucketIdentity stored, CloudBucketResult observed)
    {
        if (observed.Code == "bucket_not_found") throw Error("bucket_not_found", "Managed bucket not found.", 404);
        if (observed.Code == "provider_access_denied") throw Error("provider_access_denied", "Provider denied bucket verification.", 403);
        if (observed.Status == "failed") throw Ineligible();
        if (observed.Status != "succeeded" || observed.Identity is not { } live)
            throw Error("provider_unavailable", "Managed bucket verification could not be confirmed.", 503);
        if (live.ProjectNumber != stored.ProjectNumber || live.BucketId != stored.BucketId ||
            !PositiveNumber(live.Metageneration) || long.Parse(live.Metageneration, CultureInfo.InvariantCulture) <
            long.Parse(stored.Metageneration, CultureInfo.InvariantCulture)) throw Ineligible();
        // A higher metageneration is allowed after live ownership/settings verification; it is not an incarnation ID.
    }

    private static bool PositiveNumber(string? value) => long.TryParse(value, NumberStyles.None,
        CultureInfo.InvariantCulture, out var number) && number > 0 && value == number.ToString(CultureInfo.InvariantCulture);
    private static ResourceConflictException Ineligible() => Error("resource_not_eligible", "Resource has no eligible current managed deployment.");
    private static ResourceConflictException Error(string code, string message, int status = 409) => new(code, message, status);
    private static void Record(Guid id, string outcome, long started) => Activity.Current?.AddEvent(new("storage.object_access",
        tags: new ActivityTagsCollection { { "resource.id", id }, { "outcome", outcome },
            { "duration.ms", Stopwatch.GetElapsedTime(started).TotalMilliseconds } }));
    // Class rather than record: no generated ToString containing the private marker.
    private sealed class Binding(StorageObjectTarget target, string marker)
    {
        public StorageObjectTarget Target { get; } = target;
        public string Marker { get; } = marker;
    }
}
