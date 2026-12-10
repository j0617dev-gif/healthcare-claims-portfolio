using System.Data;
using System.Text.Json;
using HealthcareClaims.Api.Data;
using HealthcareClaims.Api.Infrastructure;
using Microsoft.Data.SqlClient;

namespace HealthcareClaims.Api.Tests.Unit;

public sealed class SqlErrorHandlerTests
{
    [Theory]
    [InlineData(50400, 400)]
    [InlineData(50404, 404)]
    [InlineData(50409, 409)]
    public void Procedure_error_numbers_map_to_client_errors(int sqlErrorNumber, int expectedStatus) =>
        Assert.Equal(expectedStatus, SqlErrorHandler.Map(sqlErrorNumber).Status);

    [Theory]
    [InlineData(1205)]    // deadlock victim
    [InlineData(2627)]    // unique key violation the procedures did not anticipate
    [InlineData(547)]     // foreign key violation
    [InlineData(-2)]      // client timeout
    public void Any_other_database_error_is_a_500(int sqlErrorNumber) =>
        Assert.Equal(500, SqlErrorHandler.Map(sqlErrorNumber).Status);
}

public sealed class ToIdListTests
{
    [Fact]
    public void No_payers_means_null_so_the_procedure_includes_all() =>
        Assert.Null(ReportingRepository.ToIdList([]));

    [Fact]
    public void Payer_ids_become_a_comma_list_without_duplicates() =>
        Assert.Equal("4,1,9", ReportingRepository.ToIdList([4, 1, 4, 9, 1]));
}

public sealed class DateOnlyTypeHandlerTests
{
    private readonly DateOnlyTypeHandler _handler = new();

    [Fact]
    public void Reads_a_sql_date_returned_as_DateTime() =>
        Assert.Equal(new DateOnly(2026, 3, 31), _handler.Parse(new DateTime(2026, 3, 31)));

    [Fact]
    public void Sends_DateOnly_as_a_sql_date_parameter()
    {
        var parameter = new SqlParameter();
        _handler.SetValue(parameter, new DateOnly(2025, 12, 1));

        Assert.Equal(DbType.Date, parameter.DbType);
        Assert.Equal(new DateTime(2025, 12, 1), parameter.Value);
    }

    [Fact]
    public void Refuses_values_that_are_not_dates() =>
        Assert.Throws<DataException>(() => _handler.Parse("2025-12-01"));
}

public sealed class UtcDateTimeConverterTests
{
    private static readonly JsonSerializerOptions Options = new() { Converters = { new UtcDateTimeConverter() } };

    [Fact]
    public void A_database_time_without_a_kind_is_written_as_utc()
    {
        // What SqlClient returns for a datetime2 column.
        var fromDatabase = new DateTime(2026, 12, 10, 19, 15, 52, DateTimeKind.Unspecified);
        Assert.Equal("\"2026-12-10T19:15:52Z\"", JsonSerializer.Serialize(fromDatabase, Options));
    }

    [Fact]
    public void A_utc_time_is_written_unchanged()
    {
        var utc = new DateTime(2026, 12, 10, 19, 15, 52, DateTimeKind.Utc);
        Assert.Equal("\"2026-12-10T19:15:52Z\"", JsonSerializer.Serialize(utc, Options));
    }

    [Fact]
    public void A_time_with_an_offset_is_read_as_utc()
    {
        var read = JsonSerializer.Deserialize<DateTime>("\"2026-12-10T13:15:52-06:00\"", Options);
        Assert.Equal(DateTimeKind.Utc, read.Kind);
        Assert.Equal(new DateTime(2026, 12, 10, 19, 15, 52, DateTimeKind.Utc), read);
    }
}
