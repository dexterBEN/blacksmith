using System.Net;
using System.Text.Json;
using Blacksmith.Application.Exceptions;
using Blacksmith.Application.Interfaces;
using Blacksmith.TestSupport;
using Microsoft.AspNetCore.DataProtection;
using Microsoft.AspNetCore.TestHost;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.DependencyInjection.Extensions;
using Xunit;

namespace Blacksmith.IntegrationTests;

public sealed class StorageObjectsApiTests
{
    private readonly RecordingObjectLister _provider = new();
    private Microsoft.AspNetCore.Mvc.Testing.WebApplicationFactory<Program> Host(ObjectAccessApiFactory basis, TimeProvider? clock = null) =>
        basis.WithWebHostBuilder(builder => builder.ConfigureTestServices(services => {
            services.RemoveAll<ICloudStorageObjectLister>(); services.AddSingleton<ICloudStorageObjectLister>(_provider);
            services.RemoveAll<IDataProtectionProvider>(); services.AddSingleton<IDataProtectionProvider>(new EphemeralDataProtectionProvider());
            if (clock is not null) { services.RemoveAll<TimeProvider>(); services.AddSingleton(clock); }
        }));
    private static string Path(ObjectAccessApiFactory host) => $"/resources/{host.Fixture.Resource.Id}/objects";

    [Fact]
    public async Task OpenApi_describes_the_actual_query_bounds_and_Kestrel_supports_the_URL_budget()
    {
        using var basis = new ObjectAccessApiFactory(); using var host = Host(basis); using var client = host.CreateClient();
        using var json = JsonDocument.Parse(await client.GetStringAsync("/swagger/v1/swagger.json"));
        var parameters = json.RootElement.GetProperty("paths").GetProperty("/resources/{resourceId}/objects")
            .GetProperty("get").GetProperty("parameters").EnumerateArray().ToDictionary(p => p.GetProperty("name").GetString()!);
        var size = parameters["pageSize"].GetProperty("schema");
        Assert.Equal("integer", size.GetProperty("type").GetString()); Assert.Equal(50, size.GetProperty("default").GetInt32());
        Assert.Equal(1, size.GetProperty("minimum").GetInt32()); Assert.Equal(200, size.GetProperty("maximum").GetInt32());
        Assert.Equal(8192, parameters["pageToken"].GetProperty("schema").GetProperty("maxLength").GetInt32());
        Assert.Equal(16384, host.Services.GetRequiredService<Microsoft.Extensions.Options.IOptions<Microsoft.AspNetCore.Server.Kestrel.Core.KestrelServerOptions>>()
            .Value.Limits.MaxRequestLineSize);
        Assert.Equal(0, _provider.Calls);
    }

    [Fact]
    public async Task Real_GET_route_preserves_query_encoding_json_types_and_multi_page_flow()
    {
        using var basis = new ObjectAccessApiFactory(); using var host = Host(basis); using var client = host.CreateClient();
        const string prefix = "文档/ x +%#? /";
        _provider.Pages.Enqueue(new([new(prefix, 15240, "application/pdf",
            new(2027, 1, 2, 12, 0, 0, TimeSpan.Zero), "9007199254740993")], "raw-private-provider-cursor"));
        _provider.Pages.Enqueue(new([], null));
        var response = await client.GetAsync(Path(basis) + "?prefix=" + Uri.EscapeDataString(prefix));
        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        using var json = JsonDocument.Parse(await response.Content.ReadAsStringAsync());
        var item = json.RootElement.GetProperty("objects")[0];
        Assert.Equal(prefix, item.GetProperty("name").GetString()); Assert.Equal(15240, item.GetProperty("sizeBytes").GetInt64());
        Assert.Equal("application/pdf", item.GetProperty("contentType").GetString());
        Assert.Equal("2027-01-02T12:00:00+00:00", item.GetProperty("updatedAt").GetString());
        Assert.Equal(JsonValueKind.String, item.GetProperty("generation").ValueKind);
        Assert.Equal("9007199254740993", item.GetProperty("generation").GetString());
        var token = json.RootElement.GetProperty("nextPageToken").GetString()!;
        Assert.DoesNotContain("raw-private-provider-cursor", token); Assert.Equal(prefix, _provider.Prefix); Assert.Equal(50, _provider.PageSize);
        Assert.True(basis.Fixture.LastLease!.Released);
        var second = await client.GetAsync(Path(basis) + "?prefix=" + Uri.EscapeDataString(prefix) + "&pageSize=50&pageToken=" + token);
        Assert.Equal(HttpStatusCode.OK, second.StatusCode);
        using var end = JsonDocument.Parse(await second.Content.ReadAsStringAsync());
        Assert.Empty(end.RootElement.GetProperty("objects").EnumerateArray());
        Assert.Equal(JsonValueKind.Null, end.RootElement.GetProperty("nextPageToken").ValueKind);
        Assert.Equal("raw-private-provider-cursor", _provider.RawToken); Assert.Equal(2, basis.Fixture.Verifications);
        Assert.Equal(2, _provider.Calls);
    }

    [Theory]
    [InlineData("pageSize=0")][InlineData("pageSize=201")][InlineData("pageSize=oops")][InlineData("pageSize=")]
    [InlineData("pageSize=+50")][InlineData("pageSize=1&pageSize=1")][InlineData("pageSize=1&PAGESIZE=1")]
    [InlineData("prefix=x&prefix=y")][InlineData("pageToken=a&pageToken=a")][InlineData("pageToken=")]
    [InlineData("bucket=caller-selected")][InlineData("projectId=caller-selected")][InlineData("prefix=%FF")][InlineData("prefix=%ZZ")]
    public async Task Invalid_or_repeated_queries_return_existing_error_envelope_before_admission(string query)
    {
        using var basis = new ObjectAccessApiFactory(); using var host = Host(basis);
        // HttpClient repairs "%ZZ" to "%25ZZ", a valid literal prefix. Preserve the malformed wire query here.
        var response = await host.Server.SendAsync(context => {
            context.Request.Method = "GET"; context.Request.Scheme = "http";
            context.Request.Host = new("localhost"); context.Request.Path = Path(basis);
            context.Request.QueryString = new("?" + query);
        });
        Assert.Equal(400, response.Response.StatusCode);
        using var json = JsonDocument.Parse(await new StreamReader(response.Response.Body).ReadToEndAsync());
        Assert.True(json.RootElement.TryGetProperty("code", out _)); Assert.True(json.RootElement.TryGetProperty("error", out _));
        Assert.Equal(0, basis.Fixture.Acquisitions); Assert.Equal(0, _provider.Calls);
    }

    [Theory]
    [InlineData("%252F", "%2F")][InlineData("%25ZZ", "%ZZ")][InlineData("a%2Bb", "a+b")][InlineData("a+b", "a b")]
    public async Task Exact_prefixes_are_decoded_once_and_valid_literal_percent_names_are_supported(string query, string expected)
    {
        using var basis = new ObjectAccessApiFactory(); using var host = Host(basis); using var client = host.CreateClient();
        Assert.Equal(HttpStatusCode.OK, (await client.GetAsync(Path(basis) + "?prefix=" + query)).StatusCode);
        Assert.Equal(expected, _provider.Prefix);
    }

    [Fact]
    public async Task Excessive_query_prefix_and_tokens_are_rejected_without_cloud_access()
    {
        using var basis = new ObjectAccessApiFactory(); using var host = Host(basis); using var client = host.CreateClient();
        foreach (var query in new[] { "prefix=" + new string('a', 1025), "pageToken=" + new string('a', 8193),
            "prefix=" + new string('a', 12289), "prefix=" + Uri.EscapeDataString(new string('文', 342)) })
            Assert.Equal(HttpStatusCode.BadRequest, (await client.GetAsync(Path(basis) + "?" + query)).StatusCode);
        Assert.Equal(0, basis.Fixture.Acquisitions); Assert.Equal(0, _provider.Calls);
    }

    [Fact]
    public async Task Omitted_and_empty_prefix_default_size_are_equivalent_but_context_changes_do_not_list()
    {
        using var basis = new ObjectAccessApiFactory(); using var host = Host(basis); using var client = host.CreateClient();
        _provider.Pages.Enqueue(new([], "raw"));
        using var json = JsonDocument.Parse(await client.GetStringAsync(Path(basis)));
        var token = json.RootElement.GetProperty("nextPageToken").GetString();
        Assert.Equal(HttpStatusCode.OK, (await client.GetAsync(Path(basis) + "?prefix=&pageSize=50&pageToken=" + token)).StatusCode);
        foreach (var change in new[] { "prefix=x", "pageSize=1" })
        {
            var response = await client.GetAsync(Path(basis) + "?" + change + "&pageToken=" + token);
            Assert.Equal(HttpStatusCode.BadRequest, response.StatusCode);
            Assert.Contains("invalid_page_token", await response.Content.ReadAsStringAsync());
        }
        Assert.Equal(2, _provider.Calls); Assert.Equal(4, basis.Fixture.Verifications);
        Assert.True(basis.Fixture.LastLease!.Released);
    }

    [Theory]
    [InlineData("expired")][InlineData("tampered")][InlineData("malformed")][InlineData("new-revision")]
    public async Task Rejected_cursors_never_reach_object_listing_after_readmission(string invalid)
    {
        var clock = new Clock();
        using var basis = new ObjectAccessApiFactory(); using var host = Host(basis, clock); using var client = host.CreateClient();
        _provider.Pages.Enqueue(new([], "private-provider-cursor"));
        using var json = JsonDocument.Parse(await client.GetStringAsync(Path(basis)));
        var token = json.RootElement.GetProperty("nextPageToken").GetString()!;
        switch (invalid)
        {
            case "expired": clock.Now += TimeSpan.FromMinutes(15); break;
            case "tampered": token = (token[0] == 'A' ? "B" : "A") + token[1..]; break;
            case "malformed": token = "notacursor"; break;
            case "new-revision": basis.Fixture.Resource.Revision++; basis.Fixture.Resource.Deployments.Single().ResourceRevision++; break;
        }
        var response = await client.GetAsync(Path(basis) + "?pageToken=" + token);
        Assert.Equal(HttpStatusCode.BadRequest, response.StatusCode);
        Assert.Contains("invalid_page_token", await response.Content.ReadAsStringAsync());
        Assert.Equal(1, _provider.Calls); Assert.Equal(2, basis.Fixture.Verifications);
        Assert.True(basis.Fixture.LastLease!.Released);
    }

    private sealed class Clock : TimeProvider
    {
        public DateTimeOffset Now { get; set; } = new(2027, 1, 2, 12, 0, 0, TimeSpan.Zero);
        public override DateTimeOffset GetUtcNow() => Now;
    }

    [Fact]
    public async Task Missing_ineligible_and_disabled_access_keep_foundation_statuses_and_never_list()
    {
        using var basis = new ObjectAccessApiFactory(); using var host = Host(basis); using var client = host.CreateClient();
        Assert.Equal(HttpStatusCode.NotFound, (await client.GetAsync($"/resources/{Guid.NewGuid()}/objects")).StatusCode);
        basis.Fixture.Resource.Revision++;
        Assert.Equal(HttpStatusCode.Conflict, (await client.GetAsync(Path(basis))).StatusCode);
        using var request = new HttpRequestMessage(HttpMethod.Get, Path(basis)); request.Headers.Add("Origin", "https://unapproved.example");
        Assert.Equal(HttpStatusCode.Forbidden, (await client.SendAsync(request)).StatusCode);
        Assert.Equal(0, _provider.Calls);
    }

    [Theory]
    [InlineData(400, "invalid_page_token")][InlineData(403, "provider_access_denied")][InlineData(404, "bucket_not_found")]
    [InlineData(503, "provider_unavailable")]
    public async Task Listing_errors_keep_safe_code_error_envelope_and_release_lease(int status, string code)
    {
        using var basis = new ObjectAccessApiFactory(); using var host = Host(basis); using var client = host.CreateClient();
        _provider.BeforeReturn = _ => throw new ResourceConflictException(code, "Safe listing failure.", status);
        var response = await client.GetAsync(Path(basis)); Assert.Equal(status, (int)response.StatusCode);
        using var json = JsonDocument.Parse(await response.Content.ReadAsStringAsync());
        Assert.Equal(code, json.RootElement.GetProperty("code").GetString()); Assert.Equal("Safe listing failure.", json.RootElement.GetProperty("error").GetString());
        Assert.True(basis.Fixture.LastLease!.Released);
    }

    [Fact]
    public async Task No_routes_for_unrelated_object_operations_are_exposed()
    {
        using var basis = new ObjectAccessApiFactory(); using var host = Host(basis); using var client = host.CreateClient();
        foreach (var method in new[] { HttpMethod.Post, HttpMethod.Put, HttpMethod.Delete })
            Assert.Equal(HttpStatusCode.MethodNotAllowed, (await client.SendAsync(new(method, Path(basis)))).StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, (await client.GetAsync(Path(basis) + "/some-object")).StatusCode);
        Assert.Equal(0, _provider.Calls);
    }
}
