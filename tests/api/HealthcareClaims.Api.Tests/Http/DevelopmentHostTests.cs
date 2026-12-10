using System.Net;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Text.Json;
using HealthcareClaims.Api.Controllers;
using HealthcareClaims.Api.Security;
using HealthcareClaims.Api.Tests.Infrastructure;

namespace HealthcareClaims.Api.Tests.Http;

/// <summary>The Development-only pieces: demo sign-in, the OpenAPI document and Swagger UI.</summary>
public sealed class DevelopmentHostTests(DevelopmentApiFactory factory) : IClassFixture<DevelopmentApiFactory>
{
    [Fact]
    public async Task Demo_token_signs_in_with_the_chosen_role()
    {
        var client = factory.CreateClient();
        var response = await client.PostAsJsonAsync("/api/demo-auth/token", new { userName = "pat", role = Roles.Viewer });
        var token = await HttpAssert.OkJson<DemoAuthController.DemoTokenResponse>(response);
        Assert.Equal("demo:pat", token.UserName);
        Assert.Equal(Roles.Viewer, token.Role);

        client.DefaultRequestHeaders.Authorization = new AuthenticationHeaderValue("Bearer", token.AccessToken);

        // Authenticated as a viewer: reading gets as far as request validation (400,
        // no database needed), writing is forbidden.
        await HttpAssert.ValidationProblem(await client.GetAsync("/api/claims?pageSize=0"));
        await HttpAssert.Status(HttpStatusCode.Forbidden, await client.PostAsJsonAsync("/api/claims", new { }));
    }

    [Theory]
    [InlineData("pat", "Administrator", "Role")]
    [InlineData("<script>", "ClaimsViewer", "UserName")]
    [InlineData("p", "ClaimsViewer", "UserName")]
    public async Task Demo_token_refuses_unknown_roles_and_odd_user_names(string userName, string role, string field)
    {
        var response = await factory.CreateClient().PostAsJsonAsync("/api/demo-auth/token", new { userName, role });
        var problem = await HttpAssert.ValidationProblem(response);
        Assert.Contains(field, problem.Errors.Keys);
    }

    [Fact]
    public async Task OpenApi_document_lists_the_endpoints_and_the_bearer_scheme()
    {
        var response = await factory.CreateClient().GetAsync("/openapi/v1.json");
        await HttpAssert.Status(HttpStatusCode.OK, response);

        using var document = JsonDocument.Parse(await response.Content.ReadAsStringAsync());
        var root = document.RootElement;
        Assert.Equal("Healthcare Claims API", root.GetProperty("info").GetProperty("title").GetString());

        var paths = root.GetProperty("paths").EnumerateObject().Select(p => p.Name).ToList();
        Assert.Contains("/api/claims", paths);
        Assert.Contains("/api/claims/{claimId}/payments", paths);
        Assert.Contains("/api/reports/denials", paths);

        var scheme = root.GetProperty("components").GetProperty("securitySchemes").GetProperty("Bearer");
        Assert.Equal("bearer", scheme.GetProperty("scheme").GetString());

        // XML doc comments become operation summaries.
        var search = root.GetProperty("paths").GetProperty("/api/claims").GetProperty("get");
        Assert.StartsWith("Searches claims", search.GetProperty("summary").GetString());
    }

    [Fact]
    public async Task Swagger_UI_is_served()
    {
        var response = await factory.CreateClient().GetAsync("/swagger/index.html");
        await HttpAssert.Status(HttpStatusCode.OK, response);
        Assert.Equal("text/html", response.Content.Headers.ContentType?.MediaType);
    }

    [Fact]
    public async Task Cors_allows_the_local_web_app_only()
    {
        var client = factory.CreateClient();

        using var allowed = new HttpRequestMessage(HttpMethod.Options, "/api/claims");
        allowed.Headers.Add("Origin", "http://localhost:4200");
        allowed.Headers.Add("Access-Control-Request-Method", "GET");
        allowed.Headers.Add("Access-Control-Request-Headers", "authorization");
        var allowedResponse = await client.SendAsync(allowed);
        Assert.Equal("http://localhost:4200", allowedResponse.Headers.GetValues("Access-Control-Allow-Origin").Single());

        using var other = new HttpRequestMessage(HttpMethod.Options, "/api/claims");
        other.Headers.Add("Origin", "https://example.org");
        other.Headers.Add("Access-Control-Request-Method", "GET");
        var otherResponse = await client.SendAsync(other);
        Assert.False(otherResponse.Headers.Contains("Access-Control-Allow-Origin"));
    }
}
