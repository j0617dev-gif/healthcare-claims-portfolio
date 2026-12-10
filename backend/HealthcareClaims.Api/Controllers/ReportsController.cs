using System.ComponentModel.DataAnnotations;
using HealthcareClaims.Api.Data;
using HealthcareClaims.Api.Models;
using HealthcareClaims.Api.Security;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace HealthcareClaims.Api.Controllers;

/// <summary>
/// Dashboard and revenue cycle reports. These call the same stored procedures as
/// the SSRS reports. Payer filters are repeated query parameters
/// (?payerIds=1&amp;payerIds=4); none means all payers.
/// </summary>
[ApiController]
[Route("api")]
[Authorize(Policy = Policies.CanRead)]
public sealed class ReportsController(ReportingRepository reporting) : ControllerBase
{
    /// <summary>Headline numbers and claim counts by status, as of a date (default today).</summary>
    [HttpGet("dashboard")]
    public async Task<DashboardSummary> GetDashboard([FromQuery] DateOnly? asOfDate, CancellationToken cancellationToken) =>
        await reporting.GetDashboardAsync(asOfDate, cancellationToken);

    /// <summary>Open balances in 0-30, 31-60, 61-90, 91-120 and over-120-day buckets.</summary>
    /// <param name="asOfDate">Balances are rebuilt as of this date (default today).</param>
    /// <param name="payerIds">Payers to include; none means all.</param>
    /// <param name="agingBasis">Submitted (default) or Service: the date the age is counted from.</param>
    /// <param name="detail">Payer (default) or Provider.</param>
    /// <param name="cancellationToken">Cancels the request.</param>
    [HttpGet("reports/aging")]
    [ProducesResponseType<IReadOnlyList<AgingRow>>(StatusCodes.Status200OK)]
    [ProducesResponseType<ProblemDetails>(StatusCodes.Status400BadRequest)]
    public async Task<IReadOnlyList<AgingRow>> GetAging(
        [FromQuery] DateOnly? asOfDate,
        [FromQuery] int[]? payerIds,
        [FromQuery, RegularExpression("^(Submitted|Service)$")] string agingBasis = "Submitted",
        [FromQuery, RegularExpression("^(Payer|Provider)$")] string detail = "Payer",
        CancellationToken cancellationToken = default) =>
        await reporting.GetAgingAsync(asOfDate, payerIds ?? [], agingBasis, detail, cancellationToken);

    /// <summary>Monthly charges, payments (with prior-month change, year to date and 3-month average), adjustments and net collection rate.</summary>
    [HttpGet("reports/revenue")]
    [ProducesResponseType<IReadOnlyList<RevenueMonth>>(StatusCodes.Status200OK)]
    [ProducesResponseType<ProblemDetails>(StatusCodes.Status400BadRequest)]
    public async Task<IReadOnlyList<RevenueMonth>> GetRevenue(
        [FromQuery, Required] DateOnly fromMonth,
        [FromQuery, Required] DateOnly toMonth,
        [FromQuery] int[]? payerIds,
        CancellationToken cancellationToken) =>
        await reporting.GetRevenueByMonthAsync(fromMonth, toMonth, payerIds ?? [], cancellationToken);

    /// <summary>Monthly revenue split by payer, with each payer's share and rank in the month.</summary>
    [HttpGet("reports/revenue/by-payer")]
    [ProducesResponseType<IReadOnlyList<RevenueByPayer>>(StatusCodes.Status200OK)]
    [ProducesResponseType<ProblemDetails>(StatusCodes.Status400BadRequest)]
    public async Task<IReadOnlyList<RevenueByPayer>> GetRevenueByPayer(
        [FromQuery, Required] DateOnly fromMonth,
        [FromQuery, Required] DateOnly toMonth,
        [FromQuery] int[]? payerIds,
        CancellationToken cancellationToken) =>
        await reporting.GetRevenueByPayerAsync(fromMonth, toMonth, payerIds ?? [], cancellationToken);

    /// <summary>
    /// Denial rate, appeal overturn rate and denial recovery rate by payer, for
    /// claims submitted in the date range.
    /// </summary>
    [HttpGet("reports/denials")]
    [ProducesResponseType<IReadOnlyList<DenialsByPayer>>(StatusCodes.Status200OK)]
    [ProducesResponseType<ProblemDetails>(StatusCodes.Status400BadRequest)]
    public async Task<IReadOnlyList<DenialsByPayer>> GetDenials(
        [FromQuery, Required] DateOnly fromDate,
        [FromQuery, Required] DateOnly toDate,
        [FromQuery] int[]? payerIds,
        CancellationToken cancellationToken) =>
        await reporting.GetDenialsByPayerAsync(fromDate, toDate, payerIds ?? [], cancellationToken);

    /// <summary>Denials by payer and reason code, with each reason's share of the payer's denials.</summary>
    [HttpGet("reports/denials/by-reason")]
    [ProducesResponseType<IReadOnlyList<DenialsByReason>>(StatusCodes.Status200OK)]
    [ProducesResponseType<ProblemDetails>(StatusCodes.Status400BadRequest)]
    public async Task<IReadOnlyList<DenialsByReason>> GetDenialsByReason(
        [FromQuery, Required] DateOnly fromDate,
        [FromQuery, Required] DateOnly toDate,
        [FromQuery] int[]? payerIds,
        CancellationToken cancellationToken) =>
        await reporting.GetDenialsByReasonAsync(fromDate, toDate, payerIds ?? [], cancellationToken);
}
