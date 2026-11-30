using System.Collections.Concurrent;
using Blacksmith.Application.Interfaces;
using Blacksmith.Infrastructure.Persistence;
using CloudServices.Api;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.AspNetCore.TestHost;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.DependencyInjection.Extensions;

namespace Blacksmith.TestSupport;

// Test-only composition. Production never has a configuration switch to choose a fake provider.
public sealed class DeploymentApiFactory(Action<DbContextOptionsBuilder<BlacksmithDbContext>> database,
    string environment = "Development", bool enabled = true, RecordingBucketProvider? cloud = null) : WebApplicationFactory<DeploymentPolicy>
{
    public RecordingBucketProvider Cloud { get; } = cloud ?? new();
    protected override void ConfigureWebHost(IWebHostBuilder builder)
    {
        builder.UseEnvironment(environment);
        builder.ConfigureAppConfiguration((_, config) => {
            // WebApplicationFactory applies this overlay after startup projection.
            // Override both views from the same fixture values, and clear inherited
            // projects so the fake provider never approves SDK process targets.
            var settings = config.Build().AsEnumerable()
                .Where(pair => pair.Key.StartsWith("BLACKSMITH_DEPLOYMENT_APPROVED_PROJECTS_", StringComparison.OrdinalIgnoreCase) ||
                               pair.Key.StartsWith("BlacksmithDeployment:ApprovedProjects:", StringComparison.OrdinalIgnoreCase))
                .ToDictionary(pair => pair.Key, _ => (string?)null, StringComparer.OrdinalIgnoreCase);
            settings["BLACKSMITH_DEPLOYMENT_ENABLED"] = settings["BlacksmithDeployment:Enabled"] = enabled.ToString();
            settings["BLACKSMITH_DEPLOYMENT_APPROVED_PROJECTS_0"] =
                settings["BlacksmithDeployment:ApprovedProjects:0"] = "example-project-123";
            config.AddInMemoryCollection(settings);
        });
        builder.ConfigureTestServices(services => {
            services.RemoveAll<BlacksmithDbContext>();
            services.AddScoped(_ => { var options = new DbContextOptionsBuilder<BlacksmithDbContext>(); database(options); return new BlacksmithDbContext(options.Options); });
            services.RemoveAll<ICloudBucketProvisioner>();
            services.AddSingleton<ICloudBucketProvisioner>(Cloud);
            services.RemoveAll<ICloudBucketDeleter>();
            services.AddSingleton<ICloudBucketDeleter>(Cloud);
        });
    }
}

public sealed class RecordingBucketProvider : ICloudBucketProvisioner, ICloudBucketDeleter
{
    private int _creates, _inspections;
    public int Creates => _creates;
    public int Inspections => _inspections;
    public int Buckets => _buckets.Count;
    private readonly ConcurrentDictionary<string,int> _attempts = new();
    public TaskCompletionSource? Entered { get; set; }
    public TaskCompletionSource? Continue { get; set; }
    public Func<Task>? BeforeCreate { get; set; }
    private readonly ConcurrentDictionary<string, (CloudBucketTarget Target, string Marker)> _buckets = new();
    public async Task<CloudBucketResult> EnsureAsync(CloudBucketTarget target, string marker, CancellationToken ct)
    {
        Interlocked.Increment(ref _creates);
        if (BeforeCreate is not null) await BeforeCreate();
        Entered?.TrySetResult();
        if (Continue is not null) await Continue.Task.WaitAsync(ct);
        var attempt = _attempts.AddOrUpdate(target.BucketName,1,(_,previous)=>previous+1);
        if (target.BucketName.EndsWith("-retry") && attempt==1) return new("failed","provider_rejected");
        if (target.BucketName.EndsWith("-reject")) return new("failed", "provider_rejected");
        _buckets.TryAdd(target.BucketName, (target, marker));
        if (target.BucketName.EndsWith("-lost") || target.BucketName.EndsWith("-retry")) return new("unknown", "provider_timeout");
        return Verify(target, marker);
    }
    public Task<CloudBucketResult> InspectAsync(CloudBucketTarget target, string marker, CancellationToken ct)
    {
        Interlocked.Increment(ref _inspections);
        return Task.FromResult(Verify(target, marker));
    }
    public int Deletes { get; private set; }
    public int DeletionInspections { get; private set; }
    public string? DeleteFailure { get; set; }
    public bool LoseDeleteResponse { get; set; }
    public Func<Task>? BeforeDelete { get; set; }
    public async Task<CloudBucketResult> DeleteEmptyAsync(CloudBucketTarget target, string marker, CancellationToken ct)
    {
        Deletes++;
        if (BeforeDelete is not null) await BeforeDelete();
        if (DeleteFailure is not null) return new("failed", DeleteFailure);
        if (!_buckets.ContainsKey(target.BucketName)) return new("succeeded", "bucket_absent");
        var verified = Verify(target, marker);
        if (verified.Status != "succeeded") return verified;
        _buckets.TryRemove(target.BucketName, out _);
        return LoseDeleteResponse ? new("unknown", "provider_timeout") : new("succeeded", "bucket_deleted");
    }
    public Task<CloudBucketResult> InspectDeletionAsync(CloudBucketTarget target, string marker, CancellationToken ct)
    {
        DeletionInspections++;
        if (!_buckets.ContainsKey(target.BucketName)) return Task.FromResult(new CloudBucketResult("succeeded", "bucket_absent"));
        var verified = Verify(target, marker);
        return Task.FromResult(verified.Status == "succeeded" ? new CloudBucketResult("failed", "bucket_still_exists") : verified);
    }
    public void AddUnrelated(CloudBucketTarget target) => _buckets[target.BucketName] = (target, "unrelated-marker");
    private CloudBucketResult Verify(CloudBucketTarget target, string marker) =>
        !_buckets.TryGetValue(target.BucketName, out var found) ? new("unknown", "bucket_not_found") :
        found.Target != target || found.Marker != marker ? new("failed", "unrelated_bucket") :
        new("succeeded", "verified", new("123456789", target.BucketName, "1"));
}
