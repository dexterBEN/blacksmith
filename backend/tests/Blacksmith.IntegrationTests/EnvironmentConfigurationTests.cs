using Blacksmith.Application.Exceptions;
using CloudServices.Api;
using Microsoft.AspNetCore.Http;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.FileProviders;
using Microsoft.Extensions.Hosting;
using Xunit;

namespace Blacksmith.IntegrationTests;

public sealed class EnvironmentConfigurationTests
{
    private static ConfigurationManager Map(Dictionary<string, string?> values, params string[] args)
    {
        var configuration = new ConfigurationManager();
        configuration.AddInMemoryCollection(values);
        if (args.Length > 0) configuration.AddCommandLine(args); // CreateBuilder's default order.
        Program.MapBlacksmithEnvironment(configuration, args);
        return configuration;
    }

    [Fact]
    public void Canonical_names_override_lower_priority_sections_without_changing_their_contract()
    {
        var config = Map(new() {
            ["ConnectionStrings:BlacksmithDb"] = "lower-priority-fixture",
            ["BLACKSMITH_DB_CONNECTION_STRING"] = "Host=fixture.invalid;Password=\"synthetic;with \"\"quotes\"\"\"",
            ["BlacksmithDeployment:Enabled"] = "false",
            ["BLACKSMITH_DEPLOYMENT_ENABLED"] = "true"
        });
        Assert.Equal(config["BLACKSMITH_DB_CONNECTION_STRING"], config.GetConnectionString("BlacksmithDb"));
        Assert.True(config.GetValue<bool>("BlacksmithDeployment:Enabled"));
    }

    [Fact]
    public void Absent_canonical_values_preserve_existing_sections_and_disabled_default()
    {
        var config = Map(new() { ["ConnectionStrings:BlacksmithDb"] = "unchanged-fixture" });
        Assert.Equal("unchanged-fixture", config.GetConnectionString("BlacksmithDb"));
        Assert.False(config.GetValue<bool>("BlacksmithDeployment:Enabled"));
    }

    [Fact]
    public void Command_line_sections_remain_highest_priority()
    {
        var config = Map(new() {
            ["BLACKSMITH_DEPLOYMENT_ENABLED"] = "true",
            ["BLACKSMITH_DB_CONNECTION_STRING"] = "environment-fixture"
        }, "--BlacksmithDeployment:Enabled=false", "--ConnectionStrings:BlacksmithDb=command-line-fixture");
        Assert.False(config.GetValue<bool>("BlacksmithDeployment:Enabled"));
        Assert.Equal("command-line-fixture", config.GetConnectionString("BlacksmithDb"));
    }

    [Fact]
    public void Canonical_command_line_values_are_also_projected()
    {
        var config = Map(new() { ["BLACKSMITH_DEPLOYMENT_ENABLED"] = "false" },
            "--BLACKSMITH_DEPLOYMENT_ENABLED=true");
        Assert.True(config.GetValue<bool>("BlacksmithDeployment:Enabled"));
    }

    [Fact]
    public void Multiple_indexed_projects_replace_the_lower_priority_allowlist()
    {
        var config = Map(new() {
            ["BlacksmithDeployment:ApprovedProjects:0"] = "old-zero",
            ["BlacksmithDeployment:ApprovedProjects:1"] = "old-one",
            ["BLACKSMITH_DEPLOYMENT_APPROVED_PROJECTS_0"] = "first-project",
            ["BLACKSMITH_DEPLOYMENT_APPROVED_PROJECTS_2"] = "second-project"
        });
        Assert.Equal(new[] { "first-project", "second-project" },
            config.GetSection("BlacksmithDeployment:ApprovedProjects").Get<string[]>());
    }

    [Theory]
    [InlineData("-1")]
    [InlineData("01")]
    [InlineData("invalid")]
    [InlineData("2147483648")]
    public void Invalid_project_indices_fail_without_disclosing_values(string index)
    {
        var error = Assert.Throws<InvalidOperationException>(() => Map(new() {
            ["BLACKSMITH_DEPLOYMENT_APPROVED_PROJECTS_" + index] = "private-fixture-project"
        }));
        Assert.DoesNotContain("private-fixture-project", error.Message);
    }

    [Theory]
    [InlineData("Development", "true", true)]
    [InlineData("Development", "false", false)]
    [InlineData("Production", "true", false)]
    public void Mapped_configuration_preserves_enablement_environment_allowlist_and_consent(
        string environment, string enabled, bool permitted)
    {
        var config = Map(new() {
            ["BLACKSMITH_DEPLOYMENT_ENABLED"] = enabled,
            ["BLACKSMITH_DEPLOYMENT_APPROVED_PROJECTS_0"] = "first-project",
            ["BLACKSMITH_DEPLOYMENT_APPROVED_PROJECTS_1"] = "second-project"
        });
        var policy = new DeploymentPolicy(config, new HostEnvironment(environment));
        var request = new DefaultHttpContext().Request;
        if (!permitted)
        {
            Assert.Throws<ResourceConflictException>(() => policy.RequireLocalDeployment(request, true));
            Assert.Throws<ResourceConflictException>(() => policy.RequireApprovedProject("first-project"));
            return;
        }
        Assert.Throws<ResourceConflictException>(() => policy.RequireLocalDeployment(request, true));
        request.Headers["X-Blacksmith-Deploy-Consent"] = "true";
        policy.RequireLocalDeployment(request, true);
        policy.RequireApprovedProject("first-project");
        policy.RequireApprovedProject("second-project");
        Assert.Throws<ResourceConflictException>(() => policy.RequireApprovedProject("FIRST-PROJECT"));
        Assert.Throws<ResourceConflictException>(() => policy.RequireApprovedProject("other-project"));
    }

    private sealed class HostEnvironment(string environment) : IHostEnvironment
    {
        public string EnvironmentName { get; set; } = environment;
        public string ApplicationName { get; set; } = "ConfigurationFixture";
        public string ContentRootPath { get; set; } = "/unused";
        public IFileProvider ContentRootFileProvider { get; set; } = new NullFileProvider();
    }
}
