using System.ComponentModel.DataAnnotations;
using HealthcareClaims.Api.Data;
using HealthcareClaims.Api.Models;
using HealthcareClaims.Api.Security;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace HealthcareClaims.Api.Controllers;

/// <summary>Lookup lists, patient search and SSIS import history.</summary>
[ApiController]
[Route("api")]
[Authorize(Policy = Policies.CanRead)]
public sealed class ReferenceController(ReportingRepository reporting) : ControllerBase
{
    /// <summary>Payers, providers, claim statuses, adjustment reason codes and the status changes allowed by hand, for drop-down lists.</summary>
    [HttpGet("lookups")]
    public async Task<Lookups> GetLookups(CancellationToken cancellationToken) =>
        await reporting.GetLookupsAsync(cancellationToken);

    /// <summary>Finds patients by MRN or the start of the last name ("Last, First" also works).</summary>
    [HttpGet("patients")]
    [ProducesResponseType<IReadOnlyList<PatientMatch>>(StatusCodes.Status200OK)]
    [ProducesResponseType<ProblemDetails>(StatusCodes.Status400BadRequest)]
    public async Task<IReadOnlyList<PatientMatch>> SearchPatients(
        [FromQuery, Required, StringLength(100, MinimumLength = 2)] string search,
        [FromQuery, Range(1, 50)] int maxRows = 20,
        CancellationToken cancellationToken = default) =>
        await reporting.SearchPatientsAsync(search, maxRows, cancellationToken);

    /// <summary>SSIS import runs, newest first.</summary>
    [HttpGet("imports")]
    [ProducesResponseType<PagedResult<ImportRun>>(StatusCodes.Status200OK)]
    public async Task<PagedResult<ImportRun>> SearchImports(
        [FromQuery, StringLength(50)] string? package,
        [FromQuery, StringLength(20)] string? status,
        [FromQuery, Range(1, 100_000)] int page = 1,
        [FromQuery, Range(1, 100)] int pageSize = 25,
        CancellationToken cancellationToken = default) =>
        await reporting.SearchImportsAsync(package, status, page, pageSize, cancellationToken);

    /// <summary>One import run with its error counts by code and a page of rejected rows.</summary>
    [HttpGet("imports/{importLogId:int}")]
    [ProducesResponseType<ImportRunDetail>(StatusCodes.Status200OK)]
    [ProducesResponseType<ProblemDetails>(StatusCodes.Status404NotFound)]
    public async Task<ActionResult<ImportRunDetail>> GetImport(
        int importLogId,
        [FromQuery, Range(1, 100_000)] int page = 1,
        [FromQuery, Range(1, 200)] int pageSize = 50,
        CancellationToken cancellationToken = default)
    {
        var run = await reporting.GetImportAsync(importLogId, page, pageSize, cancellationToken);
        return run is null ? NotFound() : run;
    }
}
