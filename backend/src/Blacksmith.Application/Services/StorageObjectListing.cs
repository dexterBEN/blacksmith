using Blacksmith.Application.DTOs;
using Blacksmith.Application.Interfaces;
using Blacksmith.Application.Validation;

namespace Blacksmith.Application.Services;

public sealed class StorageObjectListing(IStorageObjectAccess access, ICloudStorageObjectLister provider,
    IStorageObjectCursor cursors) : IStorageObjectListing
{
    public Task<StorageObjectPage> ListAsync(Guid resourceId, StorageObjectListRequest request, CancellationToken ct)
    {
        var prefix = StorageObjectListingValidation.Validate(request);
        return access.ExecuteAsync(resourceId, async (target, admitted) => {
            var context = new StorageObjectListingContext(target, prefix, request.PageSize);
            var rawToken = request.PageToken is null ? null : cursors.Unprotect(context, request.PageToken);
            var page = await provider.ListAsync(target, prefix, request.PageSize, rawToken, admitted);
            admitted.ThrowIfCancellationRequested();
            if (page.Objects is null || page.Objects.Count > request.PageSize)
                throw StorageObjectListingValidation.InvalidProviderPage();
            // Copy within the lease: neither a lazy provider iterator nor mutable provider collection escapes.
            var objects = page.Objects.ToArray();
            var next = string.IsNullOrEmpty(page.ProviderPageToken) ? null : cursors.Protect(context, page.ProviderPageToken);
            return new StorageObjectPage(objects, next);
        }, ct);
    }
}
