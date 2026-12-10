// Renders each SSRS report in reporting/ with the ReportViewer LocalReport engine.
//
// SSRS would run the report's datasets itself. LocalReport cannot, so this tool
// does what the report server would do: it reads the <DataSet> definitions from
// the .rdl, evaluates the query parameter expressions, runs the stored
// procedures, and hands the results to LocalReport. Only the expression forms
// the reports use are supported; anything else fails loudly instead of guessing.
//
// Usage:
//   ReportRenderCheck --reports <folder> --output <folder> [--server localhost] [--database HealthcareClaims]
using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
using System.Xml.Linq;
using Microsoft.Reporting.WinForms;

internal static class Program
{
    private static readonly XNamespace Rdl = "http://schemas.microsoft.com/sqlserver/reporting/2016/01/reportdefinition";

    // Parameter values used for the check. "*" means every value of the parameter's
    // available-values dataset (the report's own default for the payer list).
    private static readonly Dictionary<string, Dictionary<string, string>> TestParameters =
        new Dictionary<string, Dictionary<string, string>>(StringComparer.OrdinalIgnoreCase)
        {
            ["ClaimAging"] = new Dictionary<string, string>
            {
                ["AsOfDate"] = "2026-11-30", ["AgingBasis"] = "Submitted", ["PayerIds"] = "*",
            },
            ["MonthlyRevenue"] = new Dictionary<string, string>
            {
                ["FromMonth"] = "2025-12-01", ["ToMonth"] = "2026-11-01", ["PayerIds"] = "*",
            },
            ["DenialAnalysis"] = new Dictionary<string, string>
            {
                // Expanded, so the drill-down rows are rendered (and their expressions evaluated).
                ["FromDate"] = "2026-01-01", ["ToDate"] = "2026-11-30", ["PayerIds"] = "*", ["ExpandReasons"] = "True",
            },
        };

    private static int Main(string[] args)
    {
        var options = ParseArguments(args);
        string reportsFolder = Path.GetFullPath(options["reports"]);
        string outputFolder = Path.GetFullPath(options["output"]);
        string connectionString = $"Server={options["server"]};Database={options["database"]};Integrated Security=SSPI;Application Name=ReportRenderCheck";
        Directory.CreateDirectory(outputFolder);

        int failures = 0;
        foreach (string path in Directory.GetFiles(reportsFolder, "*.rdl").OrderBy(p => p))
        {
            string name = Path.GetFileNameWithoutExtension(path);
            try
            {
                RenderReport(path, name, connectionString, outputFolder);
            }
            catch (Exception ex)
            {
                failures++;
                Console.WriteLine($"FAIL {name}");
                for (Exception e = ex; e != null; e = e.InnerException)
                    Console.WriteLine("     " + e.Message);
            }
        }

        Console.WriteLine(failures == 0 ? "All reports rendered." : $"{failures} report(s) failed.");
        return failures == 0 ? 0 : 1;
    }

    private static void RenderReport(string path, string name, string connectionString, string outputFolder)
    {
        if (!TestParameters.TryGetValue(name, out var testValues))
            throw new InvalidOperationException($"No test parameters defined for {name}.");

        XDocument definition = XDocument.Load(path);
        var dataSets = definition.Root.Element(Rdl + "DataSets").Elements(Rdl + "DataSet").ToList();
        var results = new Dictionary<string, DataTable>();

        // 1. Datasets without query parameters first (they feed parameter lists).
        foreach (XElement dataSet in dataSets.Where(d => !QueryParameters(d).Any()))
            results[(string)dataSet.Attribute("Name")] = Execute(dataSet, new Dictionary<string, object>(), connectionString);

        // 2. Parameter values: test values, "*" = all values of the parameter's available-values dataset.
        var parameterValues = new Dictionary<string, string[]>(StringComparer.OrdinalIgnoreCase);
        foreach (XElement parameter in definition.Root.Element(Rdl + "ReportParameters").Elements(Rdl + "ReportParameter"))
        {
            string parameterName = (string)parameter.Attribute("Name");
            if (!testValues.TryGetValue(parameterName, out string value))
                throw new InvalidOperationException($"No test value for parameter {parameterName}.");
            if (value == "*")
            {
                XElement reference = parameter.Element(Rdl + "ValidValues")?.Element(Rdl + "DataSetReference")
                    ?? throw new InvalidOperationException($"{parameterName}: '*' needs a dataset of valid values.");
                DataTable table = results[(string)reference.Element(Rdl + "DataSetName")];
                string field = (string)reference.Element(Rdl + "ValueField");
                parameterValues[parameterName] = table.Rows.Cast<DataRow>().Select(r => Convert.ToString(r[field])).ToArray();
            }
            else
            {
                parameterValues[parameterName] = new[] { value };
            }
        }

        // 3. The remaining datasets, with their query parameter expressions evaluated.
        foreach (XElement dataSet in dataSets.Where(d => QueryParameters(d).Any()))
        {
            var sqlParameters = QueryParameters(dataSet).ToDictionary(
                p => (string)p.Attribute("Name"),
                p => EvaluateQueryParameter((string)p.Element(Rdl + "Value"), parameterValues));
            results[(string)dataSet.Attribute("Name")] = Execute(dataSet, sqlParameters, connectionString);
        }

        // 4. Render with the same definition file.
        var report = new LocalReport();
        using (var reader = new StreamReader(path))
            report.LoadReportDefinition(reader);
        foreach (var result in results)
            report.DataSources.Add(new ReportDataSource(result.Key, result.Value));
        report.SetParameters(parameterValues.Select(p => new ReportParameter(p.Key, p.Value)));

        var rowCounts = string.Join(", ", results.Select(r => $"{r.Key}={r.Value.Rows.Count}"));
        // Note: these PDFs are untagged. ReportViewer 150's PDF renderer ignored the
        // AccessiblePDF device setting when it was tried; see docs/REPORTING.md.
        byte[] pdf = Save(report, "PDF", null, Path.Combine(outputFolder, name + ".pdf"));
        int pdfPages = CountPdfPages(pdf);
        Save(report, "EXCELOPENXML", null, Path.Combine(outputFolder, name + ".xlsx"));
        int imagePages = SavePngPages(report, name, outputFolder);
        Console.WriteLine($"PASS {name} ({rowCounts}; {pdfPages} PDF page(s), {imagePages} PNG page(s))");
    }

    private static IEnumerable<XElement> QueryParameters(XElement dataSet) =>
        dataSet.Element(Rdl + "Query").Element(Rdl + "QueryParameters")?.Elements(Rdl + "QueryParameter")
        ?? Enumerable.Empty<XElement>();

    // Supports: literal text, =Parameters!X.Value, =Join(Parameters!X.Value, ",")
    private static object EvaluateQueryParameter(string expression, Dictionary<string, string[]> parameters)
    {
        if (!expression.StartsWith("="))
            return expression;

        Match single = Regex.Match(expression, @"^=Parameters!(\w+)\.Value$");
        if (single.Success)
        {
            string[] values = parameters[single.Groups[1].Value];
            if (values.Length != 1) throw new InvalidOperationException($"{expression} is multi-value; use Join().");
            return values[0];
        }

        Match join = Regex.Match(expression, @"^=Join\(Parameters!(\w+)\.Value,\s*""([^""]*)""\)$");
        if (join.Success)
            return string.Join(join.Groups[2].Value, parameters[join.Groups[1].Value]);

        throw new NotSupportedException($"Query parameter expression not supported by this check: {expression}");
    }

    private static DataTable Execute(XElement dataSet, Dictionary<string, object> parameters, string connectionString)
    {
        XElement query = dataSet.Element(Rdl + "Query");
        if ((string)query.Element(Rdl + "CommandType") != "StoredProcedure")
            throw new NotSupportedException($"Dataset {(string)dataSet.Attribute("Name")}: only stored procedures are used.");

        using (var connection = new SqlConnection(connectionString))
        using (var command = new SqlCommand((string)query.Element(Rdl + "CommandText"), connection))
        {
            command.CommandType = CommandType.StoredProcedure;
            foreach (var parameter in parameters)
                command.Parameters.AddWithValue(parameter.Key, parameter.Value ?? DBNull.Value);
            var table = new DataTable();
            connection.Open();
            using (var reader = command.ExecuteReader())
                table.Load(reader);

            // Every field the report expects must be in the result set.
            foreach (XElement field in dataSet.Element(Rdl + "Fields").Elements(Rdl + "Field"))
            {
                string column = (string)field.Element(Rdl + "DataField");
                if (!table.Columns.Contains(column))
                    throw new InvalidOperationException($"Dataset {(string)dataSet.Attribute("Name")}: column {column} not returned by the procedure.");
            }
            return table;
        }
    }

    private static byte[] Save(LocalReport report, string format, string deviceInfo, string path)
    {
        byte[] bytes = report.Render(format, deviceInfo, out _, out _, out _, out _, out Warning[] warnings);
        foreach (Warning warning in warnings)
            Console.WriteLine($"     {format} warning [{warning.Severity}] {warning.Code}: {warning.Message}");
        File.WriteAllBytes(path, bytes);
        return bytes;
    }

    // One PNG per page, for looking at the layout: Name.png, Name-p2.png, ...
    // The image renderer measures text with GDI, so its page count can differ from
    // the PDF's by a page; it is rendered until it runs out of pages.
    private static int SavePngPages(LocalReport report, string name, string outputFolder)
    {
        foreach (string old in Directory.GetFiles(outputFolder, name + "*.png"))
            File.Delete(old);

        byte[] previous = null;
        int page = 1;
        for (; page <= 100; page++)
        {
            string deviceInfo = "<DeviceInfo><OutputFormat>PNG</OutputFormat><DpiX>120</DpiX><DpiY>120</DpiY>"
                              + $"<StartPage>{page}</StartPage><EndPage>{page}</EndPage></DeviceInfo>";
            byte[] png = report.Render("IMAGE", deviceInfo, out _, out _, out _, out _, out _);
            if (png.Length == 0 || (previous != null && png.SequenceEqual(previous)))
                break;
            File.WriteAllBytes(Path.Combine(outputFolder, page == 1 ? name + ".png" : $"{name}-p{page}.png"), png);
            previous = png;
        }
        return page - 1;
    }

    // LocalReport.GetTotalPages() only works for interactive rendering, so count the
    // page objects in the PDF instead ("/Type /Page", not "/Type /Pages").
    private static int CountPdfPages(byte[] pdf)
    {
        string text = System.Text.Encoding.GetEncoding("ISO-8859-1").GetString(pdf);
        return Regex.Matches(text, @"/Type\s*/Page(?![a-zA-Z])").Count;
    }

    private static Dictionary<string, string> ParseArguments(string[] args)
    {
        var options = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
        {
            ["server"] = "localhost",
            ["database"] = "HealthcareClaims",
        };
        for (int i = 0; i + 1 < args.Length; i += 2)
            options[args[i].TrimStart('-')] = args[i + 1];
        foreach (string required in new[] { "reports", "output" })
            if (!options.ContainsKey(required))
                throw new ArgumentException($"--{required} is required.");
        return options;
    }
}
