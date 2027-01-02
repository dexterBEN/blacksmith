using System.Text.Json;
using Blacksmith.Application.Exceptions;
using Blacksmith.Application.Interfaces;
using Blacksmith.TestSupport;
using Xunit;

namespace Blacksmith.Application.Tests;

public sealed class StorageObjectAccessTests
{
    [Fact]
    public async Task Verified_frozen_target_is_used_inside_lease_and_never_contains_private_marker()
    {
        var fixture = new ObjectAccessFixture();
        var deployed = fixture.Resource.Deployments.Single();
        var marker = deployed.OwnershipMarker;
        fixture.BeforeVerify = _ => {
            fixture.Resource.Revision++;
            fixture.Resource.Configuration!.Configuration = "{}";
            deployed.BucketName = "edited-after-admission";
            return Task.CompletedTask;
        };
        var target = await fixture.Access().ExecuteAsync(fixture.Resource.Id, (target, ct) => {
            Assert.False(fixture.LastLease!.Released);
            Assert.Equal(1, fixture.Verifications);
            return Task.FromResult(target);
        }, default);
        Assert.Equal("blacksmith-object-fixture", target.Bucket.BucketName);
        Assert.Equal(1, target.ResourceRevision);
        Assert.Equal(marker, fixture.VerifiedMarker);
        Assert.Equal("example-project-123", fixture.ApprovedProject);
        Assert.DoesNotContain(marker, JsonSerializer.Serialize(target));
        Assert.DoesNotContain(marker, target.ToString());
        Assert.True(fixture.LastLease!.Released);
    }

    [Theory]
    [InlineData("design")][InlineData("type")][InlineData("classification")][InlineData("configuration")]
    [InlineData("schema")][InlineData("json")][InlineData("frozen-json")][InlineData("hash")]
    [InlineData("stale")][InlineData("failed")][InlineData("pending")][InlineData("unknown")]
    [InlineData("expired")][InlineData("ownership")][InlineData("marker")][InlineData("remote")]
    [InlineData("metageneration")][InlineData("project")][InlineData("association")][InlineData("successful-lease")]
    public async Task Ineligible_resources_fail_before_verification_and_release_admission(string problem)
    {
        var fixture = new ObjectAccessFixture(); var resource = fixture.Resource; var deployment = resource.Deployments.Single();
        switch (problem)
        {
            case "design": fixture.DesignExists = false; break;
            case "type": resource.Type = "gcp.compute.instance"; break;
            case "classification": resource.ResourceTypeId = Guid.NewGuid(); break;
            case "configuration": resource.Configuration = null; break;
            case "schema": resource.Configuration!.SchemaVersion = 2; break;
            case "json": resource.Configuration!.Configuration = "invalid"; break;
            case "frozen-json": deployment.Configuration = "{}"; break;
            case "hash": deployment.ConfigurationHash = "wrong"; break;
            case "stale": resource.Revision = 2; break;
            case "failed": deployment.Status = "failed"; break;
            case "pending": deployment.Status = "pending"; break;
            case "unknown": deployment.Status = "unknown"; break;
            case "expired": deployment.Status = "pending"; deployment.LeaseUntilUtc = DateTime.UtcNow.AddMinutes(-1); break;
            case "ownership": deployment.OwnershipVerified = false; break;
            case "marker": deployment.OwnershipMarker = "private-invalid-marker"; break;
            case "remote": deployment.RemoteBucketId = null; break;
            case "metageneration": deployment.RemoteMetageneration = "0"; break;
            case "project": deployment.ProjectId = "different-project"; break;
            case "association": deployment.DesignId = Guid.NewGuid(); break;
            case "successful-lease": deployment.LeaseUntilUtc = DateTime.UtcNow.AddMinutes(1); break;
        }
        var error = await Assert.ThrowsAsync<ResourceConflictException>(() => fixture.Access().ExecuteAsync<bool>(resource.Id,
            (_, _) => throw new InvalidOperationException("Callback must never run"), default));
        Assert.Equal("resource_not_eligible", error.Code);
        Assert.Equal(0, fixture.Verifications); Assert.True(fixture.LastLease!.Released);
    }

    [Theory]
    [InlineData("pending")][InlineData("failed")][InlineData("unknown")][InlineData("succeeded")]
    public async Task Every_deletion_receipt_freezes_object_access(string state)
    {
        var f = new ObjectAccessFixture(); f.Deletion = new() { ResourceId = f.Resource.Id, Status = state };
        var error = await Assert.ThrowsAsync<ResourceConflictException>(() => f.Access().ExecuteAsync(f.Resource.Id,
            (_, _) => Task.FromResult(false), default));
        Assert.Equal("resource_not_eligible", error.Code); Assert.Equal(0, f.Verifications); Assert.True(f.LastLease!.Released);
    }

    [Fact]
    public async Task Unknown_resource_and_missing_current_deployment_do_not_fall_back()
    {
        var f = new ObjectAccessFixture();
        var error = await Assert.ThrowsAsync<ResourceConflictException>(() => f.Access().ExecuteAsync(Guid.NewGuid(),
            (_, _) => Task.FromResult(false), default));
        Assert.Equal(404, error.Status);
        f.Resource.Deployments.Clear();
        error = await Assert.ThrowsAsync<ResourceConflictException>(() => f.Access().ExecuteAsync(f.Resource.Id,
            (_, _) => Task.FromResult(false), default));
        Assert.Equal("resource_not_eligible", error.Code); Assert.Equal(0, f.Verifications);
    }

    [Fact]
    public async Task Current_revision_wins_over_timestamps_and_older_success_is_never_a_fallback()
    {
        var f = new ObjectAccessFixture(); var original = f.Resource.Deployments.Single(); f.Resource.Revision = 2;
        var newer = new Blacksmith.Domain.Entities.StorageDeployment {
            Id = Guid.NewGuid(), ResourceId = f.Resource.Id, DesignId = f.Resource.DesignId, ResourceRevision = 2,
            ProjectId = original.ProjectId, BucketName = original.BucketName, Location = original.Location,
            OwnershipMarker = original.OwnershipMarker, Configuration = original.Configuration,
            ConfigurationHash = original.ConfigurationHash, RemoteProjectNumber = original.RemoteProjectNumber,
            RemoteBucketId = original.RemoteBucketId, RemoteMetageneration = original.RemoteMetageneration,
            CurrentAttemptId = Guid.NewGuid(), OwnershipVerified = true, Status = "failed"
        };
        f.Resource.Deployments.Add(newer);
        Assert.Equal("resource_not_eligible", (await Assert.ThrowsAsync<ResourceConflictException>(() =>
            f.Access().ExecuteAsync(f.Resource.Id, (_, _) => Task.FromResult(true), default))).Code);
        // A failed older revision has a later timestamp; it must not replace the valid current revision.
        original.Status = "failed"; original.CreatedAtUtc = DateTime.UtcNow.AddDays(1); newer.Status = "succeeded";
        var selected = await f.Access().ExecuteAsync(f.Resource.Id, (target, _) => Task.FromResult(target), default);
        Assert.Equal(newer.Id, selected.DeploymentId);
        original.BucketName = "contradictory-history";
        Assert.Equal("resource_not_eligible", (await Assert.ThrowsAsync<ResourceConflictException>(() =>
            f.Access().ExecuteAsync(f.Resource.Id, (_, _) => Task.FromResult(true), default))).Code);
    }

    [Fact]
    public async Task Verified_metadata_changes_are_allowed_without_treating_metageneration_as_identity()
    {
        var f = new ObjectAccessFixture { VerificationResult = new("succeeded", "verified",
            new("123456789", "blacksmith-object-fixture", "2")) };
        Assert.Equal("2", await f.Access().ExecuteAsync(f.Resource.Id, (target, _) => Task.FromResult(target.Identity.Metageneration), default));
    }

    [Theory]
    [InlineData("bucket_not_found", "failed", 404)]
    [InlineData("provider_access_denied", "failed", 403)]
    [InlineData("unrelated_bucket", "failed", 409)]
    [InlineData("provider_unavailable", "unknown", 503)]
    public async Task Verification_failure_prevents_callback_and_releases_lease(string code, string state, int status)
    {
        var f = new ObjectAccessFixture { VerificationResult = new(state, code) };
        var error = await Assert.ThrowsAsync<ResourceConflictException>(() => f.Access().ExecuteAsync<bool>(f.Resource.Id,
            (_, _) => throw new InvalidOperationException("Callback must never run"), default));
        Assert.Equal(status, error.Status); Assert.True(f.LastLease!.Released);
    }

    [Theory]
    [InlineData("project")][InlineData("bucket")][InlineData("generation")]
    public async Task Contradictory_live_identity_is_rejected(string field)
    {
        var f = new ObjectAccessFixture(); f.Resource.Deployments.Single().RemoteMetageneration = "5";
        f.VerificationResult = new("succeeded", "verified", new(field == "project" ? "999" : "123456789",
            field == "bucket" ? "unrelated" : "blacksmith-object-fixture", field == "generation" ? "4" : "5"));
        Assert.Equal("resource_not_eligible", (await Assert.ThrowsAsync<ResourceConflictException>(() =>
            f.Access().ExecuteAsync(f.Resource.Id, (_, _) => Task.FromResult(false), default))).Code);
    }

    [Theory]
    [InlineData("admission")][InlineData("timeout")][InlineData("request")][InlineData("lost")][InlineData("exception")]
    public async Task Cancellation_failure_and_deadlines_release_the_boundary(string mode)
    {
        var f = new ObjectAccessFixture(); using var request = new CancellationTokenSource();
        if (mode == "admission") f.BeforeAcquire = ct => Task.Delay(Timeout.Infinite, ct);
        var task = f.Access(new(1, mode == "admission" ? TimeSpan.FromMilliseconds(100) : TimeSpan.FromSeconds(5),
            mode == "timeout" ? TimeSpan.FromMilliseconds(100) : TimeSpan.FromSeconds(5))).ExecuteAsync(f.Resource.Id,
            async (_, ct) => {
                if (mode == "request") request.Cancel();
                if (mode == "lost") f.LastLease!.LostSource.Cancel();
                if (mode == "exception") throw new InvalidOperationException("private-marker-secret");
                await Task.Delay(Timeout.Infinite, ct); return false;
            }, request.Token);
        if (mode == "request") await Assert.ThrowsAnyAsync<OperationCanceledException>(() => task);
        else
        {
            var error = await Assert.ThrowsAsync<ResourceConflictException>(() => task.WaitAsync(TimeSpan.FromSeconds(5)));
            Assert.DoesNotContain("private-marker-secret", error.ToString());
            Assert.Equal(mode switch { "admission" => "object_access_busy", "timeout" => "object_access_timeout",
                "lost" => "object_access_lost", _ => "provider_unavailable" }, error.Code);
        }
        if (mode != "admission") Assert.True(f.LastLease!.Released);
    }
}
