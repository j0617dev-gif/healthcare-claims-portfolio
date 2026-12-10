using HealthcareClaims.Api.Data;
using Microsoft.AspNetCore.OpenApi;
using Microsoft.Extensions.Diagnostics.HealthChecks;
using Microsoft.OpenApi;

namespace HealthcareClaims.Api.Infrastructure;

/// <summary>Title, description and the bearer-token scheme, so Swagger UI shows an Authorize button.</summary>
public sealed class OpenApiDocumentSetup : IOpenApiDocumentTransformer
{
    public Task TransformAsync(OpenApiDocument document, OpenApiDocumentTransformerContext context, CancellationToken cancellationToken)
    {
        document.Info = new OpenApiInfo
        {
            Title = "Healthcare Claims API",
            Version = "v1",
            Description = "Portfolio demonstration with synthetic data. Claims, payments, denial work queue, " +
                          "revenue cycle reports and SSIS import history, served from SQL Server stored procedures.",
        };

        document.Components ??= new OpenApiComponents();
        document.Components.SecuritySchemes ??= new Dictionary<string, IOpenApiSecurityScheme>();
        document.Components.SecuritySchemes["Bearer"] = new OpenApiSecurityScheme
        {
            Type = SecuritySchemeType.Http,
            Scheme = "bearer",
            BearerFormat = "JWT",
            Description = "Access token. In Development, get one from POST /api/demo-auth/token.",
        };
        document.Security ??= [];
        document.Security.Add(new OpenApiSecurityRequirement
        {
            [new OpenApiSecuritySchemeReference("Bearer", document)] = [],
        });
        return Task.CompletedTask;
    }
}

/// <summary>/health: the API is up and can run a query against the database.</summary>
public sealed class DatabaseHealthCheck(SqlConnectionFactory connections) : IHealthCheck
{
    public async Task<HealthCheckResult> CheckHealthAsync(HealthCheckContext context, CancellationToken cancellationToken = default)
    {
        try
        {
            await using var connection = connections.Create();
            await connection.OpenAsync(cancellationToken);
            await using var command = connection.CreateCommand();
            command.CommandText = "SELECT 1;";
            await command.ExecuteScalarAsync(cancellationToken);
            return HealthCheckResult.Healthy();
        }
        catch (Exception ex)
        {
            // The exception is logged by the health check service; the response only says Unhealthy.
            return HealthCheckResult.Unhealthy("Database is not reachable.", ex);
        }
    }
}
