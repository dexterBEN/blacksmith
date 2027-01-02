using System.Text;
using Blacksmith.Application.DTOs;
using Blacksmith.Application.Exceptions;

namespace Blacksmith.Application.Validation;

public static class StorageObjectListingValidation
{
    public const int MaxPrefixBytes = 1024;
    public const int MaxPageTokenLength = 8192;
    public const int MaxProviderTokenBytes = 4096;
    public const int MaxQueryBytes = 12 * 1024;
    public const int MaxRequestLineBytes = 16 * 1024;
    private static readonly UTF8Encoding StrictUtf8 = new(false, true);

    public static string Validate(StorageObjectListRequest request)
    {
        var prefix = request.Prefix ?? "";
        if (request.PageSize is < 1 or > 200 || !ValidUtf8(prefix, MaxPrefixBytes) || prefix.Contains('\r') || prefix.Contains('\n'))
            throw InvalidQuery();
        if (request.PageToken is { } token && (token.Length is 0 or > MaxPageTokenLength ||
            token.Any(c => !char.IsAsciiLetterOrDigit(c) && c is not '-' and not '_')))
            throw InvalidCursor();
        return prefix;
    }

    public static bool ValidProviderToken(string token) => token.Length > 0 && ValidUtf8(token, MaxProviderTokenBytes);
    public static ResourceConflictException InvalidQuery() => new("invalid_object_listing", "Invalid object listing parameters.", 400);
    public static ResourceConflictException InvalidCursor() => new("invalid_page_token", "Invalid or expired object listing token; start a new listing.", 400);
    public static ResourceConflictException InvalidProviderPage() => new("provider_unavailable", "Object listing could not be confirmed.", 503);

    private static bool ValidUtf8(string value, int maxBytes)
    {
        try { return StrictUtf8.GetByteCount(value) <= maxBytes; }
        catch (EncoderFallbackException) { return false; }
    }
}
