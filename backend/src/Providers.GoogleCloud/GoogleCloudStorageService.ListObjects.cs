using System.Globalization;
using System.Net;
using Blacksmith.Application.DTOs;
using Blacksmith.Application.Exceptions;
using Blacksmith.Application.Interfaces;
using Blacksmith.Application.Validation;
using Google;
using Google.Cloud.Storage.V1;

namespace Providers.GoogleCloud;

public partial class GoogleCloudStorageService
{
    public async Task<CloudStorageObjectPage> ListAsync(StorageObjectTarget target, string prefix, int pageSize,
        string? providerPageToken, CancellationToken ct)
    {
        try
        {
            ct.ThrowIfCancellationRequested();
            StorageObjectListingValidation.Validate(new(prefix, pageSize));
            var pages = _client.Value.ListObjectsAsync(target.Bucket.BucketName, prefix, new ListObjectsOptions {
                PageSize = pageSize, PageToken = providerPageToken, Versions = false, SoftDeletedOnly = false
            }).AsRawResponses();
            await using var iterator = pages.GetAsyncEnumerator(ct);
            // ReadPageAsync can fetch several natural pages to fill a page. Consume exactly one raw response instead.
            if (!await iterator.MoveNextAsync()) throw StorageObjectListingValidation.InvalidProviderPage();
            ct.ThrowIfCancellationRequested();
            var page = iterator.Current;
            if (page.Items?.Count > pageSize) throw StorageObjectListingValidation.InvalidProviderPage();
            var objects = new List<StorageObjectMetadata>();
            foreach (var item in page.Items ?? [])
            {
                ct.ThrowIfCancellationRequested();
                if (string.IsNullOrEmpty(item.Name) || item.Size is null || item.Size > long.MaxValue || item.Generation is null or <= 0)
                    throw StorageObjectListingValidation.InvalidProviderPage();
                objects.Add(new(item.Name, (long)item.Size.Value, item.ContentType,
                    item.UpdatedDateTimeOffset?.ToUniversalTime(), item.Generation.Value.ToString(CultureInfo.InvariantCulture)));
            }
            return new(objects.ToArray(), string.IsNullOrEmpty(page.NextPageToken) ? null : page.NextPageToken);
        }
        catch (OperationCanceledException) { throw; }
        catch (ResourceConflictException) { throw; }
        catch (GoogleApiException error) when (error.HttpStatusCode == HttpStatusCode.BadRequest && providerPageToken is not null)
        { throw StorageObjectListingValidation.InvalidCursor(); }
        catch (GoogleApiException error) when (error.HttpStatusCode == HttpStatusCode.Forbidden)
        { throw new ResourceConflictException("provider_access_denied", "Provider denied object listing.", 403); }
        catch (GoogleApiException error) when (error.HttpStatusCode == HttpStatusCode.NotFound)
        { throw new ResourceConflictException("bucket_not_found", "Managed bucket not found.", 404); }
        catch (Exception) { throw StorageObjectListingValidation.InvalidProviderPage(); }
    }
}
