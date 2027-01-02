namespace Blacksmith.Application.DTOs;

public sealed record StorageObjectListRequest(string? Prefix = null, int PageSize = 50, string? PageToken = null);
public sealed record StorageObjectMetadata(string Name, long SizeBytes, string? ContentType,
    DateTimeOffset? UpdatedAt, string Generation);
public sealed record StorageObjectPage(IReadOnlyList<StorageObjectMetadata> Objects, string? NextPageToken);
