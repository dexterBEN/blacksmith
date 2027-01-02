using System.Text.Json;
using Blacksmith.Application.Exceptions;
using Blacksmith.Application.Interfaces;
using CloudServices.Api;
using Microsoft.AspNetCore.DataProtection;
using Xunit;

namespace Blacksmith.IntegrationTests;

public sealed class StorageObjectCursorTests
{
    private readonly EphemeralDataProtectionProvider _keys = new();
    private readonly Clock _clock = new();
    internal static StorageObjectListingContext Context() => new(new(Guid.NewGuid(), Guid.NewGuid(), 1,
        new(Guid.NewGuid(), "example-project-123", "blacksmith-object-fixture", "europe-west9"),
        new("123456789", "blacksmith-object-fixture", "3")), "文档/ +%#? /", 50);

    [Fact]
    public void Tokens_are_opaque_bounded_and_work_across_instances_with_the_same_keys()
    {
        var context = Context(); var raw = "raw-provider-token-秘密";
        var token = new StorageObjectCursor(_keys, _clock).Protect(context, raw);
        Assert.DoesNotContain(raw, token); Assert.DoesNotContain(context.Prefix, token);
        Assert.InRange(token.Length, 1, 8192);
        Assert.Equal(raw, new StorageObjectCursor(_keys, _clock).Unprotect(context, token));
        // Maximum normal provider cursor + maximum exact prefix remains within the supported URL budget.
        context = context with { Prefix = new string('文', 341) };
        var large = new string('x', 4096);
        Assert.Equal(large, new StorageObjectCursor(_keys, _clock).Unprotect(context,
            new StorageObjectCursor(_keys, _clock).Protect(context, large)));
    }

    [Theory]
    [InlineData("resource")][InlineData("design")][InlineData("deployment")][InlineData("revision")]
    [InlineData("project")][InlineData("bucket")][InlineData("location")][InlineData("project-number")]
    [InlineData("bucket-id")][InlineData("metageneration")][InlineData("prefix")][InlineData("page-size")]
    public void All_admitted_identity_and_effective_option_changes_invalidate_cursor(string change)
    {
        var context = Context(); var target = context.Target;
        var cursor = new StorageObjectCursor(_keys, _clock); var token = cursor.Protect(context, "raw");
        var other = change switch {
            "resource" => context with { Target = target with { Bucket = target.Bucket with { ResourceId = Guid.NewGuid() } } },
            "design" => context with { Target = target with { DesignId = Guid.NewGuid() } },
            "deployment" => context with { Target = target with { DeploymentId = Guid.NewGuid() } },
            "revision" => context with { Target = target with { ResourceRevision = 2 } },
            "project" => context with { Target = target with { Bucket = target.Bucket with { ProjectId = "other-project" } } },
            "bucket" => context with { Target = target with { Bucket = target.Bucket with { BucketName = "other-bucket" } } },
            "location" => context with { Target = target with { Bucket = target.Bucket with { Location = "us-central1" } } },
            "project-number" => context with { Target = target with { Identity = target.Identity with { ProjectNumber = "42" } } },
            "bucket-id" => context with { Target = target with { Identity = target.Identity with { BucketId = "other-bucket" } } },
            "metageneration" => context with { Target = target with { Identity = target.Identity with { Metageneration = "4" } } },
            "prefix" => context with { Prefix = context.Prefix + " " }, _ => context with { PageSize = 51 }
        };
        AssertInvalid(() => cursor.Unprotect(other, token));
    }

    [Theory]
    [InlineData("malformed")][InlineData("oversized")][InlineData("tampered")][InlineData("expired")]
    [InlineData("keys")][InlineData("version")][InlineData("options")][InlineData("invalid-json")]
    public void Invalid_expired_incompatible_and_unshared_key_tokens_fail_with_one_safe_error(string scenario)
    {
        var context = Context(); var cursor = new StorageObjectCursor(_keys, _clock);
        var token = cursor.Protect(context, "private-cursor");
        switch (scenario)
        {
            case "malformed": token = "not-a-cursor"; break;
            case "oversized": token = new string('x', 8193); break;
            case "tampered": token = (token[0] == 'A' ? "B" : "A") + token[1..]; break;
            case "expired": _clock.Now += TimeSpan.FromMinutes(15); break;
            case "keys": cursor = new(new EphemeralDataProtectionProvider(), _clock); break;
            case "version":
                var protector = _keys.CreateProtector("Blacksmith.StorageObjectListing", "v1.live");
                var json = JsonSerializer.Deserialize<Dictionary<string, JsonElement>>(protector.Unprotect(token))!;
                json["Version"] = JsonSerializer.SerializeToElement(2);
                token = protector.Protect(JsonSerializer.Serialize(json)); break;
            case "options": token = _keys.CreateProtector("Blacksmith.StorageObjectListing", "v2.historical").Protect("private-cursor"); break;
            case "invalid-json": token = _keys.CreateProtector("Blacksmith.StorageObjectListing", "v1.live").Protect("not json"); break;
        }
        AssertInvalid(() => cursor.Unprotect(context, token));
    }

    [Fact]
    public void Unsupported_provider_cursors_fail_closed_instead_of_truncating()
    {
        var cursor = new StorageObjectCursor(_keys, _clock);
        foreach (var raw in new[] { "", new string('a', 4097), new string('\0', 4096) })
            Assert.Equal("provider_unavailable", Assert.Throws<ResourceConflictException>(() => cursor.Protect(Context(), raw)).Code);
    }

    private static void AssertInvalid(Action action)
    {
        var error = Assert.Throws<ResourceConflictException>(action);
        Assert.Equal(400, error.Status); Assert.Equal("invalid_page_token", error.Code);
        Assert.DoesNotContain("private-cursor", error.Message);
    }
    private sealed class Clock : TimeProvider
    {
        public DateTimeOffset Now { get; set; } = new(2027, 1, 2, 12, 0, 0, TimeSpan.Zero);
        public override DateTimeOffset GetUtcNow() => Now;
    }
}
