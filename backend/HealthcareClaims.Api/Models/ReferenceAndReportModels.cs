namespace HealthcareClaims.Api.Models;

/// <summary>One page of results plus the total number of matching rows.</summary>
public sealed record PagedResult<T>(IReadOnlyList<T> Items, int TotalCount, int Page, int PageSize);

// ---- Reference data --------------------------------------------------------

public sealed record Payer
{
    public int PayerId { get; init; }
    public string PayerCode { get; init; } = "";
    public string PayerName { get; init; } = "";
    public string PayerType { get; init; } = "";
    public bool IsActive { get; init; }
}

public sealed record Provider
{
    public int ProviderId { get; init; }
    public string Npi { get; init; } = "";
    public string ProviderName { get; init; } = "";
    public string? Specialty { get; init; }
    public bool IsActive { get; init; }
}

public sealed record ClaimStatus
{
    public string StatusCode { get; init; } = "";
    public string DisplayName { get; init; } = "";
    public string? Description { get; init; }
    public bool IsOpen { get; init; }
    public byte SortOrder { get; init; }
}

public sealed record AdjustmentReason
{
    public string ReasonCode { get; init; } = "";
    public string GroupCode { get; init; } = "";
    public string Description { get; init; } = "";
    public string Category { get; init; } = "";
    public bool IsDenial { get; init; }
}

/// <summary>A status change a user may make by hand (payments set Paid and PartiallyPaid).</summary>
public sealed record StatusTransition
{
    public string FromStatusCode { get; init; } = "";
    public string ToStatusCode { get; init; } = "";
    public string ToStatusName { get; init; } = "";
}

public sealed record Lookups(
    IReadOnlyList<Payer> Payers,
    IReadOnlyList<Provider> Providers,
    IReadOnlyList<ClaimStatus> Statuses,
    IReadOnlyList<AdjustmentReason> AdjustmentReasons,
    IReadOnlyList<StatusTransition> StatusTransitions);

public sealed record PatientMatch
{
    public int PatientId { get; init; }
    public string Mrn { get; init; } = "";
    public string FirstName { get; init; } = "";
    public string LastName { get; init; } = "";
    public DateOnly DateOfBirth { get; init; }
    public int? PrimaryPayerId { get; init; }
    public string? PrimaryPayerName { get; init; }
    public string? MemberId { get; init; }
}

// ---- Dashboard -------------------------------------------------------------

public sealed record DashboardTotals
{
    public int OpenClaims { get; init; }
    public decimal OpenBalance { get; init; }
    public decimal BalanceOver90Days { get; init; }
    public int DeniedClaims { get; init; }
    public decimal DeniedBalance { get; init; }
    public decimal PaymentsMonthToDate { get; init; }
    public decimal PaymentsPriorMonth { get; init; }
    public decimal? DenialRatePct { get; init; }
    public DateOnly AsOfDate { get; init; }
}

public sealed record StatusCount
{
    public string StatusCode { get; init; } = "";
    public string StatusName { get; init; } = "";
    public bool IsOpen { get; init; }
    public int ClaimCount { get; init; }
    public decimal Balance { get; init; }
}

public sealed record DashboardSummary(DashboardTotals Totals, IReadOnlyList<StatusCount> ByStatus);

// ---- Reports ---------------------------------------------------------------
// Percent columns are 0-100 values with one decimal, as the procedures return them.

public sealed record AgingRow
{
    public int PayerId { get; init; }
    public string PayerName { get; init; } = "";
    public string PayerType { get; init; } = "";
    public int? ProviderId { get; init; }
    public string? ProviderName { get; init; }
    public int OpenClaims { get; init; }
    public decimal Days0To30 { get; init; }
    public decimal Days31To60 { get; init; }
    public decimal Days61To90 { get; init; }
    public decimal Days91To120 { get; init; }
    public decimal Over120 { get; init; }
    public decimal TotalBalance { get; init; }
    public decimal? WeightedAverageDays { get; init; }
    public decimal? PercentOver90 { get; init; }
}

public sealed record RevenueMonth
{
    public DateOnly MonthStart { get; init; }
    public string MonthLabel { get; init; } = "";
    public int ClaimsSubmitted { get; init; }
    public decimal GrossCharges { get; init; }
    public decimal Payments { get; init; }
    public decimal ContractualAdjustments { get; init; }
    public decimal PatientResponsibility { get; init; }
    public decimal? NetCollectionRatePct { get; init; }
    public decimal? PaymentsPriorMonth { get; init; }
    public decimal? PaymentsChangePct { get; init; }
    public decimal PaymentsYearToDate { get; init; }
    public decimal PaymentsThreeMonthAvg { get; init; }
}

public sealed record RevenueByPayer
{
    public DateOnly MonthStart { get; init; }
    public string MonthLabel { get; init; } = "";
    public int PayerId { get; init; }
    public string PayerName { get; init; } = "";
    public string PayerType { get; init; } = "";
    public int ClaimsSubmitted { get; init; }
    public decimal GrossCharges { get; init; }
    public decimal Payments { get; init; }
    public decimal ContractualAdjustments { get; init; }
    public decimal PatientResponsibility { get; init; }
    public decimal? NetCollectionRatePct { get; init; }
    public decimal? ShareOfMonthPaymentsPct { get; init; }
    public long PaymentsRankInMonth { get; init; }
}

public sealed record DenialsByPayer
{
    public int PayerId { get; init; }
    public string PayerName { get; init; } = "";
    public string PayerType { get; init; } = "";
    public int ClaimsSubmitted { get; init; }
    public decimal ChargesSubmitted { get; init; }
    public int ClaimsDenied { get; init; }
    public decimal DeniedCharges { get; init; }
    public decimal? DenialRatePct { get; init; }
    public int ClaimsAppealed { get; init; }
    public int AppealsOverturned { get; init; }
    /// <summary>Appealed claims now paid or partially paid / claims appealed.</summary>
    public decimal? AppealOverturnRatePct { get; init; }
    public int ClaimsRecovered { get; init; }
    /// <summary>Denied claims now paid or partially paid by any route / claims denied.</summary>
    public decimal? DenialRecoveryRatePct { get; init; }
    public int StillDenied { get; init; }
    public decimal StillDeniedBalance { get; init; }
    public long DenialRateRank { get; init; }
}

public sealed record DenialsByReason
{
    public int PayerId { get; init; }
    public string PayerName { get; init; } = "";
    public int PayerClaimsSubmitted { get; init; }
    public int PayerClaimsDenied { get; init; }
    public decimal? PayerDenialRatePct { get; init; }
    public string DenialReasonCode { get; init; } = "";
    public string ReasonDescription { get; init; } = "";
    public string ReasonCategory { get; init; } = "";
    public int ClaimsDenied { get; init; }
    public decimal DeniedCharges { get; init; }
    public decimal StillDeniedBalance { get; init; }
    public decimal? ShareOfPayerDenialsPct { get; init; }
    public long ReasonRankForPayer { get; init; }
}

// ---- Imports (SSIS run history) -------------------------------------------

public sealed record ImportRun
{
    public int ImportLogId { get; init; }
    public string PackageName { get; init; } = "";
    public string SourceFileName { get; init; } = "";
    public Guid? ExecutionId { get; init; }
    public string Status { get; init; } = "";
    public DateTime StartedAt { get; init; }
    public DateTime? EndedAt { get; init; }
    public int? DurationMs { get; init; }
    public int? RowsRead { get; init; }
    public int? RowsLoaded { get; init; }
    public int? RowsRejected { get; init; }
    public int? RowsSkipped { get; init; }
    public string? ErrorMessage { get; init; }
    public string? ExecutedBy { get; init; }
}

public sealed record ImportErrorSummary
{
    public string ErrorCode { get; init; } = "";
    public string ErrorSource { get; init; } = "";
    public int ErrorCount { get; init; }
}

public sealed record ImportError
{
    public long ImportErrorId { get; init; }
    public int? StagingRowId { get; init; }
    public string? RecordKey { get; init; }
    public string ErrorSource { get; init; } = "";
    public string ErrorCode { get; init; } = "";
    public string? ErrorColumn { get; init; }
    public string ErrorMessage { get; init; } = "";
    public string? RawData { get; init; }
    public DateTime CreatedAt { get; init; }
}

public sealed record ImportRunDetail(
    ImportRun Run,
    IReadOnlyList<ImportErrorSummary> ErrorSummary,
    PagedResult<ImportError> Errors);
