using System.Text.Json;
using Blacksmith.Application.DTOs;
using Blacksmith.Application.Exceptions;
using Blacksmith.Application.Interfaces;
using Blacksmith.Application.Services;
using Blacksmith.Domain.Entities;
using Blacksmith.Infrastructure.Repositories;
using Blacksmith.TestSupport;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.AspNetCore.TestHost;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.DependencyInjection.Extensions;
using Microsoft.Extensions.Logging.Abstractions;
using Npgsql;
using Xunit;

namespace Blacksmith.PostgreSql.Tests;

public sealed class StorageObjectAdmissionTests : PostgreSqlTestDatabase
{
    private readonly ObjectAccessFixture _fixture = new();
    private readonly RecordingBucketProvider _cloud = new();
    private readonly RecordingObjectLister _objects = new();
    private Guid Id => _fixture.Resource.Id;
    private static TaskCompletionSource Gate() => new(TaskCreationOptions.RunContinuationsAsynchronously);
    private async Task Seed()
    {
        await using var db = CreateContext(); await db.Database.MigrateAsync();
        db.Resources.Add(_fixture.Resource); await db.SaveChangesAsync();
    }
    private WebApplicationFactory<CloudServices.Api.DeploymentPolicy> Host(StorageObjectAccessLimits? limits = null, int? commandTimeout = null)
    {
        limits ??= new(4, TimeSpan.FromSeconds(5), TimeSpan.FromSeconds(30));
        return new DeploymentApiFactory(o => o.UseNpgsql(ConnectionString, pg => { if (commandTimeout is int seconds) pg.CommandTimeout(seconds); }), cloud: _cloud).WithWebHostBuilder(builder =>
            builder.ConfigureTestServices(services => {
                services.RemoveAll<StorageObjectAccessLimits>(); services.AddSingleton(limits);
                services.RemoveAll<IStorageObjectAccessPolicy>(); services.AddSingleton<IStorageObjectAccessPolicy>(_fixture);
                services.RemoveAll<ICloudBucketVerifier>(); services.AddSingleton<ICloudBucketVerifier>(_fixture);
                services.RemoveAll<ICloudStorageObjectLister>(); services.AddSingleton<ICloudStorageObjectLister>(_objects);
                services.RemoveAll<IStorageObjectAdmission>();
                services.AddSingleton<IStorageObjectAdmission>(_ => new NpgsqlStorageObjectAdmission(ConnectionString, limits,
                    NullLogger<NpgsqlStorageObjectAdmission>.Instance));
            }));
    }
    private async Task<T> Object<T>(WebApplicationFactory<CloudServices.Api.DeploymentPolicy> host, Guid id,
        Func<StorageObjectTarget, CancellationToken, Task<T>> action, CancellationToken ct = default,
        StorageObjectAccessLimits? deadlines = null)
    {
        using var scope = host.Services.CreateScope();
        var services = scope.ServiceProvider;
        // Only the deliberately contending request gets a short deadline; cold startup retains normal limits.
        var access = deadlines is null ? services.GetRequiredService<IStorageObjectAccess>() : new StorageObjectAccess(
            services.GetRequiredService<IStorageObjectAccessPolicy>(), services.GetRequiredService<IStorageObjectAdmission>(),
            services.GetRequiredService<IResourceRepository>(), services.GetRequiredService<IDesignRepository>(),
            services.GetRequiredService<IStorageDeletionStore>(), services.GetRequiredService<IDeploymentTargetPolicy>(),
            services.GetRequiredService<ICloudBucketVerifier>(), deadlines);
        return await access.ExecuteAsync(id, action, ct);
    }
    private async Task Lifecycle(WebApplicationFactory<CloudServices.Api.DeploymentPolicy> host, bool deleting)
    {
        using var scope = host.Services.CreateScope();
        if (deleting)
            await scope.ServiceProvider.GetRequiredService<IStorageDeletionService>().DeleteAsync(LegacyDesign.Id, Id, Guid.NewGuid(), 1, default);
        else
        {
            using var configuration = JsonDocument.Parse(_fixture.Resource.Configuration!.Configuration);
            var body = JsonSerializer.SerializeToElement(new {
                name = "Updated display name", type = "gcp.storage.bucket",
                resourceTypeId = "10000000-0000-0000-0000-000000000002", x = 0, y = 0,
                configuration = new { schemaVersion = 1, configuration = configuration.RootElement }
            });
            await scope.ServiceProvider.GetRequiredService<IStorageDeploymentService>()
                .SaveAndDeployAsync(LegacyDesign.Id, Id, Guid.NewGuid(), body, false, 1, default);
        }
    }

    // Observe actual wait state, rather than infer exclusion from an arbitrary elapsed sleep.
    private async Task WaitForLockWait(string function)
    {
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(10));
        await using var connection = new NpgsqlConnection(ConnectionString); await connection.OpenAsync(deadline.Token);
        while (true)
        {
            await using var command = new NpgsqlCommand("SELECT count(*) FROM pg_stat_activity WHERE datname=current_database() AND wait_event='advisory' AND query LIKE $1", connection);
            command.Parameters.AddWithValue("%" + function + "%");
            if ((long)(await command.ExecuteScalarAsync(deadline.Token))! > 0) return;
            await Task.Delay(10, deadline.Token);
        }
    }
    private async Task<long> ObjectPid() => await Scalar<long>("SELECT pid::bigint FROM pg_stat_activity WHERE datname=current_database() AND application_name LIKE 'Blacksmith.ObjectAccess.%' LIMIT 1");
    private async Task AssertNoObjectLocks() => Assert.Equal(0L, await Scalar<long>("""
        SELECT count(*) FROM pg_locks l JOIN pg_stat_activity a ON a.pid=l.pid
        WHERE a.datname=current_database() AND a.application_name LIKE 'Blacksmith.ObjectAccess.%' AND l.locktype='advisory'
        """));

    private async Task<StorageObjectPage> List(WebApplicationFactory<CloudServices.Api.DeploymentPolicy> host, CancellationToken ct = default)
    {
        using var scope = host.Services.CreateScope();
        return await scope.ServiceProvider.GetRequiredService<IStorageObjectListing>().ListAsync(Id, new(), ct);
    }

    private async Task<string[]> Snapshot()
    {
        await using var db = CreateContext();
        var tables = db.Model.GetEntityTypes().Select(t => t.GetTableName()!).Distinct().Order().ToArray();
        var state = new List<string>();
        foreach (var table in tables)
            state.Add(await Scalar<string>($"SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY to_jsonb(t)::text), '[]')::text FROM \"{table}\" t"));
        return state.ToArray();
    }

    [PostgreSqlFact]
    public async Task Listing_holds_the_shared_lease_through_provider_completion_before_deployment() => await ListingBlocksLifecycle(false);
    [PostgreSqlFact]
    public async Task Listing_holds_the_shared_lease_through_provider_completion_before_deletion() => await ListingBlocksLifecycle(true);
    private async Task ListingBlocksLifecycle(bool deleting)
    {
        await Seed(); await using var host = Host(); var entered = Gate(); var release = Gate(); var finished = Gate();
        var before = await Snapshot();
        _objects.BeforeReturn = async ct => {
            entered.SetResult();
            try { await release.Task.WaitAsync(ct); }
            finally { finished.SetResult(); }
        };
        var listing = List(host);
        await entered.Task.WaitAsync(TimeSpan.FromSeconds(10));
        Assert.Equal(1L, await Scalar<long>("SELECT count(*) FROM pg_locks l JOIN pg_stat_activity a ON a.pid=l.pid WHERE a.datname=current_database() AND a.application_name LIKE 'Blacksmith.ObjectAccess.%' AND l.locktype='advisory' AND l.granted"));
        Assert.Equal(before, await Snapshot()); // Actual listing path has made no application-table changes.
        var lifecycle = Lifecycle(host, deleting);
        try
        {
            await WaitForLockWait("pg_advisory_xact_lock");
            Assert.False(lifecycle.IsCompleted); Assert.False(finished.Task.IsCompleted);
            Assert.Equal(0, _cloud.Creates); Assert.Equal(0, _cloud.Deletes);
        }
        finally { release.TrySetResult(); }
        Assert.Empty((await listing).Objects); Assert.True(finished.Task.IsCompleted);
        await lifecycle.WaitAsync(TimeSpan.FromSeconds(15));
        Assert.Equal(1, deleting ? _cloud.Deletes : _cloud.Creates); await AssertNoObjectLocks();
    }

    [PostgreSqlFact]
    public async Task Cancelled_listing_releases_the_lease_and_preserves_database_state() => await ListingFailure(true);
    [PostgreSqlFact]
    public async Task Failed_listing_releases_the_lease_and_preserves_database_state() => await ListingFailure(false);
    private async Task ListingFailure(bool cancel)
    {
        await Seed(); await using var host = Host(); var entered = Gate(); var release = Gate();
        var before = await Snapshot(); using var cancellation = new CancellationTokenSource();
        _objects.BeforeReturn = async ct => {
            entered.SetResult(); await release.Task.WaitAsync(ct);
            throw new ResourceConflictException("provider_unavailable", "Safe listing failure.", 503);
        };
        var listing = List(host, cancellation.Token);
        await entered.Task.WaitAsync(TimeSpan.FromSeconds(10));
        if (cancel) cancellation.Cancel(); else release.SetResult();
        if (cancel) await Assert.ThrowsAnyAsync<OperationCanceledException>(() => listing);
        else Assert.Equal("provider_unavailable", (await Assert.ThrowsAsync<ResourceConflictException>(() => listing)).Code);
        await AssertNoObjectLocks(); Assert.Equal(before, await Snapshot());
        _objects.BeforeReturn = null;
        Assert.Empty((await List(host)).Objects); await AssertNoObjectLocks(); Assert.Equal(before, await Snapshot());
        Assert.Equal(0, _cloud.Creates); Assert.Equal(0, _cloud.Deletes);
    }

    [PostgreSqlFact]
    public async Task Shared_operation_blocks_actual_deployment_admission_until_callback_finishes()
        => await BlocksLifecycle(false);
    [PostgreSqlFact]
    public async Task Shared_operation_blocks_actual_deletion_admission_until_callback_finishes()
        => await BlocksLifecycle(true);

    [PostgreSqlFact]
    public async Task Deployment_admission_timeout_is_controlled_and_does_not_dispatch_cloud_work() => await LifecycleTimeout(false);
    [PostgreSqlFact]
    public async Task Deletion_admission_timeout_is_controlled_and_does_not_dispatch_cloud_work() => await LifecycleTimeout(true);
    private async Task LifecycleTimeout(bool deleting)
    {
        await Seed(); await using var host = Host(commandTimeout: 1); var entered = Gate(); var release = Gate();
        var accessing = Object(host, Id, async (_, ct) => { entered.SetResult(); await release.Task.WaitAsync(ct); return true; });
        try
        {
            await entered.Task.WaitAsync(TimeSpan.FromSeconds(10));
            var error = await Assert.ThrowsAsync<ResourceConflictException>(() => Lifecycle(host, deleting));
            Assert.Equal("resource_lifecycle_busy", error.Code); Assert.Equal(503, error.Status);
            Assert.Equal(0, _cloud.Creates); Assert.Equal(0, _cloud.Deletes);
        }
        finally { release.TrySetResult(); await accessing; }
        // The failed lock acquisition transaction was disposed; the same lifecycle path can be admitted afterwards.
        await Lifecycle(host, deleting); await AssertNoObjectLocks();
    }
    private async Task BlocksLifecycle(bool deleting)
    {
        await Seed(); await using var host = Host();
        var entered = Gate(); var release = Gate();
        var accessing = Object(host, Id, async (_, ct) => { entered.SetResult(); await release.Task.WaitAsync(ct); return true; });
        await entered.Task.WaitAsync(TimeSpan.FromSeconds(10));
        var lifecycle = Lifecycle(host, deleting);
        try
        {
            await WaitForLockWait("pg_advisory_xact_lock");
            Assert.False(lifecycle.IsCompleted); Assert.Equal(0, _cloud.Creates); Assert.Equal(0, _cloud.Deletes);
            Assert.Equal(0L, await Scalar<long>("SELECT count(*) FROM pg_stat_activity WHERE datname=current_database() AND application_name LIKE 'Blacksmith.ObjectAccess.%' AND state='idle in transaction'"));
        }
        finally { release.TrySetResult(); }
        Assert.True(await accessing); await lifecycle.WaitAsync(TimeSpan.FromSeconds(15));
        Assert.Equal(1, deleting ? _cloud.Deletes : _cloud.Creates); await AssertNoObjectLocks();
    }

    [PostgreSqlFact]
    public async Task Deployment_claim_committed_first_is_seen_as_ineligible_before_verification() => await ReverseOrdering(false);
    [PostgreSqlFact]
    public async Task Deletion_receipt_committed_first_is_seen_as_ineligible_before_verification() => await ReverseOrdering(true);
    private async Task ReverseOrdering(bool deleting)
    {
        await Seed(); await using var host = Host(); var entered = Gate(); var release = Gate();
        async Task Hold() { entered.SetResult(); await release.Task.WaitAsync(TimeSpan.FromSeconds(20)); }
        if (deleting) _cloud.BeforeDelete = Hold; else _cloud.BeforeCreate = Hold;
        var lifecycle = Lifecycle(host, deleting);
        try
        {
            await Task.WhenAny(entered.Task, lifecycle).WaitAsync(TimeSpan.FromSeconds(10));
            if (lifecycle.IsCompleted) await lifecycle; // Surface fixture errors rather than obscure them as a gate timeout.
            await entered.Task.WaitAsync(TimeSpan.FromSeconds(10));
            Assert.Equal(1L, await Scalar<long>(deleting ? "SELECT count(*) FROM storage_deletions WHERE \"Status\"='pending'" :
                "SELECT count(*) FROM storage_deployments WHERE status='pending'"));
            var error = await Assert.ThrowsAsync<ResourceConflictException>(() => Object(host, Id, (_, _) => Task.FromResult(true)));
            Assert.Equal("resource_not_eligible", error.Code); Assert.Equal(0, _fixture.Verifications); await AssertNoObjectLocks();
        }
        finally { release.TrySetResult(); }
        await lifecycle.WaitAsync(TimeSpan.FromSeconds(15));
    }

    [PostgreSqlFact]
    public async Task Independent_hosts_can_hold_shared_leases_for_the_same_resource()
    {
        await Seed(); await using var first = Host(); await using var second = Host();
        var entered1 = Gate(); var entered2 = Gate(); var release = Gate();
        var one = Object(first, Id, async (_, ct) => { entered1.SetResult(); await release.Task.WaitAsync(ct); return true; });
        var two = Object(second, Id, async (_, ct) => { entered2.SetResult(); await release.Task.WaitAsync(ct); return true; });
        try
        {
            await Task.WhenAll(entered1.Task, entered2.Task).WaitAsync(TimeSpan.FromSeconds(10));
            Assert.Equal(2L, await Scalar<long>("SELECT count(*) FROM pg_locks l JOIN pg_stat_activity a ON a.pid=l.pid WHERE a.datname=current_database() AND a.application_name LIKE 'Blacksmith.ObjectAccess.%' AND l.mode='ShareLock' AND l.granted"));
        }
        finally { release.TrySetResult(); }
        Assert.True(await one); Assert.True(await two); await AssertNoObjectLocks();
    }

    [PostgreSqlFact]
    public async Task Exclusive_lock_for_one_resource_does_not_block_an_independent_resource()
    {
        await Seed(); var other = ObjectAccessFixture.CreateResource("blacksmith-object-second"); other.X = 1;
        await using (var db = CreateContext()) { db.Resources.Add(other); await db.SaveChangesAsync(); }
        await using var host = Host(); using var scope = host.Services.CreateScope();
        await using var exclusive = await scope.ServiceProvider.GetRequiredService<IStorageDeploymentStore>().LockResourceAsync(Id, default);
        Assert.True(await Object(host, other.Id, (_, _) => Task.FromResult(true)).WaitAsync(TimeSpan.FromSeconds(5)));
        await AssertNoObjectLocks();
    }

    [PostgreSqlFact]
    public async Task Admission_timeout_and_request_cancellation_under_exclusive_contention_do_not_leak_sessions()
    {
        await Seed(); await using var host = Host(new(1, TimeSpan.FromSeconds(5), TimeSpan.FromSeconds(10)));
        using (var warm = host.Services.CreateScope())
        {
            using var startup = new CancellationTokenSource(TimeSpan.FromSeconds(10));
            await using var lease = await warm.ServiceProvider.GetRequiredService<IStorageObjectAdmission>().AcquireAsync(Id, startup.Token);
        }
        using (var scope = host.Services.CreateScope())
        {
            await using var exclusive = await scope.ServiceProvider.GetRequiredService<IStorageDeploymentStore>().LockResourceAsync(Id, default);
            var blocked = Object(host, Id, (_, _) => Task.FromResult(true), deadlines: new(1, TimeSpan.FromSeconds(1), TimeSpan.FromSeconds(10)));
            await WaitForLockWait("pg_advisory_lock_shared");
            var timeout = await Assert.ThrowsAsync<ResourceConflictException>(() => blocked);
            Assert.Equal("object_access_busy", timeout.Code);
            await using var cancellationHost = Host();
            using var request = new CancellationTokenSource();
            var cancelled = Object(cancellationHost, Id, (_, _) => Task.FromResult(true), request.Token);
            await WaitForLockWait("pg_advisory_lock_shared"); request.Cancel();
            await Assert.ThrowsAnyAsync<OperationCanceledException>(() => cancelled);
        }
        Assert.True(await Object(host, Id, (_, _) => Task.FromResult(true))); await AssertNoObjectLocks();
    }

    [PostgreSqlFact]
    public async Task Concurrency_is_bounded_and_a_released_connection_is_reused_without_retaining_a_lock()
    {
        await Seed(); await using var host = Host(new(1, TimeSpan.FromSeconds(5), TimeSpan.FromSeconds(10)));
        var entered = Gate(); var release = Gate();
        var first = Object(host, Id, async (_, ct) => { entered.SetResult(); await release.Task.WaitAsync(ct); return true; });
        long pid;
        try
        {
            await Task.WhenAny(entered.Task, first).WaitAsync(TimeSpan.FromSeconds(15));
            if (first.IsCompleted) await first;
            await entered.Task.WaitAsync(TimeSpan.FromSeconds(5)); pid = await ObjectPid();
            var busy = await Assert.ThrowsAsync<ResourceConflictException>(() => Object(host, Id, (_, _) => Task.FromResult(true),
                deadlines: new(1, TimeSpan.FromSeconds(1), TimeSpan.FromSeconds(10))));
            Assert.Equal("object_access_busy", busy.Code);
        }
        finally { release.TrySetResult(); }
        Assert.True(await first); await AssertNoObjectLocks();
        Assert.Equal(pid, await Object(host, Id, async (_, _) => await ObjectPid()));
        await AssertNoObjectLocks();
    }

    [PostgreSqlFact]
    public async Task Callback_exception_releases_and_allows_pool_reuse() => await Releases("exception");
    [PostgreSqlFact]
    public async Task Provider_exception_releases_and_allows_pool_reuse() => await Releases("provider");
    [PostgreSqlFact]
    public async Task Request_cancellation_releases_and_allows_pool_reuse() => await Releases("request");
    [PostgreSqlFact]
    public async Task Operation_deadline_releases_and_allows_pool_reuse() => await Releases("deadline");
    [PostgreSqlFact]
    public async Task Eligibility_failure_releases_and_allows_pool_reuse() => await Releases("eligibility");
    [PostgreSqlFact]
    public async Task Verification_denial_releases_and_allows_pool_reuse() => await Releases("verification");
    private async Task Releases(string mode)
    {
        await Seed(); await using var host = Host(new(1, TimeSpan.FromSeconds(5),
            mode == "deadline" ? TimeSpan.FromSeconds(1) : TimeSpan.FromSeconds(10)));
        if (mode == "provider") _fixture.BeforeVerify = _ => throw new InvalidOperationException("private-provider-failure");
        if (mode == "verification") _fixture.VerificationResult = new("failed", "unrelated_bucket");
        if (mode == "eligibility")
        {
            await using var db = CreateContext(); var resource = await db.Resources.SingleAsync(); resource.Revision = 2; await db.SaveChangesAsync();
        }
        using var request = new CancellationTokenSource();
        var task = Object<bool>(host, Id, async (_, ct) => {
            if (mode == "exception") throw new InvalidOperationException("private-callback-failure");
            if (mode == "request") request.Cancel();
            await Task.Delay(Timeout.Infinite, ct); return false;
        }, request.Token);
        if (mode == "request") await Assert.ThrowsAnyAsync<OperationCanceledException>(() => task);
        else await Assert.ThrowsAsync<ResourceConflictException>(() => task);
        await AssertNoObjectLocks(); _fixture.BeforeVerify = null; _fixture.VerificationResult = null;
        if (mode == "eligibility")
        {
            await using var db = CreateContext(); var resource = await db.Resources.SingleAsync(); resource.Revision = 1; await db.SaveChangesAsync();
        }
        Assert.True(await Object(host, Id, (_, _) => Task.FromResult(true))); await AssertNoObjectLocks();
    }

    [PostgreSqlFact]
    public async Task Save_only_edit_cannot_redirect_an_admitted_target_and_next_access_rechecks_revision()
    {
        await Seed(); await using var host = Host(); var entered = Gate(); var release = Gate();
        var operation = Object(host, Id, async (target, ct) => {
            entered.SetResult(); await release.Task.WaitAsync(ct); return target;
        });
        try
        {
            await entered.Task.WaitAsync(TimeSpan.FromSeconds(5));
            using var scope = host.Services.CreateScope();
            var body = JsonSerializer.SerializeToElement(new {
                name = "Edited desired bucket", type = "gcp.storage.bucket",
                resourceTypeId = "10000000-0000-0000-0000-000000000002", x = 0, y = 0,
                configuration = new { schemaVersion = 1, configuration = new {
                    projectId = "example-project-123", bucketName = "blacksmith-new-desired", location = "europe-west9"
                } }
            });
            var saved = await scope.ServiceProvider.GetRequiredService<IResourceService>()
                .WriteConfiguredAsync(LegacyDesign.Id, Id, body, false, 1, default);
            Assert.Equal(2, saved.Resource.Revision);
            Assert.Equal("resource_not_eligible", (await Assert.ThrowsAsync<ResourceConflictException>(() =>
                Object(host, Id, (_, _) => Task.FromResult(true)))).Code);
            Assert.Equal(1, _fixture.Verifications);
        }
        finally { release.TrySetResult(); }
        var frozen = await operation; Assert.Equal("blacksmith-object-fixture", frozen.Bucket.BucketName);
        Assert.Equal(1, frozen.ResourceRevision); Assert.Equal(0, _cloud.Creates); await AssertNoObjectLocks();
    }

    [PostgreSqlFact]
    public async Task Known_connection_loss_cancels_the_callback_and_discards_the_session()
    {
        await Seed(); await using var host = Host(); var entered = Gate(); var exited = Gate();
        var operation = Object(host, Id, async (_, ct) => {
            entered.SetResult();
            try { await Task.Delay(Timeout.Infinite, ct); return false; }
            finally { exited.SetResult(); }
        });
        await entered.Task.WaitAsync(TimeSpan.FromSeconds(5));
        var pid = await ObjectPid();
        await using (var killer = new NpgsqlConnection(ConnectionString))
        {
            await killer.OpenAsync(); await using var terminate = new NpgsqlCommand("SELECT pg_terminate_backend($1)", killer);
            terminate.Parameters.AddWithValue(checked((int)pid)); Assert.True((bool)(await terminate.ExecuteScalarAsync())!);
        }
        await exited.Task.WaitAsync(TimeSpan.FromSeconds(8));
        var error = await Assert.ThrowsAsync<ResourceConflictException>(() => operation);
        Assert.Equal("object_access_lost", error.Code); Assert.Equal(503, error.Status);
        Assert.True(await Object(host, Id, (_, _) => Task.FromResult(true))); await AssertNoObjectLocks();
    }
}
