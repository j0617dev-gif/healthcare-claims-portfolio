using System.Net;
using HealthcareClaims.Api.Models;
using HealthcareClaims.Api.Security;
using HealthcareClaims.Api.Tests.Infrastructure;

namespace HealthcareClaims.Api.Tests.Database;

/// <summary>
/// Report, lookup, import and health endpoints. The synthetic data is random, so
/// these check shape and internal consistency (totals add up, rates stay in range,
/// filters filter), not exact figures.
/// </summary>
[Collection(DatabaseCollection.Name)]
[Trait("Category", "Database")]
public sealed class ReportAndReferenceEndpointTests(DatabaseApiFactory factory)
{
    private readonly HttpClient _viewer = factory.CreateClientFor(Roles.Viewer, "test:viewer");

    private async Task<T> Get<T>(string url) => await HttpAssert.OkJson<T>(await _viewer.GetAsync(url));

    [Fact]
    public async Task Health_check_reaches_the_database()
    {
        var response = await factory.CreateClient().GetAsync("/health");   // anonymous
        await HttpAssert.Status(HttpStatusCode.OK, response);
        Assert.Equal("Healthy", await response.Content.ReadAsStringAsync());
    }

    [Fact]
    public async Task Lookups_return_the_reference_data()
    {
        var lookups = await Get<Lookups>("/api/lookups");

        Assert.Equal(12, lookups.Payers.Count);
        Assert.NotEmpty(lookups.Providers);
        Assert.Equal(
            ["Appealed", "Denied", "InReview", "Paid", "PartiallyPaid", "Submitted", "Voided"],
            lookups.Statuses.Select(s => s.StatusCode).Order(StringComparer.Ordinal));
        Assert.Contains(lookups.AdjustmentReasons, r => r is { ReasonCode: "CO-45", IsDenial: false });
        Assert.Contains(lookups.AdjustmentReasons, r => r is { ReasonCode: "CO-50", IsDenial: true });

        // Only the changes a user may make by hand; Paid and PartiallyPaid come from payments.
        Assert.Contains(lookups.StatusTransitions, t => t is { FromStatusCode: "Denied", ToStatusCode: "Appealed" });
        Assert.DoesNotContain(lookups.StatusTransitions, t => t.ToStatusCode is "Paid" or "PartiallyPaid");
    }

    [Fact]
    public async Task Patient_search_finds_by_last_name_prefix()
    {
        var claim = (await Get<PagedResult<ClaimSummary>>("/api/claims?pageSize=1")).Items[0];
        var detail = await Get<ClaimDetail>($"/api/claims/{claim.ClaimId}");
        var prefix = detail.Claim.PatientLastName[..3];

        var matches = await Get<List<PatientMatch>>($"/api/patients?search={Uri.EscapeDataString(prefix)}&maxRows=50");

        Assert.NotEmpty(matches);
        Assert.True(matches.Count <= 50);
        Assert.All(matches, p => Assert.StartsWith(prefix, p.LastName, StringComparison.OrdinalIgnoreCase));
    }

    [Fact]
    public async Task Dashboard_counts_add_up()
    {
        var dashboard = await Get<DashboardSummary>("/api/dashboard");

        Assert.True(dashboard.Totals.OpenClaims > 0);
        Assert.True(dashboard.Totals.BalanceOver90Days <= dashboard.Totals.OpenBalance);
        Assert.Equal(dashboard.Totals.OpenClaims, dashboard.ByStatus.Where(s => s.IsOpen).Sum(s => s.ClaimCount));
    }

    [Fact]
    public async Task Aging_buckets_add_up_to_the_total_and_payer_filter_applies()
    {
        var all = await Get<List<AgingRow>>("/api/reports/aging?asOfDate=2026-11-30");
        Assert.NotEmpty(all);
        Assert.All(all, r => Assert.Equal(r.TotalBalance, r.Days0To30 + r.Days31To60 + r.Days61To90 + r.Days91To120 + r.Over120));

        var payerId = all[0].PayerId;
        var filtered = await Get<List<AgingRow>>($"/api/reports/aging?asOfDate=2026-11-30&payerIds={payerId}&detail=Provider");
        Assert.NotEmpty(filtered);
        Assert.All(filtered, r =>
        {
            Assert.Equal(payerId, r.PayerId);
            Assert.NotNull(r.ProviderId);
        });
        Assert.Equal(all.Where(r => r.PayerId == payerId).Sum(r => r.TotalBalance), filtered.Sum(r => r.TotalBalance));
    }

    [Fact]
    public async Task Revenue_has_one_row_per_month_and_by_payer_matches_it()
    {
        var months = await Get<List<RevenueMonth>>("/api/reports/revenue?fromMonth=2025-01-01&toMonth=2025-12-01");
        Assert.Equal(12, months.Count);
        Assert.Equal(new DateOnly(2025, 1, 1), months[0].MonthStart);

        var byPayer = await Get<List<RevenueByPayer>>("/api/reports/revenue/by-payer?fromMonth=2025-01-01&toMonth=2025-12-01");
        Assert.Equal(months.Sum(m => m.Payments), byPayer.Sum(p => p.Payments));
    }

    [Fact]
    public async Task Revenue_range_errors_come_from_the_procedure()
    {
        var response = await _viewer.GetAsync("/api/reports/revenue?fromMonth=2026-01-01&toMonth=2025-01-01");
        var problem = await HttpAssert.Problem(HttpStatusCode.BadRequest, response);
        Assert.Equal("FromMonth must be on or before ToMonth.", problem.Detail);
    }

    [Fact]
    public async Task Denial_report_rates_are_consistent()
    {
        var rows = await Get<List<DenialsByPayer>>("/api/reports/denials?fromDate=2025-01-01&toDate=2026-11-30");

        Assert.NotEmpty(rows);
        Assert.All(rows, r =>
        {
            Assert.InRange(r.ClaimsDenied, 0, r.ClaimsSubmitted);
            Assert.InRange(r.AppealsOverturned, 0, r.ClaimsAppealed);
            Assert.InRange(r.ClaimsRecovered, 0, r.ClaimsDenied);
            Assert.InRange(r.StillDenied, 0, r.ClaimsDenied);
            if (r.DenialRatePct is { } rate)
                Assert.Equal(Math.Round(100m * r.ClaimsDenied / r.ClaimsSubmitted, 1), rate);
            Assert.Equal(r.ClaimsAppealed == 0, r.AppealOverturnRatePct is null);
        });
        Assert.Equal(rows.Select(r => r.DenialRateRank).Order(), rows.OrderByDescending(r => r.DenialRatePct).Select(r => r.DenialRateRank));
    }

    [Fact]
    public async Task Denials_by_reason_shares_add_up_per_payer()
    {
        var rows = await Get<List<DenialsByReason>>("/api/reports/denials/by-reason?fromDate=2025-01-01&toDate=2026-11-30");

        Assert.NotEmpty(rows);
        foreach (var payer in rows.GroupBy(r => r.PayerId))
            Assert.InRange(payer.Sum(r => r.ShareOfPayerDenialsPct ?? 0), 99.5m, 100.5m);   // shares are rounded to 0.1
    }

    [Fact]
    public async Task Import_history_pages_and_unknown_run_is_a_404()
    {
        var runs = await Get<PagedResult<ImportRun>>("/api/imports?pageSize=10");
        Assert.True(runs.Items.Count <= 10);

        var response = await _viewer.GetAsync("/api/imports/2147483647");
        await HttpAssert.Problem(HttpStatusCode.NotFound, response);
    }
}
