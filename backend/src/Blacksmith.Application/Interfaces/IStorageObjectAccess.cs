namespace Blacksmith.Application.Interfaces;

/// Internal server-resolved reference. Deliberately contains no ownership marker or credentials.
public sealed record StorageObjectTarget(Guid DesignId, Guid DeploymentId, long ResourceRevision,
    CloudBucketTarget Bucket, CloudBucketIdentity Identity);

public interface IStorageObjectAccess
{
    /// The callback must honor cancellation and finish all I/O before returning. Never start a lifecycle command here.
    Task<T> ExecuteAsync<T>(Guid resourceId, Func<StorageObjectTarget, CancellationToken, Task<T>> operation,
        CancellationToken ct);
}

/// Request policy is enforced by the coordinator, not left to an optional controller check.
public interface IStorageObjectAccessPolicy
{
    void RequireAccess();
}

public interface IStorageObjectAdmission
{
    ValueTask<IStorageObjectLease> AcquireAsync(Guid resourceId, CancellationToken ct);
}

public interface IStorageObjectLease : IAsyncDisposable
{
    CancellationToken Lost { get; }
}

/// Live verification only: this contract cannot provision or delete a bucket.
public interface ICloudBucketVerifier
{
    Task<CloudBucketResult> VerifyAsync(CloudBucketTarget target, string ownershipMarker, CancellationToken ct);
}

public sealed class StorageObjectAccessLimits
{
    public int MaxConcurrentOperations { get; }
    public TimeSpan AdmissionTimeout { get; }
    public TimeSpan OperationTimeout { get; }

    public StorageObjectAccessLimits(int maxConcurrentOperations, TimeSpan admissionTimeout, TimeSpan operationTimeout)
    {
        if (maxConcurrentOperations is < 1 or > 16 || admissionTimeout <= TimeSpan.Zero ||
            admissionTimeout > TimeSpan.FromSeconds(30) || operationTimeout <= TimeSpan.Zero ||
            operationTimeout > TimeSpan.FromMinutes(5))
            throw new ArgumentOutOfRangeException(nameof(maxConcurrentOperations), "Unsafe object-access limits.");
        MaxConcurrentOperations = maxConcurrentOperations;
        AdmissionTimeout = admissionTimeout;
        OperationTimeout = operationTimeout;
    }
}
