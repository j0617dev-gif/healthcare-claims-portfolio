using Microsoft.AspNetCore.Diagnostics;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Data.SqlClient;

namespace HealthcareClaims.Api.Infrastructure;

/// <summary>
/// Turns errors raised by the stored procedures into RFC 9457 problem responses.
///
/// The procedures use THROW with three error numbers whose messages are written
/// for end users, so those messages are passed through:
///   50400 -> 400 Bad Request   (invalid input)
///   50404 -> 404 Not Found
///   50409 -> 409 Conflict      (concurrency, duplicate payment, invalid state)
/// Any other database error is logged and reported as a plain 500, without SQL
/// details, so internals never reach the client.
/// </summary>
public sealed class SqlErrorHandler(IProblemDetailsService problemDetails, ILogger<SqlErrorHandler> logger) : IExceptionHandler
{
    public async ValueTask<bool> TryHandleAsync(HttpContext httpContext, Exception exception, CancellationToken cancellationToken)
    {
        if (exception is not SqlException sqlException)
            return false;

        var (status, title) = Map(sqlException.Number);
        string? detail = status == StatusCodes.Status500InternalServerError ? null : sqlException.Message;

        if (status == StatusCodes.Status500InternalServerError)
            logger.LogError(sqlException, "Database error {Number}", sqlException.Number);
        else
            logger.LogInformation("Request refused by the database: {Number} {Message}", sqlException.Number, sqlException.Message);

        httpContext.Response.StatusCode = status;
        return await problemDetails.TryWriteAsync(new ProblemDetailsContext
        {
            HttpContext = httpContext,
            Exception = exception,
            ProblemDetails = new ProblemDetails { Status = status, Title = title, Detail = detail },
        });
    }

    public static (int Status, string Title) Map(int sqlErrorNumber) => sqlErrorNumber switch
    {
        50400 => (StatusCodes.Status400BadRequest, "The request is not valid."),
        50404 => (StatusCodes.Status404NotFound, "Not found."),
        50409 => (StatusCodes.Status409Conflict, "The request conflicts with the current data."),
        _ => (StatusCodes.Status500InternalServerError, "An unexpected error occurred."),
    };
}
