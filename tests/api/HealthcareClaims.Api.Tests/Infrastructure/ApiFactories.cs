using System.Net.Http.Headers;
using System.Security.Cryptography;
using HealthcareClaims.Api.Security;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.Data.SqlClient;
using Microsoft.Extensions.DependencyInjection;

namespace HealthcareClaims.Api.Tests.Infrastructure;

/// <summary>
/// Hosts the real API in memory (WebApplicationFactory) with test settings. The
/// signing key is random per run, so no key is stored anywhere.
/// </summary>
public abstract class ApiFactoryBase : WebApplicationFactory<Program>
{
    /// <summary>
    /// Points at a closed local port. Tests that must not reach a database use it,
    /// so an accidental query fails fast instead of reading the developer's data.
    /// </summary>
    protected const string UnreachableDatabase =
        "Server=127.0.0.1,1;Database=NotUsedByTheseTests;Integrated Security=true;Encrypt=false;Connect Timeout=2";

    protected abstract string EnvironmentName { get; }
    protected abstract string ConnectionString { get; }

    protected override void ConfigureWebHost(IWebHostBuilder builder)
    {
        builder.UseEnvironment(EnvironmentName);
        builder.UseSetting("ConnectionStrings:HealthcareClaims", ConnectionString);
        builder.UseSetting("Jwt:SigningKey", Convert.ToBase64String(RandomNumberGenerator.GetBytes(32)));
    }

    /// <summary>A client that sends a token for the given role, signed by this API's key.</summary>
    public HttpClient CreateClientFor(string role, string userName = "test:user")
    {
        var client = CreateClient();
        var (token, _) = Services.GetRequiredService<TokenIssuer>().Issue(userName, role);
        client.DefaultRequestHeaders.Authorization = new AuthenticationHeaderValue("Bearer", token);
        return client;
    }
}

/// <summary>
/// For authentication, authorization and request validation tests. These are
/// all decided before a controller runs, so no database is needed (or reachable).
/// </summary>
public sealed class NoDatabaseApiFactory : ApiFactoryBase
{
    protected override string EnvironmentName => "Testing";
    protected override string ConnectionString => UnreachableDatabase;
}

/// <summary>
/// The Development configuration: demo sign-in enabled, OpenAPI document and
/// Swagger UI mapped. Still no database.
/// </summary>
public sealed class DevelopmentApiFactory : ApiFactoryBase
{
    protected override string EnvironmentName => "Development";
    protected override string ConnectionString => UnreachableDatabase;
}

/// <summary>
/// For tests that run the stored procedures. Needs a disposable database, deployed
/// with database/deploy.ps1, whose connection string is in the
/// HEALTHCARECLAIMS_TEST_CONNECTION environment variable (tests/api/Run-ApiTests.ps1
/// does both). The tests create claims and post payments, so the database name
/// must contain "Test": this keeps them away from a development database.
/// </summary>
public sealed class DatabaseApiFactory : ApiFactoryBase
{
    public const string ConnectionVariable = "HEALTHCARECLAIMS_TEST_CONNECTION";

    private readonly string _connectionString;

    public DatabaseApiFactory()
    {
        _connectionString = Environment.GetEnvironmentVariable(ConnectionVariable)
            ?? throw new InvalidOperationException(
                $"Database tests need the {ConnectionVariable} environment variable. " +
                "Run tests/api/Run-ApiTests.ps1, or deploy a test database and set the variable yourself. " +
                "To run only the tests that need no database: dotnet test --filter \"Category!=Database\".");

        var database = new SqlConnectionStringBuilder(_connectionString).InitialCatalog;
        if (!database.Contains("Test", StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException(
                $"The test database name must contain 'Test' (got '{database}'). These tests change data.");
    }

    protected override string EnvironmentName => "Testing";
    protected override string ConnectionString => _connectionString;
}

/// <summary>Database tests share one API host and run one at a time.</summary>
[CollectionDefinition(Name)]
public sealed class DatabaseCollection : ICollectionFixture<DatabaseApiFactory>
{
    public const string Name = "Database";
}
