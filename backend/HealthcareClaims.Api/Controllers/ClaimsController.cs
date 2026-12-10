using HealthcareClaims.Api.Data;
using HealthcareClaims.Api.Models;
using HealthcareClaims.Api.Security;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace HealthcareClaims.Api.Controllers;

/// <summary>Claims: search, detail, create, status changes and payment posting.</summary>
[ApiController]
[Route("api/claims")]
[Authorize(Policy = Policies.CanRead)]
public sealed class ClaimsController(ClaimsRepository claims) : ControllerBase
{
    /// <summary>Searches claims with optional filters, server-side sorting and paging.</summary>
    [HttpGet]
    [ProducesResponseType<PagedResult<ClaimSummary>>(StatusCodes.Status200OK)]
    [ProducesResponseType<ValidationProblemDetails>(StatusCodes.Status400BadRequest)]
    public async Task<PagedResult<ClaimSummary>> Search([FromQuery] ClaimSearchQuery query, CancellationToken cancellationToken) =>
        await claims.SearchAsync(query, cancellationToken);

    /// <summary>Gets a claim with its lines, payments, adjustments and status history.</summary>
    [HttpGet("{claimId:int}")]
    [ProducesResponseType<ClaimDetail>(StatusCodes.Status200OK)]
    [ProducesResponseType<ProblemDetails>(StatusCodes.Status404NotFound)]
    public async Task<ActionResult<ClaimDetail>> GetById(int claimId, CancellationToken cancellationToken)
    {
        var claim = await claims.GetByIdAsync(claimId, cancellationToken);
        return claim is null ? NotFound() : claim;
    }

    /// <summary>Creates a claim with its service lines. Returns the new claim number.</summary>
    [HttpPost]
    [Authorize(Policy = Policies.CanWrite)]
    [ProducesResponseType<CreateClaimResult>(StatusCodes.Status201Created)]
    [ProducesResponseType<ValidationProblemDetails>(StatusCodes.Status400BadRequest)]
    public async Task<ActionResult<CreateClaimResult>> Create(CreateClaimRequest request, CancellationToken cancellationToken)
    {
        var created = await claims.CreateAsync(request, User.UserName(), cancellationToken);
        return CreatedAtAction(nameof(GetById), new { claimId = created.ClaimId }, created);
    }

    /// <summary>
    /// Changes a claim's status (for example Denied to Appealed). Send the RowVersion
    /// from when the claim was read: if someone changed it since, the answer is 409.
    /// </summary>
    [HttpPut("{claimId:int}/status")]
    [Authorize(Policy = Policies.CanWrite)]
    [ProducesResponseType<UpdateClaimStatusResult>(StatusCodes.Status200OK)]
    [ProducesResponseType<ValidationProblemDetails>(StatusCodes.Status400BadRequest)]
    [ProducesResponseType<ProblemDetails>(StatusCodes.Status404NotFound)]
    [ProducesResponseType<ProblemDetails>(StatusCodes.Status409Conflict)]
    public async Task<UpdateClaimStatusResult> UpdateStatus(int claimId, UpdateClaimStatusRequest request, CancellationToken cancellationToken) =>
        new(await claims.UpdateStatusAsync(claimId, request, User.UserName(), cancellationToken));

    /// <summary>
    /// Posts a payment, with an optional adjustment from the same remittance. The
    /// claim's balance and status are updated in the same transaction. A payment
    /// reference can be posted only once (409 on a repeat).
    /// </summary>
    [HttpPost("{claimId:int}/payments")]
    [Authorize(Policy = Policies.CanWrite)]
    [ProducesResponseType<PostPaymentResult>(StatusCodes.Status200OK)]
    [ProducesResponseType<ValidationProblemDetails>(StatusCodes.Status400BadRequest)]
    [ProducesResponseType<ProblemDetails>(StatusCodes.Status404NotFound)]
    [ProducesResponseType<ProblemDetails>(StatusCodes.Status409Conflict)]
    public async Task<PostPaymentResult> PostPayment(int claimId, PostPaymentRequest request, CancellationToken cancellationToken) =>
        await claims.PostPaymentAsync(claimId, request, User.UserName(), cancellationToken);

    /// <summary>Denied-claims work queue: highest balance first, then oldest denial.</summary>
    [HttpGet("denied")]
    [ProducesResponseType<PagedResult<DeniedClaim>>(StatusCodes.Status200OK)]
    public async Task<PagedResult<DeniedClaim>> GetDenied([FromQuery] DeniedClaimsQuery query, CancellationToken cancellationToken) =>
        await claims.GetDeniedAsync(query, cancellationToken);
}
