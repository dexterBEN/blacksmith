using Microsoft.OpenApi.Any;
using Microsoft.OpenApi.Models;
using Swashbuckle.AspNetCore.SwaggerGen;

namespace CloudServices.Api.Controllers;

// Manual query parsing preserves the existing error envelope. Describe those inputs explicitly in Swagger.
public sealed class StorageObjectsOpenApi : IOperationFilter
{
    public void Apply(OpenApiOperation operation, OperationFilterContext context)
    {
        if (context.MethodInfo.DeclaringType != typeof(StorageObjectsController)) return;
        operation.Parameters.Add(new() { Name = "prefix", In = ParameterLocation.Query,
            Description = "Exact live-object prefix, at most 1024 UTF-8 bytes; omitted/empty are equivalent.",
            Schema = new() { Type = "string", MaxLength = 1024 } });
        operation.Parameters.Add(new() { Name = "pageSize", In = ParameterLocation.Query,
            Description = "Maximum objects in one natural provider page; short/empty pages can have continuation.",
            Schema = new() { Type = "integer", Format = "int32", Default = new OpenApiInteger(50), Minimum = 1, Maximum = 200 } });
        operation.Parameters.Add(new() { Name = "pageToken", In = ParameterLocation.Query,
            Description = "Opaque Blacksmith continuation, valid for 15 minutes in the same admitted context; never a raw GCS cursor.",
            Schema = new() { Type = "string", MinLength = 1, MaxLength = 8192, Pattern = "^[A-Za-z0-9_-]+$" } });
    }
}
