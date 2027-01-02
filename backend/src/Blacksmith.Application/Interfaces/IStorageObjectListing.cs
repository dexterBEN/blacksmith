using Blacksmith.Application.DTOs;

namespace Blacksmith.Application.Interfaces;

public interface IStorageObjectListing
{
    Task<StorageObjectPage> ListAsync(Guid resourceId, StorageObjectListRequest request, CancellationToken ct);
}

/// Provider cursor is internal; the public response contains only a protected Blacksmith cursor.
public sealed record CloudStorageObjectPage(IReadOnlyList<StorageObjectMetadata> Objects, string? ProviderPageToken);

public interface ICloudStorageObjectLister
{
    Task<CloudStorageObjectPage> ListAsync(StorageObjectTarget target, string prefix, int pageSize,
        string? providerPageToken, CancellationToken ct);
}

public sealed record StorageObjectListingContext(StorageObjectTarget Target, string Prefix, int PageSize);

/// Framework-specific authenticated protection stays outside Application.
public interface IStorageObjectCursor
{
    string Protect(StorageObjectListingContext context, string providerPageToken);
    string Unprotect(StorageObjectListingContext context, string pageToken);
}
