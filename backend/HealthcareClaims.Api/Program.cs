using Dapper;
using HealthcareClaims.Api.Data;
using HealthcareClaims.Api.Infrastructure;
using HealthcareClaims.Api.Security;

var builder = WebApplication.CreateBuilder(args);

// ---- Data access: Dapper over stored procedures ----------------------------
SqlMapper.AddTypeHandler(new DateOnlyTypeHandler());
builder.Services.AddSingleton<SqlConnectionFactory>();
builder.Services.AddScoped<ClaimsRepository>();
builder.Services.AddScoped<ReportingRepository>();

// ---- Security ---------------------------------------------------------------
builder.AddClaimsAuthentication();

var allowedOrigins = builder.Configuration.GetSection("Cors:AllowedOrigins").Get<string[]>() ?? [];
builder.Services.AddCors(options => options.AddDefaultPolicy(policy => policy
    .WithOrigins(allowedOrigins)
    .WithHeaders("Authorization", "Content-Type")
    .WithMethods("GET", "POST", "PUT")));

// ---- Errors: RFC 9457 problem details for every error response --------------
builder.Services.AddProblemDetails();
builder.Services.AddExceptionHandler<SqlErrorHandler>();

// ---- API, OpenAPI document and health check --------------------------------
builder.Services.AddControllers()
    .AddJsonOptions(options => options.JsonSerializerOptions.Converters.Add(new UtcDateTimeConverter()));
builder.Services.AddOpenApi(options => options.AddDocumentTransformer<OpenApiDocumentSetup>());
builder.Services.AddHealthChecks().AddCheck<DatabaseHealthCheck>("database");

var app = builder.Build();

app.UseExceptionHandler();
app.UseStatusCodePages();      // empty 401/403/404 responses get a problem details body too

if (app.Environment.IsDevelopment())
{
    app.MapOpenApi().AllowAnonymous();                   // /openapi/v1.json
    app.UseSwaggerUI(options =>                          // /swagger
    {
        options.SwaggerEndpoint("/openapi/v1.json", "Healthcare Claims API v1");
        options.DocumentTitle = "Healthcare Claims API";
    });
}
else
{
    app.UseHsts();
}

app.UseHttpsRedirection();
app.UseCors();
app.UseAuthentication();
app.UseAuthorization();

app.MapControllers();
app.MapHealthChecks("/health").AllowAnonymous();

app.Run();

/// <summary>Visible to the integration tests (WebApplicationFactory).</summary>
public partial class Program;
