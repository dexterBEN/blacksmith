using System.Globalization;
using System.Text;
using Blacksmith.Application.DTOs;
using Blacksmith.Application.Interfaces;
using Blacksmith.Application.Validation;
using Microsoft.AspNetCore.Mvc;

namespace CloudServices.Api.Controllers;

[ApiController, ResourceConflictFilter, Route("resources/{resourceId:guid}/objects")]
public sealed class StorageObjectsController(IStorageObjectListing listing) : ControllerBase
{
    /// <summary>One bounded page of live metadata from the eligible, verified managed bucket.</summary>
    [HttpGet]
    [ProducesResponseType(typeof(StorageObjectPage), StatusCodes.Status200OK)]
    [ProducesResponseType(StatusCodes.Status400BadRequest)]
    [ProducesResponseType(StatusCodes.Status403Forbidden)]
    [ProducesResponseType(StatusCodes.Status404NotFound)]
    [ProducesResponseType(StatusCodes.Status409Conflict)]
    [ProducesResponseType(StatusCodes.Status503ServiceUnavailable)]
    public async Task<ActionResult<StorageObjectPage>> List(Guid resourceId, CancellationToken ct)
    {
        if (Encoding.UTF8.GetByteCount(Request.QueryString.Value ?? "") > StorageObjectListingValidation.MaxQueryBytes ||
            !ValidEncoding(Request.QueryString.Value ?? "") ||
            Request.Query.Any(pair => pair.Value.Count != 1 ||
                !(pair.Key.Equals("prefix", StringComparison.OrdinalIgnoreCase) ||
                  pair.Key.Equals("pageSize", StringComparison.OrdinalIgnoreCase) ||
                  pair.Key.Equals("pageToken", StringComparison.OrdinalIgnoreCase))))
            throw StorageObjectListingValidation.InvalidQuery();
        var pageSize = 50;
        if (Request.Query.TryGetValue("pageSize", out var size) &&
            !int.TryParse(size[0], NumberStyles.None, CultureInfo.InvariantCulture, out pageSize))
            throw StorageObjectListingValidation.InvalidQuery();
        var request = new StorageObjectListRequest(Request.Query["prefix"].FirstOrDefault(), pageSize,
            Request.Query["pageToken"].FirstOrDefault());
        return Ok(await listing.ListAsync(resourceId, request, ct));
    }

    private static bool ValidEncoding(string query)
    {
        // Validate wire encoding without changing ASP.NET's single query decoding (including '+' semantics).
        var bytes = Encoding.UTF8.GetBytes(query);
        var decoded = new List<byte>(bytes.Length);
        for (var i = 0; i < bytes.Length; i++)
        {
            if (bytes[i] != '%') { decoded.Add(bytes[i]); continue; }
            if (i + 2 >= bytes.Length || !byte.TryParse(Encoding.ASCII.GetString(bytes, i + 1, 2),
                NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture, out var value)) return false;
            decoded.Add(value); i += 2;
        }
        try { _ = new UTF8Encoding(false, true).GetCharCount(decoded.ToArray()); return true; }
        catch (DecoderFallbackException) { return false; }
    }
}
