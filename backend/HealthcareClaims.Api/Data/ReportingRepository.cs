using System.Data;
using Dapper;
using HealthcareClaims.Api.Models;
using static HealthcareClaims.Api.Data.ClaimsRepository;

namespace HealthcareClaims.Api.Data;

/// <summary>
/// Read-only data for the dashboard, reports, lookups and import history.
/// The SSRS reports call the same report procedures, so both show the same numbers.
/// </summary>
public sealed class ReportingRepository(SqlConnectionFactory connections)
{
    public async Task<Lookups> GetLookupsAsync(CancellationToken cancellationToken)
    {
        await using var connection = connections.Create();
        List<Payer> payers;
        List<Provider> providers;
        List<ClaimStatus> statuses;
        List<AdjustmentReason> reasons;
        using (var results = await connection.QueryMultipleAsync(
                   Command("dbo.usp_Lookups_GetAll", new { }, cancellationToken)))
        {
            payers = (await results.ReadAsync<Payer>()).AsList();
            providers = (await results.ReadAsync<Provider>()).AsList();
            statuses = (await results.ReadAsync<ClaimStatus>()).AsList();
            reasons = (await results.ReadAsync<AdjustmentReason>()).AsList();
        }

        // Second call on the same connection, after the first reader is closed.
        var transitions = await connection.QueryAsync<StatusTransition>(
            Command("dbo.usp_Lookups_GetStatusTransitions", new { }, cancellationToken));

        return new Lookups(payers, providers, statuses, reasons, transitions.AsList());
    }

    public async Task<IReadOnlyList<PatientMatch>> SearchPatientsAsync(string searchText, int maxRows, CancellationToken cancellationToken)
    {
        await using var connection = connections.Create();
        var rows = await connection.QueryAsync<PatientMatch>(
            Command("dbo.usp_Patients_Search", new { SearchText = searchText, MaxRows = maxRows }, cancellationToken));
        return rows.AsList();
    }

    public async Task<DashboardSummary> GetDashboardAsync(DateOnly? asOfDate, CancellationToken cancellationToken)
    {
        await using var connection = connections.Create();
        using var results = await connection.QueryMultipleAsync(
            Command("dbo.usp_Dashboard_GetSummary", new { AsOfDate = asOfDate }, cancellationToken));
        return new DashboardSummary(
            await results.ReadSingleAsync<DashboardTotals>(),
            (await results.ReadAsync<StatusCount>()).AsList());
    }

    public async Task<IReadOnlyList<AgingRow>> GetAgingAsync(
        DateOnly? asOfDate, IReadOnlyCollection<int> payerIds, string agingBasis, string detail, CancellationToken cancellationToken)
    {
        await using var connection = connections.Create();
        var rows = await connection.QueryAsync<AgingRow>(Command("dbo.usp_Report_ClaimAging", new
        {
            AsOfDate = asOfDate,
            PayerIds = ToIdList(payerIds),
            AgingBasis = agingBasis,
            Detail = detail,
        }, cancellationToken));
        return rows.AsList();
    }

    public async Task<IReadOnlyList<RevenueMonth>> GetRevenueByMonthAsync(
        DateOnly fromMonth, DateOnly toMonth, IReadOnlyCollection<int> payerIds, CancellationToken cancellationToken)
    {
        await using var connection = connections.Create();
        var rows = await connection.QueryAsync<RevenueMonth>(Command("dbo.usp_Report_MonthlyRevenue", new
        {
            FromMonth = fromMonth,
            ToMonth = toMonth,
            PayerIds = ToIdList(payerIds),
            Detail = "Month",
        }, cancellationToken));
        return rows.AsList();
    }

    public async Task<IReadOnlyList<RevenueByPayer>> GetRevenueByPayerAsync(
        DateOnly fromMonth, DateOnly toMonth, IReadOnlyCollection<int> payerIds, CancellationToken cancellationToken)
    {
        await using var connection = connections.Create();
        var rows = await connection.QueryAsync<RevenueByPayer>(Command("dbo.usp_Report_MonthlyRevenue", new
        {
            FromMonth = fromMonth,
            ToMonth = toMonth,
            PayerIds = ToIdList(payerIds),
            Detail = "Payer",
        }, cancellationToken));
        return rows.AsList();
    }

    public async Task<IReadOnlyList<DenialsByPayer>> GetDenialsByPayerAsync(
        DateOnly fromDate, DateOnly toDate, IReadOnlyCollection<int> payerIds, CancellationToken cancellationToken)
    {
        await using var connection = connections.Create();
        var rows = await connection.QueryAsync<DenialsByPayer>(Command("dbo.usp_Report_DenialAnalysis", new
        {
            FromDate = fromDate,
            ToDate = toDate,
            PayerIds = ToIdList(payerIds),
            Detail = "Payer",
        }, cancellationToken));
        return rows.AsList();
    }

    public async Task<IReadOnlyList<DenialsByReason>> GetDenialsByReasonAsync(
        DateOnly fromDate, DateOnly toDate, IReadOnlyCollection<int> payerIds, CancellationToken cancellationToken)
    {
        await using var connection = connections.Create();
        var rows = await connection.QueryAsync<DenialsByReason>(Command("dbo.usp_Report_DenialAnalysis", new
        {
            FromDate = fromDate,
            ToDate = toDate,
            PayerIds = ToIdList(payerIds),
            Detail = "Reason",
        }, cancellationToken));
        return rows.AsList();
    }

    public async Task<PagedResult<ImportRun>> SearchImportsAsync(
        string? packageName, string? status, int page, int pageSize, CancellationToken cancellationToken)
    {
        var parameters = new DynamicParameters(new { PackageName = packageName, Status = status, PageNumber = page, PageSize = pageSize });
        parameters.Add("TotalCount", dbType: DbType.Int32, direction: ParameterDirection.Output);

        await using var connection = connections.Create();
        var rows = await connection.QueryAsync<ImportRun>(Command("dbo.usp_ImportLogs_Search", parameters, cancellationToken));
        return new PagedResult<ImportRun>(rows.AsList(), parameters.Get<int>("TotalCount"), page, pageSize);
    }

    /// <summary>Returns null when the import run does not exist.</summary>
    public async Task<ImportRunDetail?> GetImportAsync(int importLogId, int page, int pageSize, CancellationToken cancellationToken)
    {
        var parameters = new DynamicParameters(new { ImportLogId = importLogId, PageNumber = page, PageSize = pageSize });
        parameters.Add("TotalErrors", dbType: DbType.Int32, direction: ParameterDirection.Output);

        await using var connection = connections.Create();
        ImportRun? run;
        List<ImportErrorSummary> summary;
        List<ImportError> errors;
        using (var results = await connection.QueryMultipleAsync(Command("dbo.usp_ImportLog_GetDetails", parameters, cancellationToken)))
        {
            run = await results.ReadSingleOrDefaultAsync<ImportRun>();
            if (run is null)
                return null;
            summary = (await results.ReadAsync<ImportErrorSummary>()).AsList();
            errors = (await results.ReadAsync<ImportError>()).AsList();
        }

        // Output parameters are available only after every result set has been read.
        return new ImportRunDetail(run, summary,
            new PagedResult<ImportError>(errors, parameters.Get<int>("TotalErrors"), page, pageSize));
    }

    /// <summary>The report procedures take payer ids as a comma-separated list; empty means all payers.</summary>
    internal static string? ToIdList(IReadOnlyCollection<int> payerIds) =>
        payerIds.Count == 0 ? null : string.Join(',', payerIds.Distinct());
}
