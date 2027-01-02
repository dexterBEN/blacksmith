using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Blacksmith.Application.Interfaces;
using Blacksmith.Application.Validation;
using Microsoft.AspNetCore.DataProtection;

namespace CloudServices.Api;

public sealed class StorageObjectCursor(IDataProtectionProvider protection, TimeProvider clock) : IStorageObjectCursor
{
    public static readonly TimeSpan Validity = TimeSpan.FromMinutes(15);
    private readonly IDataProtector _protector = protection.CreateProtector("Blacksmith.StorageObjectListing", "v1.live");

    public string Protect(StorageObjectListingContext context, string providerPageToken)
    {
        if (!StorageObjectListingValidation.ValidProviderToken(providerPageToken))
            throw StorageObjectListingValidation.InvalidProviderPage();
        var token = _protector.Protect(JsonSerializer.Serialize(new Cursor(1, Fingerprint(context),
            providerPageToken, clock.GetUtcNow().Add(Validity))));
        if (token.Length > StorageObjectListingValidation.MaxPageTokenLength)
            throw StorageObjectListingValidation.InvalidProviderPage();
        return token;
    }

    public string Unprotect(StorageObjectListingContext context, string pageToken)
    {
        // Also bound direct internal callers before Data Protection allocates/decodes the payload.
        StorageObjectListingValidation.Validate(new(context.Prefix, context.PageSize, pageToken));
        try
        {
            var cursor = JsonSerializer.Deserialize<Cursor>(_protector.Unprotect(pageToken));
            var now = clock.GetUtcNow();
            if (cursor is null || cursor.Version != 1 || cursor.Context != Fingerprint(context) ||
                cursor.ExpiresAt <= now || cursor.ExpiresAt > now.Add(Validity) ||
                cursor.ProviderPageToken is null || !StorageObjectListingValidation.ValidProviderToken(cursor.ProviderPageToken))
                throw StorageObjectListingValidation.InvalidCursor();
            return cursor.ProviderPageToken;
        }
        catch (Exception error) when (error is CryptographicException or JsonException or FormatException)
        { throw StorageObjectListingValidation.InvalidCursor(); }
    }

    // A standard digest bounds context size; integrity/confidentiality come exclusively from Data Protection.
    // Target includes resource/Design/deployment/revision, project, location and verified bucket identity.
    private static string Fingerprint(StorageObjectListingContext context) => Convert.ToHexString(SHA256.HashData(
        Encoding.UTF8.GetBytes(JsonSerializer.Serialize(new { provider = "gcp.storage.bucket", listing = "v1.live", context }))));
    private sealed record Cursor(int Version, string Context, string ProviderPageToken, DateTimeOffset ExpiresAt);
}
