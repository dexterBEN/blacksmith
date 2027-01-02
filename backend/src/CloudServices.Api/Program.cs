using Microsoft.AspNetCore.DataProtection;
using CloudServices.Core;
using Providers.GoogleCloud;
using Blacksmith.Application.Interfaces;
using Blacksmith.Application.Services;
using Blacksmith.Infrastructure;
using CloudServices.Api;

[assembly: System.Runtime.CompilerServices.InternalsVisibleTo("Blacksmith.IntegrationTests")]

var builder = WebApplication.CreateBuilder(args);
Program.MapBlacksmithEnvironment(builder.Configuration, args);

// Bounded listing cursors and encoded 1024-byte prefixes must fit the HTTP request line.
builder.WebHost.ConfigureKestrel(options => options.Limits.MaxRequestLineSize =
    Blacksmith.Application.Validation.StorageObjectListingValidation.MaxRequestLineBytes);

// Add services to the container.
builder.Services.AddControllers();
builder.Services.AddEndpointsApiExplorer();
builder.Services.AddSwaggerGen(options => options.OperationFilter<CloudServices.Api.Controllers.StorageObjectsOpenApi>());

// CORS
builder.Services.AddCors(options =>
{
    options.AddPolicy("AllowAll", policy =>
    {
        policy.AllowAnyOrigin()
              .AllowAnyMethod()
              .AllowAnyHeader();
    });
});

// provider GCP injection ICloudStorageService
builder.Services.AddScoped<ICloudStorageService>(_ => new GoogleCloudStorageService());
builder.Services.AddScoped<ICloudBucketProvisioner>(_ => new GoogleCloudStorageService());
builder.Services.AddSingleton<DeploymentPolicy>();
builder.Services.AddSingleton<IDeploymentTargetPolicy>(services => services.GetRequiredService<DeploymentPolicy>());
builder.Services.AddScoped<IStorageDeploymentService, StorageDeploymentService>();
builder.Services.AddScoped<ICloudBucketDeleter>(_ => new GoogleCloudStorageService());
builder.Services.AddScoped<IStorageDeletionService, StorageDeletionService>();
StorageObjectAccessOptions.Register(builder.Services);
builder.Services.AddSingleton(services => {
    var options = services.GetRequiredService<Microsoft.Extensions.Options.IOptions<StorageObjectAccessOptions>>().Value;
    return new StorageObjectAccessLimits(options.MaxConcurrentOperations,
        TimeSpan.FromSeconds(options.AdmissionTimeoutSeconds), TimeSpan.FromSeconds(options.OperationTimeoutSeconds));
});
builder.Services.AddHttpContextAccessor();
builder.Services.AddScoped<IStorageObjectAccessPolicy, StorageObjectAccessPolicy>();
builder.Services.AddScoped<IStorageObjectAccess, StorageObjectAccess>();
builder.Services.AddScoped<ICloudBucketVerifier>(_ => new GoogleCloudStorageService());
builder.Services.AddDataProtection().SetApplicationName("Blacksmith");
builder.Services.AddSingleton(TimeProvider.System);
builder.Services.AddSingleton<IStorageObjectCursor, StorageObjectCursor>();
builder.Services.AddScoped<IStorageObjectListing, StorageObjectListing>();
builder.Services.AddScoped<ICloudStorageObjectLister>(_ => new GoogleCloudStorageService());

var cs = builder.Configuration.GetConnectionString("BlacksmithDb");
builder.Services.AddBlacksmithInfrastructure(cs);
builder.Services.AddScoped<IResourceService, ResourceService>();
builder.Services.AddScoped<IResourceConfigurationService, ResourceConfigurationService>();
builder.Services.AddScoped<IDesignService, DesignService>();
builder.Services.AddScoped<IResourceTypeService, ResourceTypeService>();

var app = builder.Build();

app.UseCors("AllowAll");

if (app.Environment.IsDevelopment())
{
    app.UseSwagger();
    app.UseSwaggerUI();
}

app.UseHttpsRedirection();
app.UseAuthorization();
app.MapControllers();

/* ===========================
 * DB PING ENDPOINT (TEST)
 * =========================== */
app.MapGet("/db/ping", async (IDatabaseHealthCheck database, CancellationToken ct) =>
{
    var dbTime = await database.GetDatabaseTimeAsync(ct);

    return Results.Ok(new
    {
        status = "ok",
        dbTime
    });
});

app.Run();

// Expose the entry point to the in-process HTTP contract tests.
public partial class Program
{
    // Composition-only aliases; the existing options sections and policy stay unchanged.
    internal static void MapBlacksmithEnvironment(ConfigurationManager configuration, string[] args)
    {
        var mapped = new Dictionary<string, string?>(StringComparer.OrdinalIgnoreCase);
        foreach (var (variable, key) in new[] {
            ("BLACKSMITH_DB_CONNECTION_STRING", "ConnectionStrings:BlacksmithDb"),
            ("BLACKSMITH_DEPLOYMENT_ENABLED", "BlacksmithDeployment:Enabled")
        })
            if (configuration[variable] is { } value) mapped[key] = value;

        const string prefix = "BLACKSMITH_DEPLOYMENT_APPROVED_PROJECTS_";
        var projects = configuration.AsEnumerable()
            .Where(pair => pair.Value is not null && pair.Key.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)).ToArray();
        if (projects.Length > 0)
        {
            // A supplied canonical allowlist replaces lower-priority entries, so an
            // older appsettings project cannot remain silently approved.
            foreach (var previous in configuration.GetSection("BlacksmithDeployment:ApprovedProjects").AsEnumerable())
                mapped[previous.Key] = null;
            foreach (var project in projects)
            {
                var suffix = project.Key[prefix.Length..];
                if (!int.TryParse(suffix, out var index) || index < 0 ||
                    index.ToString(System.Globalization.CultureInfo.InvariantCulture) != suffix)
                    throw new InvalidOperationException("BLACKSMITH_DEPLOYMENT_APPROVED_PROJECTS indices must be non-negative canonical integers.");
                mapped[$"BlacksmithDeployment:ApprovedProjects:{index}"] = project.Value;
            }
        }
        configuration.AddInMemoryCollection(mapped);
        // Keep the standard command-line override above environment-derived aliases.
        if (args.Length > 0) configuration.AddCommandLine(args);
    }
}
