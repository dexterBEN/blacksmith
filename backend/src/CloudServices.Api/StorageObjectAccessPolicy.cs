using System.Net;
using Blacksmith.Application.Exceptions;
using Blacksmith.Application.Interfaces;
using Microsoft.Extensions.Options;

namespace CloudServices.Api;

public sealed class StorageObjectAccessOptions
{
    public const string Section = "CloudStorageObjectAccess";
    public bool Enabled { get; set; }
    // Operator acknowledgement of the actual host publication/network review; never inferred from forwarded IPs.
    public string Exposure { get; set; } = "";
    public string[] AllowedHosts { get; set; } = ["localhost", "127.0.0.1", "[::1]"];
    public string[] AllowedOrigins { get; set; } = [];
    public int MaxConcurrentOperations { get; set; } = 4;
    public int AdmissionTimeoutSeconds { get; set; } = 5;
    public int OperationTimeoutSeconds { get; set; } = 30;

    internal static void Register(IServiceCollection services) => services.AddOptions<StorageObjectAccessOptions>()
        .Configure<IConfiguration>((options, configuration) => {
            var section = configuration.GetSection(Section);
            section.Bind(options);
            // Configuration binding appends to initialized arrays. Security allowlists must replace defaults.
            var hosts = section.GetSection(nameof(AllowedHosts));
            options.AllowedHosts = hosts.Get<string[]>() ?? (section.AsEnumerable().Any(x => x.Key.Equals(hosts.Path, StringComparison.OrdinalIgnoreCase))
                ? [] : ["localhost", "127.0.0.1", "[::1]"]);
            options.AllowedOrigins = section.GetSection(nameof(AllowedOrigins)).Get<string[]>() ?? [];
        })
        .Validate(options => options.IsValid(), "Invalid CloudStorageObjectAccess configuration.")
        .ValidateOnStart();

    internal bool IsValid() => MaxConcurrentOperations is >= 1 and <= 16 &&
        AdmissionTimeoutSeconds is >= 1 and <= 30 && OperationTimeoutSeconds is >= 1 and <= 300 &&
        AllowedHosts is { Length: > 0 and <= 32 } && AllowedHosts.All(ValidHost) &&
        AllowedOrigins is { Length: <= 32 } && AllowedOrigins.All(ValidOrigin) &&
        (!Enabled || Exposure is "HostLoopback" or "IsolatedDevelopmentNetwork") &&
        (Exposure != "HostLoopback" || AllowedHosts.All(h => h.Equals("localhost", StringComparison.OrdinalIgnoreCase) ||
            IPAddress.TryParse(h.Trim('[', ']'), out var address) && IPAddress.IsLoopback(address)));

    internal static bool ValidHost(string host) => !string.IsNullOrEmpty(host) &&
        host == host.Trim() && !host.Contains('*') && Uri.CheckHostName(host.Trim('[', ']')) != UriHostNameType.Unknown;
    internal static bool ValidOrigin(string origin) => Uri.TryCreate(origin, UriKind.Absolute, out var uri) &&
        uri.Scheme is "http" or "https" && uri.UserInfo.Length == 0 &&
        origin == uri.GetLeftPart(UriPartial.Authority) && ValidHost(uri.Host);
}

/// No authentication claim: this is a local request gate, called by every coordinator execution.
public sealed class StorageObjectAccessPolicy(IOptions<StorageObjectAccessOptions> options,
    IHttpContextAccessor contexts, IHostEnvironment environment, DeploymentPolicy deployment,
    ILogger<StorageObjectAccessPolicy> logger) : IStorageObjectAccessPolicy
{
    public void RequireAccess()
    {
        var settings = options.Value;
        var context = contexts.HttpContext;
        if (!settings.Enabled || !environment.IsDevelopment() || context is null || !settings.IsValid()) Deny();
        var request = context!.Request;
        if (request.Headers.Host.Count != 1) Deny();
        string host;
        try { host = request.Host.Host; }
        catch (FormatException) { Deny(); return; }
        // Never use X-Forwarded-Host/For or the container-side remote address to grant access.
        if (!StorageObjectAccessOptions.ValidHost(host) ||
            !settings.AllowedHosts.Contains(host, StringComparer.OrdinalIgnoreCase)) Deny();
        if (request.Headers.TryGetValue("Origin", out var origins) &&
            (origins.Count != 1 || origins[0] is not { } origin || !StorageObjectAccessOptions.ValidOrigin(origin) ||
             !settings.AllowedOrigins.Contains(origin, StringComparer.Ordinal))) Deny();
        deployment.RequireLocalDeployment(request); // Intentional existing Development/deployment-enable coupling.
    }

    private void Deny()
    {
        logger.LogWarning("Local object access denied; TraceId {TraceId}", contexts.HttpContext?.TraceIdentifier);
        throw new ResourceConflictException("object_access_denied", "Object access is not allowed in this local request context.", 403);
    }
}
