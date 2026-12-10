using System.Net;
using System.Net.Http.Json;
using Microsoft.AspNetCore.Mvc;

namespace HealthcareClaims.Api.Tests.Infrastructure;

/// <summary>Small helpers that put the response body in the failure message.</summary>
public static class HttpAssert
{
    public static async Task<T> OkJson<T>(HttpResponseMessage response)
    {
        await Status(HttpStatusCode.OK, response);
        return (await response.Content.ReadFromJsonAsync<T>())!;
    }

    public static async Task Status(HttpStatusCode expected, HttpResponseMessage response)
    {
        if (response.StatusCode != expected)
        {
            var body = await response.Content.ReadAsStringAsync();
            Assert.Fail($"Expected {(int)expected} {expected}, got {(int)response.StatusCode} {response.StatusCode}. Body: {body}");
        }
    }

    /// <summary>Checks the status and that the body is an RFC 9457 problem details document.</summary>
    public static async Task<ProblemDetails> Problem(HttpStatusCode expected, HttpResponseMessage response)
    {
        await Status(expected, response);
        Assert.Equal("application/problem+json", response.Content.Headers.ContentType?.MediaType);
        var problem = (await response.Content.ReadFromJsonAsync<ProblemDetails>())!;
        Assert.Equal((int)expected, problem.Status);
        return problem;
    }

    public static async Task<ValidationProblemDetails> ValidationProblem(HttpResponseMessage response)
    {
        await Status(HttpStatusCode.BadRequest, response);
        Assert.Equal("application/problem+json", response.Content.Headers.ContentType?.MediaType);
        return (await response.Content.ReadFromJsonAsync<ValidationProblemDetails>())!;
    }
}
