using System.ComponentModel.DataAnnotations;

namespace HealthcareClaims.Api.Models;

// Property names match the stored procedures' column names, so Dapper maps them
// without any configuration. Business rules (valid codes, date order, balances)
// are enforced by the procedures; the attributes here only reject requests that
// are malformed before they reach the database.

/// <summary>Filters, sort and page for the claims search. Every filter is optional.</summary>
public sealed class ClaimSearchQuery
{
    /// <summary>Exact claim number, for example CLM000054321.</summary>
    [StringLength(20)]
    public string? ClaimNumber { get; init; }

    /// <summary>Patient MRN (exact) or the start of the patient's last name.</summary>
    [StringLength(50, MinimumLength = 2)]
    public string? Patient { get; init; }

    public int? PayerId { get; init; }
    public int? ProviderId { get; init; }

    [StringLength(20)]
    public string? Status { get; init; }

    public DateOnly? ServiceFrom { get; init; }
    public DateOnly? ServiceTo { get; init; }

    [Range(0, 9_999_999_999.99)]
    public decimal? MinBalance { get; init; }

    /// <summary>ClaimNumber, PatientName, PayerName, ServiceFromDate, SubmittedDate, StatusCode, TotalCharge or BalanceAmount.</summary>
    [StringLength(30)]
    public string Sort { get; init; } = "ServiceFromDate";

    /// <summary>ASC or DESC.</summary>
    [RegularExpression("^(?i)(asc|desc)$")]
    public string Direction { get; init; } = "DESC";

    [Range(1, 100_000)]
    public int Page { get; init; } = 1;

    [Range(1, 100)]
    public int PageSize { get; init; } = 25;
}

public sealed record ClaimSummary
{
    public int ClaimId { get; init; }
    public string ClaimNumber { get; init; } = "";
    public int PatientId { get; init; }
    public string Mrn { get; init; } = "";
    public string PatientName { get; init; } = "";
    public int ProviderId { get; init; }
    public string ProviderName { get; init; } = "";
    public int PayerId { get; init; }
    public string PayerName { get; init; } = "";
    public DateOnly ServiceFromDate { get; init; }
    public DateOnly SubmittedDate { get; init; }
    public string StatusCode { get; init; } = "";
    public string StatusName { get; init; } = "";
    public decimal TotalCharge { get; init; }
    public decimal PaidAmount { get; init; }
    public decimal BalanceAmount { get; init; }
}

public sealed record ClaimHeader
{
    public int ClaimId { get; init; }
    public string ClaimNumber { get; init; } = "";
    public int PatientId { get; init; }
    public string Mrn { get; init; } = "";
    public string PatientFirstName { get; init; } = "";
    public string PatientLastName { get; init; } = "";
    public DateOnly PatientDateOfBirth { get; init; }
    public string? MemberId { get; init; }
    public int ProviderId { get; init; }
    public string ProviderName { get; init; } = "";
    public string ProviderNpi { get; init; } = "";
    public int PayerId { get; init; }
    public string PayerName { get; init; } = "";
    public string PayerType { get; init; } = "";
    public DateOnly ServiceFromDate { get; init; }
    public DateOnly ServiceToDate { get; init; }
    public DateOnly SubmittedDate { get; init; }
    public string StatusCode { get; init; } = "";
    public string StatusName { get; init; } = "";
    public bool IsOpen { get; init; }
    public decimal TotalCharge { get; init; }
    public decimal PaidAmount { get; init; }
    public decimal AdjustmentAmount { get; init; }
    public decimal BalanceAmount { get; init; }
    public string? DenialReasonCode { get; init; }
    public string? DenialReasonDescription { get; init; }
    public DateOnly? DeniedDate { get; init; }
    public int? ImportLogId { get; init; }
    public DateTime CreatedAt { get; init; }
    public string CreatedBy { get; init; } = "";
    public DateTime? ModifiedAt { get; init; }
    public string? ModifiedBy { get; init; }

    /// <summary>Send this back unchanged when changing the claim's status (optimistic concurrency).</summary>
    public byte[] RowVersion { get; init; } = [];
}

public sealed record ClaimLine
{
    public int ClaimDetailId { get; init; }
    public short LineNumber { get; init; }
    public DateOnly ServiceDate { get; init; }
    public string ProcedureCode { get; init; } = "";
    public string? Modifier { get; init; }
    public string DiagnosisCode { get; init; } = "";
    public short Units { get; init; }
    public decimal ChargeAmount { get; init; }
}

public sealed record ClaimPayment
{
    public int PaymentId { get; init; }
    public string PaymentReference { get; init; } = "";
    public DateOnly PaymentDate { get; init; }
    public decimal Amount { get; init; }
    public string PaymentMethod { get; init; } = "";
    public string PaymentSource { get; init; } = "";
    public DateTime CreatedAt { get; init; }
    public string CreatedBy { get; init; } = "";
}

public sealed record ClaimAdjustment
{
    public int AdjustmentId { get; init; }
    public int? PaymentId { get; init; }
    public string ReasonCode { get; init; } = "";
    public string GroupCode { get; init; } = "";
    public string ReasonDescription { get; init; } = "";
    public DateOnly AdjustmentDate { get; init; }
    public decimal Amount { get; init; }
    public DateTime CreatedAt { get; init; }
    public string CreatedBy { get; init; } = "";
}

public sealed record ClaimStatusChange
{
    public long ClaimStatusHistoryId { get; init; }
    public string? FromStatusCode { get; init; }
    public string ToStatusCode { get; init; } = "";
    public string ToStatusName { get; init; } = "";
    public DateTime ChangedAt { get; init; }
    public string ChangedBy { get; init; } = "";
    public string? Note { get; init; }
}

/// <summary>Everything the claim detail page shows, read in one database round trip.</summary>
public sealed record ClaimDetail(
    ClaimHeader Claim,
    IReadOnlyList<ClaimLine> Lines,
    IReadOnlyList<ClaimPayment> Payments,
    IReadOnlyList<ClaimAdjustment> Adjustments,
    IReadOnlyList<ClaimStatusChange> StatusHistory);

public sealed class CreateClaimRequest
{
    [Required] public int? PatientId { get; init; }
    [Required] public int? ProviderId { get; init; }
    [Required] public int? PayerId { get; init; }
    [Required] public DateOnly? ServiceFromDate { get; init; }
    [Required] public DateOnly? ServiceToDate { get; init; }

    /// <summary>Defaults to today when omitted.</summary>
    public DateOnly? SubmittedDate { get; init; }

    [Required, MinLength(1), MaxLength(50)]
    public List<CreateClaimLine> Lines { get; init; } = [];
}

public sealed class CreateClaimLine
{
    [Required] public DateOnly? ServiceDate { get; init; }

    /// <summary>CPT/HCPCS code, 5 letters or digits.</summary>
    [Required, StringLength(5, MinimumLength = 5)]
    public string ProcedureCode { get; init; } = "";

    /// <summary>Optional 2-character modifier, for example 25. Empty or missing means none.</summary>
    [RegularExpression("^[A-Za-z0-9]{2}$", ErrorMessage = "Modifier must be 2 letters or digits.")]
    public string? Modifier { get; init; }

    /// <summary>ICD-10-CM code, for example E11.9.</summary>
    [Required, StringLength(8, MinimumLength = 3)]
    public string DiagnosisCode { get; init; } = "";

    [Range(1, 999)]
    public short Units { get; init; } = 1;

    [Range(0.01, 999_999.99)]
    public decimal ChargeAmount { get; init; }
}

public sealed record CreateClaimResult(int ClaimId, string ClaimNumber);

public sealed class UpdateClaimStatusRequest
{
    /// <summary>The new status, for example Appealed or Denied. Paid and PartiallyPaid are set by posting payments.</summary>
    [Required, StringLength(20)]
    public string NewStatusCode { get; init; } = "";

    /// <summary>Required when the new status is Denied (a CARC code such as CO-50).</summary>
    [StringLength(10)]
    public string? DenialReasonCode { get; init; }

    [StringLength(500)]
    public string? Note { get; init; }

    /// <summary>The claim's RowVersion from when it was read.</summary>
    [Required, MinLength(8), MaxLength(8)]
    public byte[] RowVersion { get; init; } = [];
}

public sealed record UpdateClaimStatusResult(byte[] RowVersion);

public sealed class PostPaymentRequest
{
    /// <summary>Remittance (ERA/check) reference. Must be unique: posting it twice is refused.</summary>
    [Required, StringLength(30, MinimumLength = 1)]
    public string PaymentReference { get; init; } = "";

    [Required] public DateOnly? PaymentDate { get; init; }

    [Range(0.01, 9_999_999.99)]
    public decimal Amount { get; init; }

    /// <summary>EFT, Check, Card or Cash.</summary>
    [Required, StringLength(10)]
    public string PaymentMethod { get; init; } = "";

    /// <summary>Payer (default) or Patient.</summary>
    [StringLength(10)]
    public string PaymentSource { get; init; } = "Payer";

    /// <summary>Optional adjustment from the same remittance, for example a CO-45 contractual write-off.</summary>
    [Range(0.00, 9_999_999.99)]
    public decimal? AdjustmentAmount { get; init; }

    [StringLength(10)]
    public string? AdjustmentReasonCode { get; init; }
}

public sealed record PostPaymentResult(int PaymentId, string NewStatusCode, decimal NewBalance);

public sealed class DeniedClaimsQuery
{
    public int? PayerId { get; init; }

    [StringLength(10)]
    public string? DenialReasonCode { get; init; }

    public DateOnly? DeniedFrom { get; init; }
    public DateOnly? DeniedTo { get; init; }

    [Range(1, 100_000)]
    public int Page { get; init; } = 1;

    [Range(1, 100)]
    public int PageSize { get; init; } = 25;
}

public sealed record DeniedClaim
{
    public int ClaimId { get; init; }
    public string ClaimNumber { get; init; } = "";
    public string Mrn { get; init; } = "";
    public string PatientName { get; init; } = "";
    public string PayerName { get; init; } = "";
    public string DenialReasonCode { get; init; } = "";
    public string DenialReasonDescription { get; init; } = "";
    public string DenialCategory { get; init; } = "";
    public DateOnly DeniedDate { get; init; }
    public int DaysSinceDenial { get; init; }
    public DateOnly ServiceFromDate { get; init; }
    public decimal TotalCharge { get; init; }
    public decimal BalanceAmount { get; init; }
}
