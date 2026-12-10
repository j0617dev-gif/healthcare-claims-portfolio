using System.Security.Cryptography;
using HealthcareClaims.Api.Security;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.IdentityModel.JsonWebTokens;
using Microsoft.IdentityModel.Tokens;

namespace HealthcareClaims.Api.Tests.Unit;

public sealed class TokenIssuerTests
{
    private static readonly SymmetricSecurityKey Key = new(RandomNumberGenerator.GetBytes(32));
    private static readonly JwtSettings Settings = new() { TokenLifetimeMinutes = 30 };

    private static TokenValidationParameters Validation(SecurityKey key) => new()
    {
        ValidIssuer = Settings.Issuer,
        ValidAudience = Settings.Audience,
        IssuerSigningKey = key,
        ValidAlgorithms = [SecurityAlgorithms.HmacSha256],
    };

    [Fact]
    public async Task Token_carries_the_name_and_role_and_expires_after_the_configured_lifetime()
    {
        var (token, expires) = new TokenIssuer(Settings, Key).Issue("demo:pat", Roles.Biller);

        var result = await new JsonWebTokenHandler().ValidateTokenAsync(token, Validation(Key));

        Assert.True(result.IsValid, result.Exception?.Message);
        Assert.Equal("demo:pat", result.Claims["name"]);
        Assert.Equal(Roles.Biller, result.Claims["role"]);
        Assert.InRange(expires - DateTime.UtcNow, TimeSpan.FromMinutes(29), TimeSpan.FromMinutes(30));
    }

    [Fact]
    public async Task Token_signed_with_another_key_is_rejected()
    {
        var (token, _) = new TokenIssuer(Settings, Key).Issue("demo:pat", Roles.Viewer);
        var otherKey = new SymmetricSecurityKey(RandomNumberGenerator.GetBytes(32));

        var result = await new JsonWebTokenHandler().ValidateTokenAsync(token, Validation(otherKey));

        Assert.False(result.IsValid);
    }
}

/// <summary>
/// The API refuses to start with unsafe settings. These build the host and expect
/// the startup exception, so nothing is listening and no database is touched.
/// </summary>
public sealed class StartupGuardTests
{
    private sealed class Factory(string environment, Dictionary<string, string?> settings) : WebApplicationFactory<Program>
    {
        protected override void ConfigureWebHost(IWebHostBuilder builder)
        {
            builder.UseEnvironment(environment);
            foreach (var (key, value) in settings)
                builder.UseSetting(key, value);
        }
    }

    private static string StartupError(string environment, Dictionary<string, string?> settings)
    {
        using var factory = new Factory(environment, settings);
        var exception = Record.Exception(() => factory.CreateClient());
        Assert.NotNull(exception);
        // The host may wrap the exception; the message we want is somewhere in the chain.
        var messages = new List<string>();
        for (var e = exception; e is not null; e = e.InnerException)
            messages.Add(e.Message);
        return string.Join(" | ", messages);
    }

    private static readonly string ValidKey = Convert.ToBase64String(RandomNumberGenerator.GetBytes(32));

    [Fact]
    public void Demo_sign_in_cannot_be_enabled_outside_Development()
    {
        var error = StartupError("Production", new()
        {
            ["DemoAuth:Enabled"] = "true",
            ["Jwt:SigningKey"] = ValidKey,
        });
        Assert.Contains("DemoAuth can only be enabled in the Development environment.", error);
    }

    [Fact]
    public void Production_requires_a_signing_key()
    {
        var error = StartupError("Production", new() { ["Jwt:SigningKey"] = "" });
        Assert.Contains("Jwt:SigningKey is not configured.", error);
    }

    [Fact]
    public void Signing_key_must_be_at_least_32_bytes()
    {
        var error = StartupError("Production", new()
        {
            ["Jwt:SigningKey"] = Convert.ToBase64String(RandomNumberGenerator.GetBytes(16)),
        });
        Assert.Contains("at least 32 bytes", error);
    }
}
