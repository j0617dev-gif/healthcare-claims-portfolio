using System.Net;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Security.Cryptography;
using HealthcareClaims.Api.Security;
using HealthcareClaims.Api.Tests.Infrastructure;
using Microsoft.IdentityModel.Tokens;

namespace HealthcareClaims.Api.Tests.Http;

/// <summary>
/// Requests the API must refuse before any stored procedure runs: no token, a bad
/// token, the wrong role, or a malformed request. The factory's connection string
/// points at a closed port, so these tests also show that nothing reached SQL Server.
/// </summary>
public sealed class AuthAndValidationTests(NoDatabaseApiFactory factory) : IClassFixture<NoDatabaseApiFactory>
{
    private static object ValidClaim() => new
    {
        patientId = 1,
        providerId = 1,
        payerId = 1,
        serviceFromDate = "2026-11-02",
        serviceToDate = "2026-11-02",
        lines = new[] { new { serviceDate = "2026-11-02", procedureCode = "99213", diagnosisCode = "E11.9", units = 1, chargeAmount = 125.00 } },
    };

    [Theory]
    [InlineData("/api/claims")]
    [InlineData("/api/claims/1")]
    [InlineData("/api/claims/denied")]
    [InlineData("/api/lookups")]
    [InlineData("/api/dashboard")]
    [InlineData("/api/reports/aging")]
    [InlineData("/api/imports")]
    public async Task Every_data_endpoint_requires_a_token(string url)
    {
        var response = await factory.CreateClient().GetAsync(url);
        await HttpAssert.Problem(HttpStatusCode.Unauthorized, response);
    }

    [Fact]
    public async Task A_token_signed_with_another_key_is_refused()
    {
        var forged = new TokenIssuer(new JwtSettings(), new SymmetricSecurityKey(RandomNumberGenerator.GetBytes(32)))
            .Issue("intruder", Roles.Biller).Token;
        var client = factory.CreateClient();
        client.DefaultRequestHeaders.Authorization = new AuthenticationHeaderValue("Bearer", forged);

        var response = await client.GetAsync("/api/claims");

        await HttpAssert.Status(HttpStatusCode.Unauthorized, response);
    }

    [Fact]
    public async Task A_viewer_cannot_create_claims()
    {
        var response = await factory.CreateClientFor(Roles.Viewer).PostAsJsonAsync("/api/claims", ValidClaim());
        await HttpAssert.Problem(HttpStatusCode.Forbidden, response);
    }

    [Fact]
    public async Task A_viewer_cannot_change_status_or_post_payments()
    {
        var client = factory.CreateClientFor(Roles.Viewer);

        var status = await client.PutAsJsonAsync("/api/claims/1/status",
            new { newStatusCode = "Appealed", rowVersion = Convert.ToBase64String(new byte[8]) });
        var payment = await client.PostAsJsonAsync("/api/claims/1/payments",
            new { paymentReference = "R1", paymentDate = "2026-11-30", amount = 10, paymentMethod = "EFT" });

        await HttpAssert.Status(HttpStatusCode.Forbidden, status);
        await HttpAssert.Status(HttpStatusCode.Forbidden, payment);
    }

    [Fact]
    public async Task A_token_with_an_unknown_role_cannot_read()
    {
        var response = await factory.CreateClientFor("Administrator").GetAsync("/api/claims");
        await HttpAssert.Status(HttpStatusCode.Forbidden, response);
    }

    [Fact]
    public async Task A_claim_without_lines_is_rejected_with_field_errors()
    {
        var response = await factory.CreateClientFor(Roles.Biller).PostAsJsonAsync("/api/claims", new
        {
            patientId = 1,
            providerId = 1,
            payerId = 1,
            serviceFromDate = "2026-11-02",
            serviceToDate = "2026-11-02",
            lines = Array.Empty<object>(),
        });

        var problem = await HttpAssert.ValidationProblem(response);
        Assert.Contains("Lines", problem.Errors.Keys);
    }

    [Fact]
    public async Task Errors_in_a_line_name_the_line_and_field()
    {
        var response = await factory.CreateClientFor(Roles.Biller).PostAsJsonAsync("/api/claims", new
        {
            patientId = 1,
            providerId = 1,
            payerId = 1,
            serviceFromDate = "2026-11-02",
            serviceToDate = "2026-11-02",
            lines = new[] { new { serviceDate = "2026-11-02", procedureCode = "992", diagnosisCode = "E11.9", units = 1, chargeAmount = 125.00 } },
        });

        var problem = await HttpAssert.ValidationProblem(response);
        Assert.Contains("Lines[0].ProcedureCode", problem.Errors.Keys);
    }

    [Theory]
    [InlineData("/api/claims?pageSize=101")]
    [InlineData("/api/claims?direction=sideways")]
    [InlineData("/api/claims/denied?page=0")]
    [InlineData("/api/reports/aging?detail=Clinic")]
    [InlineData("/api/reports/aging?agingBasis=Paid")]
    [InlineData("/api/reports/revenue?toMonth=2026-11-01")]
    [InlineData("/api/reports/denials?fromDate=not-a-date&toDate=2026-11-30")]
    [InlineData("/api/patients?search=a")]
    [InlineData("/api/patients?search=smith&maxRows=500")]
    public async Task Malformed_query_strings_are_400s(string url)
    {
        var response = await factory.CreateClientFor(Roles.Viewer).GetAsync(url);
        await HttpAssert.ValidationProblem(response);
    }

    [Fact]
    public async Task Demo_sign_in_does_not_exist_unless_enabled()
    {
        var response = await factory.CreateClient().PostAsJsonAsync("/api/demo-auth/token",
            new { userName = "pat", role = Roles.Biller });
        await HttpAssert.Status(HttpStatusCode.NotFound, response);
    }

    [Fact]
    public async Task OpenApi_document_is_only_served_in_Development()
    {
        // The fallback policy covers unknown URLs too: anonymous callers get 401 and
        // learn nothing about which URLs exist; a signed-in caller gets 404.
        await HttpAssert.Status(HttpStatusCode.Unauthorized, await factory.CreateClient().GetAsync("/openapi/v1.json"));
        await HttpAssert.Status(HttpStatusCode.NotFound, await factory.CreateClientFor(Roles.Viewer).GetAsync("/openapi/v1.json"));
    }
}
