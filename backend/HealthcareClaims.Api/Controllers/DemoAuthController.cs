using System.ComponentModel.DataAnnotations;
using HealthcareClaims.Api.Security;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace HealthcareClaims.Api.Controllers;

/// <summary>
/// DEMO ONLY. Issues an access token for a chosen role without a password, so the
/// API and the web app can be tried locally. It answers 404 unless DemoAuth:Enabled
/// is true, and the API refuses to start with it enabled outside Development.
/// A real deployment would get tokens from an identity provider (for example
/// Microsoft Entra ID) and remove this controller.
/// </summary>
[ApiController]
[Route("api/demo-auth")]
[AllowAnonymous]
public sealed class DemoAuthController(DemoAuthSettings settings, TokenIssuer tokens) : ControllerBase
{
    public sealed class DemoTokenRequest
    {
        /// <summary>A display name for the demo user, recorded as CreatedBy on changes.</summary>
        [Required, StringLength(50, MinimumLength = 2), RegularExpression(@"^[A-Za-z0-9._ -]+$")]
        public string UserName { get; init; } = "";

        /// <summary>ClaimsViewer or ClaimsBiller.</summary>
        [Required]
        public string Role { get; init; } = "";
    }

    public sealed record DemoTokenResponse(string AccessToken, DateTime ExpiresAtUtc, string UserName, string Role);

    /// <summary>Issues a demo access token (Development only).</summary>
    [HttpPost("token")]
    [ProducesResponseType<DemoTokenResponse>(StatusCodes.Status200OK)]
    [ProducesResponseType<ValidationProblemDetails>(StatusCodes.Status400BadRequest)]
    [ProducesResponseType(StatusCodes.Status404NotFound)]
    public ActionResult<DemoTokenResponse> IssueToken(DemoTokenRequest request)
    {
        if (!settings.Enabled)
            return NotFound();
        if (!Roles.All.Contains(request.Role))
        {
            ModelState.AddModelError(nameof(request.Role), $"Role must be one of: {string.Join(", ", Roles.All)}.");
            return ValidationProblem(ModelState);
        }

        var (token, expires) = tokens.Issue("demo:" + request.UserName.Trim(), request.Role);
        return new DemoTokenResponse(token, expires, "demo:" + request.UserName.Trim(), request.Role);
    }
}
