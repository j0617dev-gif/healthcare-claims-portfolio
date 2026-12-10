using System.ComponentModel.DataAnnotations;
using HealthcareClaims.Api.Models;

namespace HealthcareClaims.Api.Tests.Unit;

/// <summary>
/// The data annotations reject malformed requests before they reach the database.
/// Business rules (valid codes, date order, balances) are the procedures' job and
/// are covered by the database tests.
/// </summary>
public sealed class RequestValidationTests
{
    private static List<string> Errors(object model)
    {
        var results = new List<ValidationResult>();
        Validator.TryValidateObject(model, new ValidationContext(model), results, validateAllProperties: true);
        return results.SelectMany(r => r.MemberNames).ToList();
    }

    private static CreateClaimLine ValidLine() => new()
    {
        ServiceDate = new DateOnly(2026, 11, 2),
        ProcedureCode = "99213",
        DiagnosisCode = "E11.9",
        Units = 1,
        ChargeAmount = 125.00m,
    };

    [Fact]
    public void Default_search_is_valid() => Assert.Empty(Errors(new ClaimSearchQuery()));

    [Theory]
    [InlineData("asc")]
    [InlineData("DESC")]
    public void Sort_direction_accepts_asc_or_desc_in_any_case(string direction) =>
        Assert.Empty(Errors(new ClaimSearchQuery { Direction = direction }));

    [Fact]
    public void Search_refuses_other_sort_directions_and_oversized_pages()
    {
        var errors = Errors(new ClaimSearchQuery { Direction = "sideways", PageSize = 101, Page = 0 });
        Assert.Equal(["Direction", "Page", "PageSize"], errors.Order());
    }

    [Fact]
    public void Patient_search_needs_at_least_two_characters() =>
        Assert.Contains("Patient", Errors(new ClaimSearchQuery { Patient = "S" }));

    [Fact]
    public void A_claim_needs_its_ids_dates_and_at_least_one_line()
    {
        var errors = Errors(new CreateClaimRequest());
        Assert.Equal(["Lines", "PatientId", "PayerId", "ProviderId", "ServiceFromDate", "ServiceToDate"], errors.Order());
    }

    [Fact]
    public void A_line_needs_a_five_character_procedure_code_and_a_positive_charge()
    {
        var line = new CreateClaimLine
        {
            ServiceDate = new DateOnly(2026, 11, 2),
            ProcedureCode = "9921",
            DiagnosisCode = "E11.9",
            Units = 0,
            ChargeAmount = 0m,
        };
        Assert.Equal(["ChargeAmount", "ProcedureCode", "Units"], Errors(line).Order());
        Assert.Empty(Errors(ValidLine()));
    }

    [Theory]
    [InlineData(null)]
    [InlineData("")]
    [InlineData("25")]
    [InlineData("gt")]
    public void Modifier_is_optional_and_otherwise_two_letters_or_digits(string? modifier)
    {
        var line = ValidLine();
        Assert.Empty(Errors(new CreateClaimLine
        {
            ServiceDate = line.ServiceDate, ProcedureCode = line.ProcedureCode, DiagnosisCode = line.DiagnosisCode,
            ChargeAmount = line.ChargeAmount, Modifier = modifier,
        }));
    }

    [Theory]
    [InlineData("2")]
    [InlineData("259")]
    [InlineData("2-")]
    public void Modifier_of_the_wrong_shape_is_refused(string modifier)
    {
        var line = ValidLine();
        Assert.Equal(["Modifier"], Errors(new CreateClaimLine
        {
            ServiceDate = line.ServiceDate, ProcedureCode = line.ProcedureCode, DiagnosisCode = line.DiagnosisCode,
            ChargeAmount = line.ChargeAmount, Modifier = modifier,
        }));
    }

    [Theory]
    [InlineData(7)]
    [InlineData(9)]
    public void Status_change_needs_the_eight_byte_row_version(int length)
    {
        var request = new UpdateClaimStatusRequest { NewStatusCode = "Appealed", RowVersion = new byte[length] };
        Assert.Contains("RowVersion", Errors(request));
    }

    [Fact]
    public void Payment_needs_a_reference_a_date_a_method_and_a_positive_amount()
    {
        var errors = Errors(new PostPaymentRequest { Amount = 0m });
        Assert.Equal(["Amount", "PaymentDate", "PaymentMethod", "PaymentReference"], errors.Order());
    }

    [Fact]
    public void Payment_reference_is_at_most_30_characters()
    {
        var request = new PostPaymentRequest
        {
            PaymentReference = new string('R', 31),
            PaymentDate = new DateOnly(2026, 11, 30),
            Amount = 10m,
            PaymentMethod = "EFT",
        };
        Assert.Equal(["PaymentReference"], Errors(request));
    }
}
