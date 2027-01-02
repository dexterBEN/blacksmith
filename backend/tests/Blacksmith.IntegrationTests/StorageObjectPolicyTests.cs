using System.Net;
using System.Net.Http.Json;
using Blacksmith.Application.Interfaces;
using Blacksmith.TestSupport;
using CloudServices.Api;
using CloudServices.Api.Controllers;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.AspNetCore.TestHost;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.DependencyInjection.Extensions;
using Xunit;

namespace Blacksmith.IntegrationTests;

public sealed class StorageObjectPolicyTests
{
    [Theory]
    [InlineData(null, true)]
    [InlineData("https://unapproved.example", false)]
    [InlineData("null", false)]
    [InlineData("https://tool.example/path", false)]
    [InlineData("https://tool.example/", false)]
    [InlineData("https://tool.example https://other.example", false)]
    public async Task Native_context_is_supported_and_browser_origins_are_denied_by_default(string? origin, bool accepted)
    {
        using var factory = new ObjectAccessApiFactory(); using var client = factory.CreateClient();
        using var request = factory.Request();
        if (origin is not null) request.Headers.TryAddWithoutValidation("Origin", origin);
        // A simple POST can reach the server regardless of permissive CORS response policy.
        request.Content = new StringContent("test", System.Text.Encoding.UTF8, "text/plain");
        Assert.Equal(accepted ? HttpStatusCode.OK : HttpStatusCode.Forbidden, (await client.SendAsync(request)).StatusCode);
        Assert.Equal(accepted ? 1 : 0, factory.Fixture.Verifications);
        Assert.Equal(accepted ? 1 : 0, factory.Fixture.Acquisitions);
    }

    [Theory]
    [InlineData("CloudStorageObjectAccess:Enabled", "false")]
    [InlineData("BlacksmithDeployment:Enabled", "false")]
    [InlineData("CloudStorageObjectAccess:AllowedHosts:0", "127.0.0.1")]
    public async Task Disabled_or_unapproved_request_never_reaches_admission_or_provider(string key, string value)
    {
        using var factory = new ObjectAccessApiFactory(new() { [key] = value }); using var client = factory.CreateClient();
        Assert.Equal(HttpStatusCode.Forbidden, (await client.SendAsync(factory.Request())).StatusCode);
        Assert.Equal(0, factory.Fixture.Acquisitions); Assert.Equal(0, factory.Fixture.Verifications);
    }

    [Fact]
    public async Task Production_environment_cannot_enable_object_access()
    {
        using var factory = new ObjectAccessApiFactory(environment: "Production"); using var client = factory.CreateClient();
        Assert.Equal(HttpStatusCode.Forbidden, (await client.SendAsync(factory.Request())).StatusCode);
        Assert.Equal(0, factory.Fixture.Acquisitions);
    }

    [Fact]
    public async Task Internal_calls_without_a_request_context_cannot_bypass_the_request_policy()
    {
        using var factory = new ObjectAccessApiFactory(); using var scope = factory.Services.CreateScope();
        var access = scope.ServiceProvider.GetRequiredService<IStorageObjectAccess>();
        var error = await Assert.ThrowsAsync<Blacksmith.Application.Exceptions.ResourceConflictException>(() =>
            access.ExecuteAsync(factory.Fixture.Resource.Id, (_, _) => Task.FromResult(true), default));
        Assert.Equal("object_access_denied", error.Code); Assert.Equal(0, factory.Fixture.Acquisitions);
    }

    [Theory]
    [InlineData("127.0.0.1")][InlineData("[::1]")]
    public async Task Explicit_loopback_hosts_are_supported(string host)
    {
        using var factory = new ObjectAccessApiFactory(new() { ["CloudStorageObjectAccess:AllowedHosts:0"] = host });
        using var client = factory.CreateClient();
        using var request = factory.Request(); request.Headers.Host = host;
        Assert.Equal(HttpStatusCode.OK, (await client.SendAsync(request)).StatusCode);
    }

    [Fact]
    public async Task Reviewed_isolated_network_configuration_uses_its_explicit_host_allowlist()
    {
        using var factory = new ObjectAccessApiFactory(new() {
            ["CloudStorageObjectAccess:Exposure"] = "IsolatedDevelopmentNetwork",
            ["CloudStorageObjectAccess:AllowedHosts:0"] = "blacksmith.test"
        }); using var client = factory.CreateClient();
        using var request = factory.Request(); request.Headers.Host = "blacksmith.test";
        Assert.Equal(HttpStatusCode.OK, (await client.SendAsync(request)).StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden, (await client.SendAsync(factory.Request())).StatusCode);
    }

    [Fact]
    public async Task Explicit_origin_allowlist_is_exact_and_duplicate_values_fail_closed()
    {
        using var factory = new ObjectAccessApiFactory(new() { ["CloudStorageObjectAccess:AllowedOrigins:0"] = "https://tool.example" });
        using var client = factory.CreateClient();
        using var allowed = factory.Request(); allowed.Headers.Add("Origin", "https://tool.example");
        Assert.Equal(HttpStatusCode.OK, (await client.SendAsync(allowed)).StatusCode);
        using var duplicate = factory.Request(); duplicate.Headers.TryAddWithoutValidation("Origin", new[] { "https://tool.example", "https://tool.example" });
        Assert.Equal(HttpStatusCode.Forbidden, (await client.SendAsync(duplicate)).StatusCode);
        Assert.Equal(1, factory.Fixture.Verifications);
    }

    [Fact]
    public async Task Host_and_frozen_project_are_checked_without_trusting_forwarded_headers_or_caller_overrides()
    {
        using var factory = new ObjectAccessApiFactory(); using var client = factory.CreateClient();
        using var hostile = factory.Request(); hostile.Headers.Host = "attacker.example";
        hostile.Headers.Add("X-Forwarded-Host", "localhost"); hostile.Headers.Add("X-Forwarded-For", "127.0.0.1");
        Assert.Equal(HttpStatusCode.Forbidden, (await client.SendAsync(hostile)).StatusCode);
        Assert.Equal(0, factory.Fixture.Verifications);
        using var request = factory.Request("?bucket=unrelated&project=unrelated");
        Assert.Equal(HttpStatusCode.OK, (await client.SendAsync(request)).StatusCode);
        Assert.Equal("example-project-123", factory.Fixture.VerifiedTarget!.ProjectId);
        Assert.Equal("blacksmith-object-fixture", factory.Fixture.VerifiedTarget.BucketName);
    }

    [Fact]
    public async Task Unapproved_frozen_project_is_denied_before_live_verification()
    {
        using var factory = new ObjectAccessApiFactory(new() { ["BlacksmithDeployment:ApprovedProjects:0"] = "different-project" });
        using var client = factory.CreateClient();
        Assert.Equal(HttpStatusCode.Forbidden, (await client.SendAsync(factory.Request())).StatusCode);
        Assert.Equal(0, factory.Fixture.Verifications); Assert.True(factory.Fixture.LastLease!.Released);
    }

    [Theory]
    [InlineData("MaxConcurrentOperations", "0")][InlineData("MaxConcurrentOperations", "17")]
    [InlineData("AdmissionTimeoutSeconds", "0")][InlineData("OperationTimeoutSeconds", "301")]
    [InlineData("Exposure", "")][InlineData("Exposure", "PublicInternet")]
    [InlineData("AllowedHosts:0", "*")][InlineData("AllowedOrigins:0", "*")]
    [InlineData("AllowedHosts:0", "attacker.example")]
    public void Unsafe_configuration_prevents_host_startup(string key, string value)
    {
        var configuration = new ConfigurationBuilder().AddInMemoryCollection(new Dictionary<string, string?> {
            ["CloudStorageObjectAccess:Enabled"] = "true", ["CloudStorageObjectAccess:Exposure"] = "HostLoopback",
            ["CloudStorageObjectAccess:" + key] = value
        }).Build();
        var services = new ServiceCollection(); services.AddSingleton<IConfiguration>(configuration);
        StorageObjectAccessOptions.Register(services);
        using var provider = services.BuildServiceProvider();
        // Exercise the actual startup validator directly, avoiding WebApplicationFactory's disposed-host exception wrapper.
        Assert.Throws<Microsoft.Extensions.Options.OptionsValidationException>(() =>
            provider.GetRequiredService<Microsoft.Extensions.Options.IStartupValidator>().Validate());
    }

    [Fact]
    public async Task Default_opt_out_blocks_listing_and_no_production_diagnostic_route_exists()
    {
        using var factory = new WebApplicationFactory<Program>(); using var client = factory.CreateClient();
        Assert.Equal(HttpStatusCode.Forbidden, (await client.GetAsync("/resources/" + Guid.NewGuid() + "/objects")).StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, (await client.GetAsync("/__tests/object-access/" + Guid.NewGuid())).StatusCode);
        Assert.False(factory.Services.GetRequiredService<Microsoft.Extensions.Options.IOptions<StorageObjectAccessOptions>>().Value.Enabled);
    }

    [Fact]
    public void Malformed_origin_and_duplicate_host_are_rejected_even_when_the_transport_preserves_empty_values()
    {
        using var factory = new ObjectAccessApiFactory(); using var scope = factory.Services.CreateScope();
        var contexts = scope.ServiceProvider.GetRequiredService<Microsoft.AspNetCore.Http.IHttpContextAccessor>();
        var policy = scope.ServiceProvider.GetRequiredService<IStorageObjectAccessPolicy>();
        foreach (var malformed in new[] { "empty-origin", "duplicate-origin", "duplicate-host" })
        {
            var context = new Microsoft.AspNetCore.Http.DefaultHttpContext(); context.Request.Host = new("localhost");
            if (malformed == "empty-origin") context.Request.Headers.Origin = "";
            if (malformed == "duplicate-origin") context.Request.Headers.Origin = new[] { "https://tool.example", "https://other.example" };
            if (malformed == "duplicate-host") context.Request.Headers.Host = new[] { "localhost", "attacker.example" };
            contexts.HttpContext = context;
            try { Assert.Equal("object_access_denied", Assert.Throws<Blacksmith.Application.Exceptions.ResourceConflictException>(policy.RequireAccess).Code); }
            finally { contexts.HttpContext = null; }
        }
        Assert.Equal(0, factory.Fixture.Acquisitions); Assert.Equal(0, factory.Fixture.Verifications);
    }

    [Theory]
    [InlineData("AllowedHosts")][InlineData("allowedhosts")]
    public void An_explicit_empty_host_allowlist_does_not_restore_default_hosts(string key)
    {
        var json = """{"CloudStorageObjectAccess":{"Enabled":true,"Exposure":"HostLoopback","HOSTS":[]}}""".Replace("HOSTS", key);
        using var stream = new MemoryStream(System.Text.Encoding.UTF8.GetBytes(json));
        var configuration = new ConfigurationBuilder().AddJsonStream(stream).Build();
        var services = new ServiceCollection(); services.AddSingleton<IConfiguration>(configuration);
        StorageObjectAccessOptions.Register(services); using var provider = services.BuildServiceProvider();
        Assert.Throws<Microsoft.Extensions.Options.OptionsValidationException>(() =>
            provider.GetRequiredService<Microsoft.Extensions.Options.IStartupValidator>().Validate());
    }
}

internal sealed class ObjectAccessApiFactory(Dictionary<string, string?>? overrides = null, string environment = "Development")
    : WebApplicationFactory<Program>
{
    public ObjectAccessFixture Fixture { get; } = new();
    public HttpRequestMessage Request(string query = "") => new(HttpMethod.Post, "/__tests/object-access/" + Fixture.Resource.Id + query);
    protected override void ConfigureWebHost(IWebHostBuilder builder)
    {
        builder.UseEnvironment(environment);
        builder.ConfigureAppConfiguration((_, configuration) => {
            var values = new Dictionary<string, string?> {
                ["CloudStorageObjectAccess:Enabled"] = "true", ["CloudStorageObjectAccess:Exposure"] = "HostLoopback",
                ["CloudStorageObjectAccess:AllowedHosts:0"] = "localhost",
                ["BlacksmithDeployment:Enabled"] = "true", ["BLACKSMITH_DEPLOYMENT_ENABLED"] = "true",
                ["BlacksmithDeployment:ApprovedProjects:0"] = "example-project-123"
            };
            if (overrides is not null) foreach (var pair in overrides) values[pair.Key] = pair.Value;
            configuration.AddInMemoryCollection(values);
        });
        builder.ConfigureTestServices(services => {
            services.AddControllers().AddApplicationPart(typeof(ObjectAccessProbeController).Assembly);
            services.RemoveAll<IResourceRepository>(); services.AddSingleton<IResourceRepository>(Fixture);
            services.RemoveAll<IDesignRepository>(); services.AddSingleton<IDesignRepository>(Fixture);
            services.RemoveAll<IStorageDeletionStore>(); services.AddSingleton<IStorageDeletionStore>(Fixture);
            services.RemoveAll<IStorageObjectAdmission>(); services.AddSingleton<IStorageObjectAdmission>(Fixture);
            services.RemoveAll<ICloudBucketVerifier>(); services.AddSingleton<ICloudBucketVerifier>(Fixture);
        });
    }
}

// Registered only by the isolated test host. Never compiled into the production API assembly.
[ApiController, ResourceConflictFilter, Route("__tests/object-access/{id:guid}")]
public sealed class ObjectAccessProbeController(IStorageObjectAccess access) : ControllerBase
{
    [HttpPost]
    public async Task<IActionResult> Execute(Guid id, CancellationToken ct) =>
        Ok(await access.ExecuteAsync(id, (target, _) => Task.FromResult(new { target.DeploymentId }), ct));
}
