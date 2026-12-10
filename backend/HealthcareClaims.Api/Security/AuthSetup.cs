using System.Security.Claims;
using System.Security.Cryptography;
using System.Text;
using Microsoft.AspNetCore.Authentication.JwtBearer;
using Microsoft.AspNetCore.Authorization;
using Microsoft.IdentityModel.JsonWebTokens;
using Microsoft.IdentityModel.Tokens;

namespace HealthcareClaims.Api.Security;

/// <summary>Application roles carried in the access token's role claims.</summary>
public static class Roles
{
    /// <summary>Read claims, reports, lookups and import history.</summary>
    public const string Viewer = "ClaimsViewer";

    /// <summary>Everything a viewer can do, plus create claims, change status and post payments.</summary>
    public const string Biller = "ClaimsBiller";

    public static readonly string[] All = [Viewer, Biller];
}

public static class Policies
{
    public const string CanRead = nameof(CanRead);
    public const string CanWrite = nameof(CanWrite);
}

/// <summary>Settings from the "Jwt" configuration section.</summary>
public sealed class JwtSettings
{
    public string Issuer { get; set; } = "HealthcareClaims.Api";
    public string Audience { get; set; } = "HealthcareClaims.Client";

    /// <summary>
    /// HMAC key, at least 32 bytes, Base64-encoded. Supplied by user secrets or the
    /// Jwt__SigningKey environment variable; never committed.
    /// </summary>
    public string? SigningKey { get; set; }

    public int TokenLifetimeMinutes { get; set; } = 60;
}

/// <summary>Settings from the "DemoAuth" section: the demo sign-in endpoint for local use.</summary>
public sealed class DemoAuthSettings
{
    public bool Enabled { get; set; }
}

public static class AuthSetup
{
    /// <summary>
    /// JWT bearer authentication plus role-based policies. Every endpoint requires
    /// an authenticated user unless it is marked [AllowAnonymous] (fallback policy),
    /// so a new endpoint cannot be left open by mistake.
    /// </summary>
    public static void AddClaimsAuthentication(this WebApplicationBuilder builder)
    {
        var jwt = builder.Configuration.GetSection("Jwt").Get<JwtSettings>() ?? new JwtSettings();
        var demo = builder.Configuration.GetSection("DemoAuth").Get<DemoAuthSettings>() ?? new DemoAuthSettings();

        if (demo.Enabled && !builder.Environment.IsDevelopment())
            throw new InvalidOperationException("DemoAuth can only be enabled in the Development environment.");

        byte[] key;
        if (!string.IsNullOrWhiteSpace(jwt.SigningKey))
        {
            key = Convert.FromBase64String(jwt.SigningKey);
            if (key.Length < 32)
                throw new InvalidOperationException("Jwt:SigningKey must be at least 32 bytes (Base64-encoded).");
        }
        else if (builder.Environment.IsDevelopment())
        {
            // No key configured on a developer machine: use a random one for this
            // process. Tokens stop working when the API restarts; sign in again.
            key = RandomNumberGenerator.GetBytes(32);
        }
        else
        {
            throw new InvalidOperationException("Jwt:SigningKey is not configured.");
        }

        var signingKey = new SymmetricSecurityKey(key);
        builder.Services.AddSingleton(new TokenIssuer(jwt, signingKey));
        builder.Services.AddSingleton(demo);

        builder.Services
            .AddAuthentication(JwtBearerDefaults.AuthenticationScheme)
            .AddJwtBearer(options =>
            {
                options.MapInboundClaims = false;   // keep "sub", "name" and "role" as issued
                options.TokenValidationParameters = new TokenValidationParameters
                {
                    ValidIssuer = jwt.Issuer,
                    ValidAudience = jwt.Audience,
                    IssuerSigningKey = signingKey,
                    ValidAlgorithms = [SecurityAlgorithms.HmacSha256],
                    NameClaimType = JwtRegisteredClaimNames.Name,
                    RoleClaimType = "role",
                    ClockSkew = TimeSpan.FromMinutes(1),
                };
            });

        builder.Services.AddAuthorizationBuilder()
            .SetFallbackPolicy(new AuthorizationPolicyBuilder().RequireAuthenticatedUser().Build())
            .AddPolicy(Policies.CanRead, policy => policy.RequireRole(Roles.Viewer, Roles.Biller))
            .AddPolicy(Policies.CanWrite, policy => policy.RequireRole(Roles.Biller));
    }

    /// <summary>The signed-in user's name, recorded in CreatedBy / ChangedBy columns.</summary>
    public static string UserName(this ClaimsPrincipal user) =>
        user.Identity?.Name is { Length: > 0 } name ? name[..Math.Min(name.Length, 100)] : "unknown";
}

/// <summary>Creates signed access tokens. Used only by the demo sign-in endpoint.</summary>
public sealed class TokenIssuer(JwtSettings settings, SymmetricSecurityKey signingKey)
{
    public (string Token, DateTime ExpiresAtUtc) Issue(string userName, string role)
    {
        var now = DateTime.UtcNow;
        var expires = now.AddMinutes(settings.TokenLifetimeMinutes);
        var token = new JsonWebTokenHandler().CreateToken(new SecurityTokenDescriptor
        {
            Issuer = settings.Issuer,
            Audience = settings.Audience,
            Subject = new ClaimsIdentity(
            [
                new Claim(JwtRegisteredClaimNames.Sub, userName),
                new Claim(JwtRegisteredClaimNames.Name, userName),
                new Claim("role", role),
                new Claim(JwtRegisteredClaimNames.Jti, Guid.NewGuid().ToString("N")),
            ]),
            NotBefore = now,
            Expires = expires,
            SigningCredentials = new SigningCredentials(signingKey, SecurityAlgorithms.HmacSha256),
        });
        return (token, expires);
    }
}
