using System.Globalization;
using System.Net;
using System.Net.Http.Json;
using System.Text.Json;
using HealthcareClaims.Api.Models;
using HealthcareClaims.Api.Security;
using HealthcareClaims.Api.Tests.Infrastructure;

namespace HealthcareClaims.Api.Tests.Database;

/// <summary>
/// Claims endpoints against the stored procedures. Each test that changes data
/// creates its own claim, so the tests do not depend on each other or on order.
/// </summary>
[Collection(DatabaseCollection.Name)]
[Trait("Category", "Database")]
public sealed class ClaimsEndpointTests(DatabaseApiFactory factory)
{
    private const string BillerName = "test:biller";
    private readonly HttpClient _viewer = factory.CreateClientFor(Roles.Viewer, "test:viewer");
    private readonly HttpClient _biller = factory.CreateClientFor(Roles.Biller, BillerName);

    private static readonly DateOnly Today = DateOnly.FromDateTime(DateTime.Today);

    /// <summary>Payment references must be unique across runs.</summary>
    private static string NewReference() => "TEST-" + Guid.NewGuid().ToString("N")[..20];

    private async Task<(int PatientId, int ProviderId, int PayerId)> ExistingParties()
    {
        var lookups = await HttpAssert.OkJson<Lookups>(await _viewer.GetAsync("/api/lookups"));
        var page = await HttpAssert.OkJson<PagedResult<ClaimSummary>>(await _viewer.GetAsync("/api/claims?pageSize=1"));
        return (page.Items[0].PatientId,
                lookups.Providers.First(p => p.IsActive).ProviderId,
                lookups.Payers.First(p => p.IsActive).PayerId);
    }

    /// <summary>Creates a two-line claim (100.00 + 50.00) with service a week ago.</summary>
    private async Task<CreateClaimResult> CreateClaim()
    {
        var (patientId, providerId, payerId) = await ExistingParties();
        var serviceDate = Today.AddDays(-7);
        var response = await _biller.PostAsJsonAsync("/api/claims", new CreateClaimRequest
        {
            PatientId = patientId,
            ProviderId = providerId,
            PayerId = payerId,
            ServiceFromDate = serviceDate,
            ServiceToDate = serviceDate,
            Lines =
            [
                new() { ServiceDate = serviceDate, ProcedureCode = "99214", DiagnosisCode = "e11.9", Units = 1, ChargeAmount = 100.00m },
                new() { ServiceDate = serviceDate, ProcedureCode = "83036", Modifier = "", DiagnosisCode = "E11.9", Units = 1, ChargeAmount = 50.00m },
            ],
        });
        await HttpAssert.Status(HttpStatusCode.Created, response);
        var created = (await response.Content.ReadFromJsonAsync<CreateClaimResult>())!;
        Assert.Equal($"/api/claims/{created.ClaimId}", response.Headers.Location?.AbsolutePath);
        return created;
    }

    private async Task<ClaimDetail> GetClaim(int claimId) =>
        await HttpAssert.OkJson<ClaimDetail>(await _viewer.GetAsync($"/api/claims/{claimId}"));

    // ---- Reading ---------------------------------------------------------------

    [Fact]
    public async Task Search_pages_and_sorts_on_the_server()
    {
        var first = await HttpAssert.OkJson<PagedResult<ClaimSummary>>(
            await _viewer.GetAsync("/api/claims?sort=ClaimNumber&direction=asc&pageSize=5&page=1"));
        var second = await HttpAssert.OkJson<PagedResult<ClaimSummary>>(
            await _viewer.GetAsync("/api/claims?sort=ClaimNumber&direction=asc&pageSize=5&page=2"));

        Assert.Equal(5, first.Items.Count);
        Assert.True(first.TotalCount >= 5000, $"TotalCount {first.TotalCount}");
        Assert.Equal(first.TotalCount, second.TotalCount);
        var numbers = first.Items.Concat(second.Items).Select(c => c.ClaimNumber).ToList();
        Assert.Equal(numbers.Order(StringComparer.Ordinal), numbers);
        Assert.Equal(10, numbers.Distinct().Count());
    }

    [Fact]
    public async Task Search_filters_by_status_and_payer()
    {
        var lookups = await HttpAssert.OkJson<Lookups>(await _viewer.GetAsync("/api/lookups"));
        var payerId = lookups.Payers[0].PayerId;

        var page = await HttpAssert.OkJson<PagedResult<ClaimSummary>>(
            await _viewer.GetAsync($"/api/claims?status=Paid&payerId={payerId}&pageSize=100"));

        Assert.NotEmpty(page.Items);
        Assert.All(page.Items, c =>
        {
            Assert.Equal("Paid", c.StatusCode);
            Assert.Equal(payerId, c.PayerId);
            Assert.Equal(0m, c.BalanceAmount);
        });
    }

    [Fact]
    public async Task Validation_inside_the_procedure_comes_back_as_a_400_with_its_message()
    {
        // The API checks the sort column's length only; the procedure owns the list of columns.
        var response = await _viewer.GetAsync("/api/claims?sort=Password");
        var problem = await HttpAssert.Problem(HttpStatusCode.BadRequest, response);
        Assert.Equal("Unsupported sort column.", problem.Detail);
    }

    [Fact]
    public async Task Unknown_claim_is_a_404()
    {
        var response = await _viewer.GetAsync("/api/claims/2147483647");
        await HttpAssert.Problem(HttpStatusCode.NotFound, response);
    }

    [Fact]
    public async Task Claim_detail_includes_lines_payments_adjustments_and_history()
    {
        var page = await HttpAssert.OkJson<PagedResult<ClaimSummary>>(
            await _viewer.GetAsync("/api/claims?status=Paid&pageSize=1"));
        var claim = await GetClaim(page.Items[0].ClaimId);

        Assert.Equal(page.Items[0].ClaimNumber, claim.Claim.ClaimNumber);
        Assert.Equal(8, claim.Claim.RowVersion.Length);
        Assert.NotEmpty(claim.Lines);
        Assert.Equal(claim.Claim.TotalCharge, claim.Lines.Sum(l => l.ChargeAmount));
        Assert.Equal(claim.Claim.PaidAmount, claim.Payments.Sum(p => p.Amount));
        Assert.Equal(claim.Claim.TotalCharge, claim.Claim.PaidAmount + claim.Claim.AdjustmentAmount);
        Assert.NotEmpty(claim.StatusHistory);
    }

    [Fact]
    public async Task Denied_queue_lists_denied_claims_highest_balance_first()
    {
        var page = await HttpAssert.OkJson<PagedResult<DeniedClaim>>(await _viewer.GetAsync("/api/claims/denied?pageSize=100"));

        Assert.NotEmpty(page.Items);
        Assert.All(page.Items, c => Assert.False(string.IsNullOrEmpty(c.DenialReasonCode)));
        var balances = page.Items.Select(c => c.BalanceAmount).ToList();
        Assert.Equal(balances.OrderDescending(), balances);
    }

    // ---- Writing ---------------------------------------------------------------

    [Fact]
    public async Task Created_claim_can_be_read_back()
    {
        var created = await CreateClaim();
        var claim = await GetClaim(created.ClaimId);

        Assert.Equal(created.ClaimNumber, claim.Claim.ClaimNumber);
        Assert.Equal("Submitted", claim.Claim.StatusCode);
        Assert.Equal(150.00m, claim.Claim.TotalCharge);
        Assert.Equal(150.00m, claim.Claim.BalanceAmount);
        Assert.Equal(Today, claim.Claim.SubmittedDate);
        Assert.Equal(BillerName, claim.Claim.CreatedBy);

        Assert.Equal([1, 2], claim.Lines.Select(l => (int)l.LineNumber));
        Assert.Equal("E11.9", claim.Lines[0].DiagnosisCode);      // upper-cased on the way in
        Assert.Null(claim.Lines[1].Modifier);                      // empty modifier stored as NULL

        var history = Assert.Single(claim.StatusHistory);
        Assert.Null(history.FromStatusCode);
        Assert.Equal("Submitted", history.ToStatusCode);
    }

    [Fact]
    public async Task Timestamps_are_sent_as_utc_with_an_offset()
    {
        // Read the raw JSON: a typed client would accept a time without an offset.
        var created = await CreateClaim();
        using var json = JsonDocument.Parse(await _viewer.GetStringAsync($"/api/claims/{created.ClaimId}"));
        var changedAt = json.RootElement.GetProperty("statusHistory")[0].GetProperty("changedAt").GetString()!;

        Assert.EndsWith("Z", changedAt);
        var age = DateTimeOffset.UtcNow - DateTimeOffset.Parse(changedAt, CultureInfo.InvariantCulture);
        Assert.InRange(age, TimeSpan.FromMinutes(-1), TimeSpan.FromMinutes(5));
    }

    [Fact]
    public async Task Rules_enforced_by_the_procedure_return_its_message()
    {
        var (patientId, providerId, payerId) = await ExistingParties();
        var serviceDate = Today.AddDays(-7);

        var response = await _biller.PostAsJsonAsync("/api/claims", new CreateClaimRequest
        {
            PatientId = patientId,
            ProviderId = providerId,
            PayerId = payerId,
            ServiceFromDate = serviceDate,
            ServiceToDate = serviceDate,
            Lines = [new() { ServiceDate = serviceDate.AddDays(-1), ProcedureCode = "99213", DiagnosisCode = "E11.9", ChargeAmount = 80m }],
        });

        var problem = await HttpAssert.Problem(HttpStatusCode.BadRequest, response);
        Assert.Equal("Each line's date of service must fall within the claim's service dates.", problem.Detail);
    }

    [Fact]
    public async Task Claim_for_an_unknown_patient_is_refused()
    {
        var (_, providerId, payerId) = await ExistingParties();
        var serviceDate = Today.AddDays(-7);

        var response = await _biller.PostAsJsonAsync("/api/claims", new CreateClaimRequest
        {
            PatientId = int.MaxValue,
            ProviderId = providerId,
            PayerId = payerId,
            ServiceFromDate = serviceDate,
            ServiceToDate = serviceDate,
            Lines = [new() { ServiceDate = serviceDate, ProcedureCode = "99213", DiagnosisCode = "E11.9", ChargeAmount = 80m }],
        });

        var problem = await HttpAssert.Problem(HttpStatusCode.BadRequest, response);
        Assert.Equal("The patient does not exist.", problem.Detail);
    }

    [Fact]
    public async Task Payments_reduce_the_balance_and_move_the_claim_to_paid()
    {
        var created = await CreateClaim();
        var url = $"/api/claims/{created.ClaimId}/payments";

        // 90.00 paid plus a 20.00 contractual adjustment leaves 40.00.
        var first = await HttpAssert.OkJson<PostPaymentResult>(await _biller.PostAsJsonAsync(url, new PostPaymentRequest
        {
            PaymentReference = NewReference(),
            PaymentDate = Today,
            Amount = 90.00m,
            PaymentMethod = "EFT",
            AdjustmentAmount = 20.00m,
            AdjustmentReasonCode = "CO-45",
        }));
        Assert.Equal("PartiallyPaid", first.NewStatusCode);
        Assert.Equal(40.00m, first.NewBalance);

        var last = await HttpAssert.OkJson<PostPaymentResult>(await _biller.PostAsJsonAsync(url, new PostPaymentRequest
        {
            PaymentReference = NewReference(),
            PaymentDate = Today,
            Amount = 40.00m,
            PaymentMethod = "Check",
            PaymentSource = "Patient",
        }));
        Assert.Equal("Paid", last.NewStatusCode);
        Assert.Equal(0m, last.NewBalance);

        var claim = await GetClaim(created.ClaimId);
        Assert.Equal(130.00m, claim.Claim.PaidAmount);
        Assert.Equal(20.00m, claim.Claim.AdjustmentAmount);
        Assert.Equal(2, claim.Payments.Count);
        var adjustment = Assert.Single(claim.Adjustments);
        Assert.Equal("CO-45", adjustment.ReasonCode);
        Assert.Equal(first.PaymentId, adjustment.PaymentId);
        Assert.Equal(["Submitted", "PartiallyPaid", "Paid"], claim.StatusHistory.OrderBy(h => h.ClaimStatusHistoryId).Select(h => h.ToStatusCode));

        // A paid claim is closed.
        var closed = await _biller.PostAsJsonAsync(url, new PostPaymentRequest
        {
            PaymentReference = NewReference(), PaymentDate = Today, Amount = 1m, PaymentMethod = "EFT",
        });
        var problem = await HttpAssert.Problem(HttpStatusCode.Conflict, closed);
        Assert.Equal("Payments cannot be posted to a claim with status Paid.", problem.Detail);
    }

    [Fact]
    public async Task The_same_remittance_cannot_be_posted_twice()
    {
        var created = await CreateClaim();
        var payment = new PostPaymentRequest
        {
            PaymentReference = NewReference(), PaymentDate = Today, Amount = 10.00m, PaymentMethod = "EFT",
        };
        var url = $"/api/claims/{created.ClaimId}/payments";

        await HttpAssert.Status(HttpStatusCode.OK, await _biller.PostAsJsonAsync(url, payment));
        var repeat = await _biller.PostAsJsonAsync(url, payment);

        var problem = await HttpAssert.Problem(HttpStatusCode.Conflict, repeat);
        Assert.Equal("A payment with this reference has already been posted.", problem.Detail);
        Assert.Equal(140.00m, (await GetClaim(created.ClaimId)).Claim.BalanceAmount);
    }

    [Fact]
    public async Task A_payment_larger_than_the_balance_is_refused()
    {
        var created = await CreateClaim();
        var response = await _biller.PostAsJsonAsync($"/api/claims/{created.ClaimId}/payments", new PostPaymentRequest
        {
            PaymentReference = NewReference(), PaymentDate = Today, Amount = 150.01m, PaymentMethod = "EFT",
        });

        var problem = await HttpAssert.Problem(HttpStatusCode.BadRequest, response);
        Assert.Equal("The payment and adjustment total more than the claim balance of 150.00.", problem.Detail);
    }

    [Fact]
    public async Task Payment_to_an_unknown_claim_is_a_404()
    {
        var response = await _biller.PostAsJsonAsync("/api/claims/2147483647/payments", new PostPaymentRequest
        {
            PaymentReference = NewReference(), PaymentDate = Today, Amount = 1m, PaymentMethod = "EFT",
        });
        var problem = await HttpAssert.Problem(HttpStatusCode.NotFound, response);
        Assert.Equal("Claim not found.", problem.Detail);
    }

    [Fact]
    public async Task Status_changes_use_the_row_version_to_catch_concurrent_edits()
    {
        var created = await CreateClaim();
        var url = $"/api/claims/{created.ClaimId}/status";
        var readVersion = (await GetClaim(created.ClaimId)).Claim.RowVersion;

        // Deny it.
        var denied = await HttpAssert.OkJson<UpdateClaimStatusResult>(await _biller.PutAsJsonAsync(url, new UpdateClaimStatusRequest
        {
            NewStatusCode = "Denied", DenialReasonCode = "CO-50", RowVersion = readVersion,
        }));
        Assert.NotEqual(readVersion, denied.RowVersion);

        // A second user still holding the old version is refused.
        var stale = await _biller.PutAsJsonAsync(url, new UpdateClaimStatusRequest
        {
            NewStatusCode = "Appealed", RowVersion = readVersion,
        });
        var conflict = await HttpAssert.Problem(HttpStatusCode.Conflict, stale);
        Assert.Equal("This claim was changed by someone else. Reload it and try again.", conflict.Detail);

        // With the current version the appeal goes through.
        await HttpAssert.Status(HttpStatusCode.OK, await _biller.PutAsJsonAsync(url, new UpdateClaimStatusRequest
        {
            NewStatusCode = "Appealed", Note = "Medical records attached.", RowVersion = denied.RowVersion,
        }));

        var claim = await GetClaim(created.ClaimId);
        Assert.Equal("Appealed", claim.Claim.StatusCode);
        Assert.Equal("CO-50", claim.Claim.DenialReasonCode);
        Assert.Equal(BillerName, claim.Claim.ModifiedBy);
        Assert.Equal("Medical records attached.", claim.StatusHistory.OrderBy(h => h.ClaimStatusHistoryId).Last().Note);
    }

    [Fact]
    public async Task Only_allowed_status_transitions_are_accepted()
    {
        var created = await CreateClaim();
        var url = $"/api/claims/{created.ClaimId}/status";
        var version = (await GetClaim(created.ClaimId)).Claim.RowVersion;

        // Paid is reached by posting payments, never set by hand.
        var paid = await _biller.PutAsJsonAsync(url, new UpdateClaimStatusRequest { NewStatusCode = "Paid", RowVersion = version });
        Assert.Equal("A claim cannot be changed from Submitted to Paid.",
            (await HttpAssert.Problem(HttpStatusCode.Conflict, paid)).Detail);

        // Denying needs a reason.
        var noReason = await _biller.PutAsJsonAsync(url, new UpdateClaimStatusRequest { NewStatusCode = "Denied", RowVersion = version });
        Assert.Equal("A valid denial reason code is required when denying a claim.",
            (await HttpAssert.Problem(HttpStatusCode.BadRequest, noReason)).Detail);

        // A contractual adjustment code is not a denial reason.
        var wrongCode = await _biller.PutAsJsonAsync(url, new UpdateClaimStatusRequest
        {
            NewStatusCode = "Denied", DenialReasonCode = "CO-45", RowVersion = version,
        });
        await HttpAssert.Problem(HttpStatusCode.BadRequest, wrongCode);

        Assert.Equal("Submitted", (await GetClaim(created.ClaimId)).Claim.StatusCode);
    }
}
