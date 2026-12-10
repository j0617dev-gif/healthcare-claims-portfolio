using System.Data;
using Dapper;
using HealthcareClaims.Api.Models;

namespace HealthcareClaims.Api.Data;

/// <summary>
/// Claims: search, detail, create, status changes, payments and the denial work
/// queue. Each method calls one stored procedure; no SQL text lives in the API.
/// </summary>
public sealed class ClaimsRepository(SqlConnectionFactory connections)
{
    public async Task<PagedResult<ClaimSummary>> SearchAsync(ClaimSearchQuery query, CancellationToken cancellationToken)
    {
        var parameters = new DynamicParameters(new
        {
            query.ClaimNumber,
            PatientSearch = query.Patient,
            query.PayerId,
            query.ProviderId,
            StatusCode = query.Status,
            query.ServiceFrom,
            query.ServiceTo,
            query.MinBalance,
            SortColumn = query.Sort,
            SortDirection = query.Direction.ToUpperInvariant(),
            PageNumber = query.Page,
            query.PageSize,
        });
        parameters.Add("TotalCount", dbType: DbType.Int32, direction: ParameterDirection.Output);

        await using var connection = connections.Create();
        var rows = await connection.QueryAsync<ClaimSummary>(
            Command("dbo.usp_Claims_Search", parameters, cancellationToken));

        return new PagedResult<ClaimSummary>(rows.AsList(), parameters.Get<int>("TotalCount"), query.Page, query.PageSize);
    }

    /// <summary>Returns null when the claim does not exist.</summary>
    public async Task<ClaimDetail?> GetByIdAsync(int claimId, CancellationToken cancellationToken)
    {
        await using var connection = connections.Create();
        using var results = await connection.QueryMultipleAsync(
            Command("dbo.usp_Claim_GetById", new { ClaimId = claimId }, cancellationToken));

        var header = await results.ReadSingleOrDefaultAsync<ClaimHeader>();
        if (header is null)
            return null;

        return new ClaimDetail(
            header,
            (await results.ReadAsync<ClaimLine>()).AsList(),
            (await results.ReadAsync<ClaimPayment>()).AsList(),
            (await results.ReadAsync<ClaimAdjustment>()).AsList(),
            (await results.ReadAsync<ClaimStatusChange>()).AsList());
    }

    public async Task<CreateClaimResult> CreateAsync(CreateClaimRequest request, string createdBy, CancellationToken cancellationToken)
    {
        // The lines go to the procedure as one table-valued parameter (dbo.ClaimLineInput),
        // so the header and all lines are inserted in a single call and transaction.
        var lines = new DataTable();
        lines.Columns.Add("LineNumber", typeof(short));
        lines.Columns.Add("ServiceDate", typeof(DateTime));
        lines.Columns.Add("ProcedureCode", typeof(string));
        lines.Columns.Add("Modifier", typeof(string));
        lines.Columns.Add("DiagnosisCode", typeof(string));
        lines.Columns.Add("Units", typeof(short));
        lines.Columns.Add("ChargeAmount", typeof(decimal));
        short lineNumber = 0;
        foreach (var line in request.Lines)
        {
            lines.Rows.Add(++lineNumber, line.ServiceDate!.Value.ToDateTime(TimeOnly.MinValue),
                line.ProcedureCode.Trim().ToUpperInvariant(),
                string.IsNullOrWhiteSpace(line.Modifier) ? DBNull.Value : line.Modifier.Trim().ToUpperInvariant(),
                line.DiagnosisCode.Trim().ToUpperInvariant(), line.Units, line.ChargeAmount);
        }

        var parameters = new DynamicParameters(new
        {
            request.PatientId,
            request.ProviderId,
            request.PayerId,
            request.ServiceFromDate,
            request.ServiceToDate,
            SubmittedDate = request.SubmittedDate ?? DateOnly.FromDateTime(DateTime.Today),
            Lines = lines.AsTableValuedParameter("dbo.ClaimLineInput"),
            CreatedBy = createdBy,
        });
        parameters.Add("ClaimId", dbType: DbType.Int32, direction: ParameterDirection.Output);
        parameters.Add("ClaimNumber", dbType: DbType.AnsiString, size: 20, direction: ParameterDirection.Output);

        await using var connection = connections.Create();
        await connection.ExecuteAsync(Command("dbo.usp_Claim_Create", parameters, cancellationToken));
        return new CreateClaimResult(parameters.Get<int>("ClaimId"), parameters.Get<string>("ClaimNumber"));
    }

    public async Task<byte[]> UpdateStatusAsync(int claimId, UpdateClaimStatusRequest request, string changedBy, CancellationToken cancellationToken)
    {
        var parameters = new DynamicParameters(new
        {
            ClaimId = claimId,
            request.NewStatusCode,
            request.DenialReasonCode,
            request.Note,
            ChangedBy = changedBy,
        });
        parameters.Add("RowVersion", request.RowVersion, DbType.Binary, size: 8);
        parameters.Add("NewRowVersion", dbType: DbType.Binary, size: 8, direction: ParameterDirection.Output);

        await using var connection = connections.Create();
        await connection.ExecuteAsync(Command("dbo.usp_Claim_UpdateStatus", parameters, cancellationToken));
        return parameters.Get<byte[]>("NewRowVersion");
    }

    public async Task<PostPaymentResult> PostPaymentAsync(int claimId, PostPaymentRequest request, string createdBy, CancellationToken cancellationToken)
    {
        var parameters = new DynamicParameters(new
        {
            ClaimId = claimId,
            request.PaymentReference,
            request.PaymentDate,
            request.Amount,
            request.PaymentMethod,
            request.PaymentSource,
            request.AdjustmentAmount,
            request.AdjustmentReasonCode,
            CreatedBy = createdBy,
        });
        parameters.Add("PaymentId", dbType: DbType.Int32, direction: ParameterDirection.Output);
        parameters.Add("NewStatusCode", dbType: DbType.AnsiString, size: 20, direction: ParameterDirection.Output);
        parameters.Add("NewBalance", dbType: DbType.Decimal, precision: 12, scale: 2, direction: ParameterDirection.Output);

        await using var connection = connections.Create();
        await connection.ExecuteAsync(Command("dbo.usp_Payment_Process", parameters, cancellationToken));
        return new PostPaymentResult(
            parameters.Get<int>("PaymentId"), parameters.Get<string>("NewStatusCode"), parameters.Get<decimal>("NewBalance"));
    }

    public async Task<PagedResult<DeniedClaim>> GetDeniedAsync(DeniedClaimsQuery query, CancellationToken cancellationToken)
    {
        var parameters = new DynamicParameters(new
        {
            query.PayerId,
            query.DenialReasonCode,
            query.DeniedFrom,
            query.DeniedTo,
            PageNumber = query.Page,
            query.PageSize,
        });
        parameters.Add("TotalCount", dbType: DbType.Int32, direction: ParameterDirection.Output);

        await using var connection = connections.Create();
        var rows = await connection.QueryAsync<DeniedClaim>(
            Command("dbo.usp_Claims_GetDenied", parameters, cancellationToken));
        return new PagedResult<DeniedClaim>(rows.AsList(), parameters.Get<int>("TotalCount"), query.Page, query.PageSize);
    }

    internal static CommandDefinition Command(string procedure, object parameters, CancellationToken cancellationToken) =>
        new(procedure, parameters, commandType: CommandType.StoredProcedure, commandTimeout: 30, cancellationToken: cancellationToken);
}
