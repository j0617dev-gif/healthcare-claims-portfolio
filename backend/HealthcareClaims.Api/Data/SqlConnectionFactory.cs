using System.Data;
using Dapper;
using Microsoft.Data.SqlClient;

namespace HealthcareClaims.Api.Data;

/// <summary>
/// Creates connections to the HealthcareClaims database. The connection string
/// comes from configuration (ConnectionStrings:HealthcareClaims) - user secrets
/// or an environment variable outside development, never a committed file.
/// ADO.NET pools the underlying connections, so opening one per request is cheap.
/// </summary>
public sealed class SqlConnectionFactory
{
    private readonly string _connectionString;

    public SqlConnectionFactory(IConfiguration configuration)
    {
        _connectionString = configuration.GetConnectionString("HealthcareClaims")
            ?? throw new InvalidOperationException(
                "Connection string 'HealthcareClaims' is not configured. See backend/README.md.");
    }

    public SqlConnection Create() => new(_connectionString);
}

/// <summary>
/// Lets Dapper read SQL Server <c>date</c> columns into <see cref="DateOnly"/>
/// and send <see cref="DateOnly"/> parameters as <c>date</c>.
/// </summary>
public sealed class DateOnlyTypeHandler : SqlMapper.TypeHandler<DateOnly>
{
    public override DateOnly Parse(object value) => value switch
    {
        DateTime dateTime => DateOnly.FromDateTime(dateTime),
        DateOnly date => date,
        _ => throw new DataException($"Cannot convert {value.GetType().Name} to DateOnly."),
    };

    public override void SetValue(IDbDataParameter parameter, DateOnly value)
    {
        parameter.DbType = DbType.Date;
        parameter.Value = value.ToDateTime(TimeOnly.MinValue);
    }
}
