// -----------------------------------------------------------------------------
// SsisPackageBuilder.cs
//
// Builds the two import packages (ImportClaims.dtsx, ImportPayments.dtsx) with
// Microsoft's SSIS object model (Microsoft.SqlServer.ManagedDTS and
// DTSPipelineWrap) instead of the Visual Studio designer. The SSIS runtime
// writes the .dtsx XML itself, and the build script validates the result.
//
// Compiled by Build-SsisPackages.ps1 with Windows PowerShell's Add-Type, which
// uses the .NET Framework C# 5 compiler, so this file avoids newer syntax
// (no string interpolation, no "?.", no expression-bodied members).
//
// Package layout (both packages):
//
//   [Start import log] --(IsAlreadyLoaded == FALSE)--> [Stage rows]
//        --> [Validate staged rows] --> [Load valid rows]
//   OnError handler: [Mark import run failed]
//
//   Data flow "Stage rows":
//     Read file --> Clean values --> Check required fields --> Lookup 1..n --> Write staging rows
//        |                              | missing                  | no match
//        +-- unreadable rows            +--> Tag ... ---------------+--> Collect rejected rows
//                                                                        --> Add run details --> Write import errors
// -----------------------------------------------------------------------------
using System;
using System.Collections.Generic;
using System.Text;
using System.Text.RegularExpressions;
using Microsoft.SqlServer.Dts.Runtime;
using Microsoft.SqlServer.Dts.Pipeline.Wrapper;
using Microsoft.SqlServer.Dts.Tasks.ExecuteSQLTask;
using Wrapper = Microsoft.SqlServer.Dts.Runtime.Wrapper;

namespace HealthcareClaims.Etl
{
    /// <summary>One existence check in the data flow (full-cache Lookup).</summary>
    public sealed class LookupSpec
    {
        public string Name;            // component name, e.g. "Payer exists"
        public string KeyColumn;       // file column, e.g. "PayerCode"
        public string ReferenceQuery;  // must return one nvarchar(50) column named like KeyColumn
        public string ErrorCode;       // same code the T-SQL validation uses, e.g. "UNKNOWN_PAYER"
        public string ErrorMessage;
    }

    /// <summary>Everything that differs between the claims and the payments package.</summary>
    public sealed class ImportPackageSpec
    {
        public string PackageName;            // ImportClaims | ImportPayments (also the dbo.ImportLogs.PackageName)
        public string Description;
        public string FileConnectionName;     // e.g. ClaimsFile
        public string DefaultSourceFilePath;  // saved in the package; override with DTExec /Set
        public string BuildSourceFilePath;    // sample file used to validate the package during the build
        public string[] Columns;              // file columns in order; staging columns have the same names
        public string[] RequiredColumns;
        public string[] UpperCaseColumns;     // lookup keys: Lookups compare case-sensitively, SQL Server does not
        public string RecordKeyColumn;        // ClaimNumber or PaymentReference, stored in ImportErrors.RecordKey
        public LookupSpec[] Lookups;
        public string StagingTable;           // e.g. [stg].[ClaimLines]
        public string ValidateProcedure;      // e.g. dbo.usp_Import_ValidateClaims
        public string LoadProcedure;          // e.g. dbo.usp_Import_LoadClaims
    }

    /// <summary>Collects validation messages so the build script can print them.</summary>
    public sealed class CollectingEvents : DefaultEvents
    {
        public readonly List<string> Errors = new List<string>();
        public readonly List<string> Warnings = new List<string>();

        public override bool OnError(DtsObject source, int errorCode, string subComponent, string description,
                                     string helpFile, int helpContext, string idofInterfaceWithError)
        {
            Errors.Add(subComponent + ": " + description);
            return false;
        }

        public override void OnWarning(DtsObject source, int warningCode, string subComponent, string description,
                                       string helpFile, int helpContext, string idofInterfaceWithError)
        {
            Warnings.Add(subComponent + ": " + description);
        }
    }

    public static class SsisPackageBuilder
    {
        public const string DatabaseConnectionName = "HealthcareClaims";

        // Parameter type codes the Execute SQL Task uses for OLE DB connections
        // (the same values the designer writes into the package).
        private const int OleDbLong = 3;
        private const int OleDbBoolean = 11;
        private const int OleDbNVarChar = 130;

        private const int FieldWidth = 50;        // every file column is read as text, up to 50 characters
        private const int AnsiCodePage = 1252;    // matches the database collation SQL_Latin1_General_CP1_CI_AS

        private static Dictionary<string, string> componentClassIds;

        /// <summary>
        /// Builds one package, validates it against the database and the sample file,
        /// and saves it. Returns the validation messages; the build fails when there are errors.
        /// </summary>
        public static CollectingEvents Build(ImportPackageSpec spec, string serverName, string databaseName, string outputPath)
        {
            Application app = new Application();
            LoadComponentClassIds(app);

            Package package = new Package();
            package.Name = spec.PackageName;
            package.Description = spec.Description;
            // Never store passwords in the package. The default connection uses Windows authentication.
            package.ProtectionLevel = DTSProtectionLevel.DontSaveSensitive;
            // Keep personal machine and account names out of a public repository.
            package.CreatorName = "Build-SsisPackages.ps1";
            package.CreatorComputerName = "build";

            AddVariable(package, "SourceFilePath", spec.BuildSourceFilePath, "Full path of the file to import. Set with DTExec /Set.");
            AddVariable(package, "ForceReload", false, "True processes a file that was already loaded. Existing rows are still skipped.");
            AddVariable(package, "ServerName", serverName, "SQL Server instance of the HealthcareClaims database.");
            AddVariable(package, "DatabaseName", databaseName, "Database name.");
            AddVariable(package, "ImportLogId", 0, "Set by 'Start import log'; written to every staged and rejected row.");
            AddVariable(package, "IsAlreadyLoaded", false, "Set by 'Start import log'; true stops the package after logging a Skipped run.");

            ConnectionManager database = AddDatabaseConnection(package, serverName, databaseName);
            ConnectionManager file = AddFileConnection(package, spec);

            // ---- Control flow ------------------------------------------------------------
            TaskHost start = AddSqlTask(package.Executables, "Start import log",
                "Logs the run in dbo.ImportLogs, stops if the file was already loaded, and clears staging.",
                database,
                "SET NOCOUNT ON;\r\n" +
                "DECLARE @SourceFilePath nvarchar(500) = ?,\r\n" +
                "        @ExecutionId uniqueidentifier = TRY_CONVERT(uniqueidentifier, ?),\r\n" +
                "        @ForceReload bit = ?,\r\n" +
                "        @ImportLogId int,\r\n" +
                "        @IsAlreadyLoaded bit;\r\n" +
                "EXEC dbo.usp_ImportLog_Start\r\n" +
                "     @PackageName     = '" + spec.PackageName + "',\r\n" +
                "     @SourceFilePath  = @SourceFilePath,\r\n" +
                "     @ExecutionId     = @ExecutionId,\r\n" +
                "     @ForceReload     = @ForceReload,\r\n" +
                "     @ImportLogId     = @ImportLogId OUTPUT,\r\n" +
                "     @IsAlreadyLoaded = @IsAlreadyLoaded OUTPUT;\r\n" +
                "SELECT @ImportLogId AS ImportLogId, @IsAlreadyLoaded AS IsAlreadyLoaded;",
                ResultSetType.ResultSetType_SingleRow);
            AddParameter(start, 0, "User::SourceFilePath", OleDbNVarChar, 500);
            AddParameter(start, 1, "System::ExecutionInstanceGUID", OleDbNVarChar, 50);
            AddParameter(start, 2, "User::ForceReload", OleDbBoolean, -1);
            AddResult(start, "ImportLogId", "User::ImportLogId");
            AddResult(start, "IsAlreadyLoaded", "User::IsAlreadyLoaded");

            TaskHost dataFlow = (TaskHost)package.Executables.Add("STOCK:PipelineTask");
            dataFlow.Name = "Stage rows";
            dataFlow.Description = "Reads the file, checks required fields and reference data, writes good rows to staging and rejected rows to dbo.ImportErrors.";
            BuildDataFlow((MainPipe)dataFlow.InnerObject, spec, database, file);

            TaskHost validate = AddSqlTask(package.Executables, "Validate staged rows",
                "Set-based validation in T-SQL; marks each staged row Valid, Rejected or Skipped.",
                database, "EXEC " + spec.ValidateProcedure + " @ImportLogId = ?;", ResultSetType.ResultSetType_None);
            AddParameter(validate, 0, "User::ImportLogId", OleDbLong, -1);

            TaskHost load = AddSqlTask(package.Executables, "Load valid rows",
                "Inserts the valid rows in one transaction and completes the import log.",
                database, "EXEC " + spec.LoadProcedure + " @ImportLogId = ?;", ResultSetType.ResultSetType_None);
            AddParameter(load, 0, "User::ImportLogId", OleDbLong, -1);

            PrecedenceConstraint notLoaded = package.PrecedenceConstraints.Add(start, dataFlow);
            notLoaded.EvalOp = DTSPrecedenceEvalOp.ExpressionAndConstraint;
            notLoaded.Value = DTSExecResult.Success;
            notLoaded.Expression = "@[User::IsAlreadyLoaded] == FALSE";
            notLoaded.Name = "File not loaded before";

            package.PrecedenceConstraints.Add(dataFlow, validate).Value = DTSExecResult.Success;
            package.PrecedenceConstraints.Add(validate, load).Value = DTSExecResult.Success;

            // ---- OnError: mark the run Failed (the procedure only updates a Running row) ----
            DtsEventHandler onError = (DtsEventHandler)package.EventHandlers.Add("OnError");
            TaskHost fail = AddSqlTask(onError.Executables, "Mark import run failed",
                "Records the first error message in dbo.ImportLogs.",
                database,
                "DECLARE @ImportLogId int = ?, @ErrorMessage nvarchar(2000) = ?;\r\n" +
                "IF @ImportLogId > 0\r\n" +
                "    EXEC dbo.usp_ImportLog_Fail @ImportLogId = @ImportLogId, @ErrorMessage = @ErrorMessage;",
                ResultSetType.ResultSetType_None);
            AddParameter(fail, 0, "User::ImportLogId", OleDbLong, -1);
            AddParameter(fail, 1, "System::ErrorDescription", OleDbNVarChar, 2000);

            // ---- Validate against the real database and the sample file, then save ----
            CollectingEvents events = new CollectingEvents();
            package.Validate(package.Connections, package.Variables, events, null);

            // Saved defaults: a neutral inbound path, and the data flow validates just before
            // it runs (its file path comes from a variable that DTExec sets at run time).
            package.Variables["User::SourceFilePath"].Value = spec.DefaultSourceFilePath;
            file.ConnectionString = spec.DefaultSourceFilePath;
            file.DelayValidation = true;
            dataFlow.DelayValidation = true;

            if (events.Errors.Count == 0)
                app.SaveToXml(outputPath, package, null);
            return events;
        }

        // =====================================================================
        // Data flow
        // =====================================================================
        private static void BuildDataFlow(MainPipe pipe, ImportPackageSpec spec, ConnectionManager database, ConnectionManager file)
        {
            List<IDTSOutput100> rejectedBranches = new List<IDTSOutput100>();

            // 1. Read the file. Every column is text (DT_STR 50): type checks happen in T-SQL,
            //    where a bad value becomes a logged error instead of a failed load.
            CManagedComponentWrapper sourceDesign;
            IDTSComponentMetaData100 source = AddComponent(pipe, "Flat File Source", "Read file",
                "Every column is read as text; rows that cannot be read go to the error output.", out sourceDesign);
            source.RuntimeConnectionCollection[0].ConnectionManager = DtsConvert.GetExtendedInterface(file);
            source.RuntimeConnectionCollection[0].ConnectionManagerID = file.ID;
            sourceDesign.AcquireConnections(null);
            sourceDesign.ReinitializeMetaData();
            sourceDesign.ReleaseConnections();

            IDTSOutput100 sourceOutput = GetOutput(source, false);
            foreach (IDTSOutputColumn100 column in sourceOutput.OutputColumnCollection)
            {
                column.ErrorRowDisposition = DTSRowDisposition.RD_RedirectRow;
                column.TruncationRowDisposition = DTSRowDisposition.RD_RedirectRow;
            }

            // 1a. Unreadable rows (value longer than 50 characters, extra delimiters).
            CManagedComponentWrapper unreadableDesign;
            IDTSComponentMetaData100 unreadable = AddComponent(pipe, "Derived Column", "Tag unreadable rows",
                "Rows the Flat File Source could not parse.", out unreadableDesign);
            Connect(pipe, GetOutput(source, true), unreadable.InputCollection[0]);
            // RecordKey = first field of the raw line (ClaimNumber / PaymentReference), so the T-SQL
            // all-or-nothing rule can still reject the other lines of a claim with an unreadable line.
            string rawLine = "(DT_WSTR,1000)(DT_STR,1000,1252)[" + FindRawLineColumn(GetOutput(source, true)) + "]";
            string firstComma = "FINDSTRING(" + rawLine + ", \",\", 1)";
            string firstField = "UPPER(TRIM(REPLACE(SUBSTRING(" + rawLine + ", 1, " + firstComma + " - 1), \"\\\"\", \"\")))";
            AddDerivedColumn(unreadable, unreadableDesign, "RecordKey",
                "(DT_STR,50,1252)(" + firstComma + " > 1 ? " + firstField + " : NULL(DT_WSTR,50))",
                Wrapper.DataType.DT_STR, 50, AnsiCodePage, true);
            AddErrorColumns(unreadable, unreadableDesign, "\"UNREADABLE_ROW\"", "NULL(DT_STR,128,1252)",
                "\"The row could not be read: a value is longer than 50 characters or the row has more columns than the header.\"");
            AddDerivedColumn(unreadable, unreadableDesign, "RawData", rawLine, Wrapper.DataType.DT_WSTR, 1000, 0, true);
            rejectedBranches.Add(GetOutput(unreadable, false));

            // 2. Clean values: trim, blank -> NULL, upper-case lookup keys. Add the run id and RawData.
            CManagedComponentWrapper cleanDesign;
            IDTSComponentMetaData100 clean = AddComponent(pipe, "Derived Column", "Clean values",
                "Trims every value, turns blanks into NULL and upper-cases lookup keys.", out cleanDesign);
            Connect(pipe, sourceOutput, clean.InputCollection[0]);
            List<string> rawParts = new List<string>();
            foreach (string column in spec.Columns)
            {
                AddDerivedColumn(clean, cleanDesign, column + "_Clean", CleanValueExpression(spec, column),
                    Wrapper.DataType.DT_WSTR, FieldWidth, 0, false);
                rawParts.Add(TrimmedText(column));
            }
            AddDerivedColumn(clean, cleanDesign, "ImportLogId", "@[User::ImportLogId]", Wrapper.DataType.DT_I4, 0, 0, false);
            AddDerivedColumn(clean, cleanDesign, "RecordKey",
                "(DT_STR,50,1252)(" + CleanValueExpression(spec, spec.RecordKeyColumn) + ")",
                Wrapper.DataType.DT_STR, 50, AnsiCodePage, false);
            // Same "a|b||d" format as RawData in the stg.*Typed views.
            AddDerivedColumn(clean, cleanDesign, "RawData",
                "(DT_WSTR,1000)(" + string.Join(" + \"|\" + ", rawParts.ToArray()) + ")",
                Wrapper.DataType.DT_WSTR, 1000, 0, false);

            // 3. Required fields. The first missing column is named in the error.
            CManagedComponentWrapper splitDesign;
            IDTSComponentMetaData100 split = AddComponent(pipe, "Conditional Split", "Check required fields",
                "Rows with an empty required field are rejected here.", out splitDesign);
            Connect(pipe, GetOutput(clean, false), split.InputCollection[0]);
            List<string> missingTests = new List<string>();
            foreach (string column in spec.RequiredColumns)
                missingTests.Add("ISNULL([" + column + "_Clean])");
            IDTSOutput100 missingOutput = AddSplitOutput(split, splitDesign, "Missing required field",
                string.Join(" || ", missingTests.ToArray()));
            IDTSOutput100 completeOutput = GetDefaultSplitOutput(split);
            completeOutput.Name = "Complete rows";

            CManagedComponentWrapper missingDesign;
            IDTSComponentMetaData100 missing = AddComponent(pipe, "Derived Column", "Tag missing field",
                "Names the first empty required field.", out missingDesign);
            Connect(pipe, missingOutput, missing.InputCollection[0]);
            string firstMissing = "\"\"";
            for (int i = spec.RequiredColumns.Length - 1; i >= 0; i--)
                firstMissing = "(ISNULL([" + spec.RequiredColumns[i] + "_Clean]) ? \"" + spec.RequiredColumns[i] + "\" : " + firstMissing + ")";
            AddErrorColumns(missing, missingDesign, "\"MISSING_REQUIRED\"", "(DT_STR,128,1252)" + firstMissing,
                firstMissing + " + \" is required.\"");
            rejectedBranches.Add(GetOutput(missing, false));

            // 4. Reference lookups (full cache). Matched rows continue; the rest are rejected.
            IDTSOutput100 current = completeOutput;
            foreach (LookupSpec lookupSpec in spec.Lookups)
            {
                CManagedComponentWrapper lookupDesign;
                IDTSComponentMetaData100 lookup = AddComponent(pipe, "Lookup", lookupSpec.Name,
                    "Full-cache existence check: " + lookupSpec.ReferenceQuery, out lookupDesign);
                lookup.RuntimeConnectionCollection[0].ConnectionManager = DtsConvert.GetExtendedInterface(database);
                lookup.RuntimeConnectionCollection[0].ConnectionManagerID = database.ID;
                lookupDesign.SetComponentProperty("SqlCommand", lookupSpec.ReferenceQuery);
                lookupDesign.SetComponentProperty("CacheType", 0);        // full cache
                lookupDesign.SetComponentProperty("NoMatchBehavior", 1);  // send rows with no match to the no match output
                Connect(pipe, current, lookup.InputCollection[0]);
                lookupDesign.AcquireConnections(null);
                lookupDesign.ReinitializeMetaData();
                lookupDesign.ReleaseConnections();

                IDTSInput100 lookupInput = lookup.InputCollection[0];
                IDTSVirtualInput100 lookupVirtual = lookupInput.GetVirtualInput();
                IDTSInputColumn100 key = lookupDesign.SetUsageType(lookupInput.ID, lookupVirtual,
                    FindVirtualColumn(lookupVirtual, lookupSpec.KeyColumn + "_Clean").LineageID, DTSUsageType.UT_READONLY);
                lookupDesign.SetInputColumnProperty(lookupInput.ID, key.ID, "JoinToReferenceColumn", lookupSpec.KeyColumn);

                CManagedComponentWrapper noMatchDesign;
                IDTSComponentMetaData100 noMatch = AddComponent(pipe, "Derived Column", "Tag " + lookupSpec.ErrorCode,
                    lookupSpec.ErrorMessage, out noMatchDesign);
                Connect(pipe, GetOutputByName(lookup, "Lookup No Match Output"), noMatch.InputCollection[0]);
                AddErrorColumns(noMatch, noMatchDesign, "\"" + lookupSpec.ErrorCode + "\"",
                    "(DT_STR,128,1252)\"" + lookupSpec.KeyColumn + "\"", "\"" + lookupSpec.ErrorMessage + "\"");
                rejectedBranches.Add(GetOutput(noMatch, false));

                current = GetOutputByName(lookup, "Lookup Match Output");
            }

            // 5. Good rows to staging (bulk insert).
            CManagedComponentWrapper stagingDesign;
            IDTSComponentMetaData100 staging = AddComponent(pipe, "OLE DB Destination", "Write staging rows",
                "Bulk insert into " + spec.StagingTable + ".", out stagingDesign);
            ConfigureFastLoad(staging, stagingDesign, database, spec.StagingTable, "TABLOCK,CHECK_CONSTRAINTS");
            Connect(pipe, current, staging.InputCollection[0]);
            Dictionary<string, string> stagingMap = new Dictionary<string, string>();
            foreach (string column in spec.Columns)
                stagingMap[column] = column + "_Clean";
            stagingMap["ImportLogId"] = "ImportLogId";
            MapDestination(staging, stagingDesign, database, stagingMap);

            // 6. Rejected rows: one stream, then dbo.ImportErrors.
            string[] errorColumns = { "RecordKey", "ImportErrorCode", "ImportErrorColumn", "ImportErrorMessage", "RawData" };
            CManagedComponentWrapper unionDesign;
            IDTSComponentMetaData100 union = AddComponent(pipe, "Union All", "Collect rejected rows",
                "One stream of rejected rows from every check.", out unionDesign);
            BuildUnion(pipe, union, unionDesign, rejectedBranches, errorColumns);

            CManagedComponentWrapper runDesign;
            IDTSComponentMetaData100 run = AddComponent(pipe, "Derived Column", "Add run details",
                "Adds the import run id and ErrorSource = Pipeline.", out runDesign);
            Connect(pipe, GetOutput(union, false), run.InputCollection[0]);
            AddDerivedColumn(run, runDesign, "ImportLogId", "@[User::ImportLogId]", Wrapper.DataType.DT_I4, 0, 0, false);
            AddDerivedColumn(run, runDesign, "ErrorSource", "(DT_STR,10,1252)\"Pipeline\"", Wrapper.DataType.DT_STR, 10, AnsiCodePage, false);

            CManagedComponentWrapper errorsDesign;
            IDTSComponentMetaData100 errors = AddComponent(pipe, "OLE DB Destination", "Write import errors",
                "Bulk insert into [dbo].[ImportErrors].", out errorsDesign);
            ConfigureFastLoad(errors, errorsDesign, database, "[dbo].[ImportErrors]", "CHECK_CONSTRAINTS");
            Connect(pipe, GetOutput(run, false), errors.InputCollection[0]);
            Dictionary<string, string> errorMap = new Dictionary<string, string>();
            errorMap["RecordKey"] = "RecordKey";
            errorMap["ErrorCode"] = "ImportErrorCode";
            errorMap["ErrorColumn"] = "ImportErrorColumn";
            errorMap["ErrorMessage"] = "ImportErrorMessage";
            errorMap["RawData"] = "RawData";
            errorMap["ImportLogId"] = "ImportLogId";
            errorMap["ErrorSource"] = "ErrorSource";
            MapDestination(errors, errorsDesign, database, errorMap);
        }

        /// <summary>Trimmed text of a file column; "" when the column is empty.</summary>
        private static string TrimmedText(string column)
        {
            return "TRIM(REPLACENULL((DT_WSTR,50)[" + column + "],\"\"))";
        }

        /// <summary>Trimmed value, NULL when blank, upper-cased for lookup keys (same rule as the stg.*Typed views).</summary>
        private static string CleanValueExpression(ImportPackageSpec spec, string column)
        {
            string text = TrimmedText(column);
            string value = Array.IndexOf(spec.UpperCaseColumns, column) >= 0 ? "UPPER(" + text + ")" : text;
            return text + " == \"\" ? NULL(DT_WSTR,50) : " + value;
        }

        /// <summary>
        /// The three columns every rejected-row branch adds (RecordKey and RawData come from "Clean values").
        /// Not named ErrorCode/ErrorColumn: SSIS error outputs already carry integer columns with those names.
        /// </summary>
        private static void AddErrorColumns(IDTSComponentMetaData100 component, CManagedComponentWrapper design,
                                            string errorCode, string errorColumn, string errorMessage)
        {
            AddDerivedColumn(component, design, "ImportErrorCode", "(DT_STR,40,1252)" + errorCode, Wrapper.DataType.DT_STR, 40, AnsiCodePage, false);
            AddDerivedColumn(component, design, "ImportErrorColumn", errorColumn, Wrapper.DataType.DT_STR, 128, AnsiCodePage, false);
            AddDerivedColumn(component, design, "ImportErrorMessage", "(DT_WSTR,400)(" + errorMessage + ")", Wrapper.DataType.DT_WSTR, 400, 0, false);
        }

        private static void BuildUnion(MainPipe pipe, IDTSComponentMetaData100 union, CManagedComponentWrapper design,
                                       List<IDTSOutput100> branches, string[] columns)
        {
            // Each attach makes the Union All add one new, unattached input for the next path,
            // as it does in the designer. That spare input must stay. When this builder removed it,
            // 7 of 8 test runs failed with DTS_E_BUFFERISEOR on the last input (rows arrived after
            // the output had already been marked finished); with it kept, 24 of 24 runs succeeded.
            foreach (IDTSOutput100 branch in branches)
            {
                IDTSInput100 input = null;
                foreach (IDTSInput100 candidate in union.InputCollection)
                    if (!candidate.IsAttached) { input = candidate; break; }
                if (input == null)
                    input = union.InputCollection.New();
                Connect(pipe, branch, input);
            }

            // Replace any columns the component generated with exactly the error columns.
            IDTSOutput100 output = GetOutput(union, false);
            output.OutputColumnCollection.RemoveAll();
            Dictionary<string, IDTSOutputColumn100> outputColumns = new Dictionary<string, IDTSOutputColumn100>();
            IDTSVirtualInput100 firstVirtual = union.InputCollection[0].GetVirtualInput();
            foreach (string name in columns)
            {
                IDTSVirtualInputColumn100 template = FindVirtualColumn(firstVirtual, name);
                IDTSOutputColumn100 column = output.OutputColumnCollection.New();
                column.Name = name;
                column.SetDataTypeProperties(template.DataType, template.Length, template.Precision, template.Scale, template.CodePage);
                outputColumns[name] = column;
            }

            foreach (IDTSInput100 input in union.InputCollection)
            {
                if (!input.IsAttached) continue;   // the spare input has no columns
                input.InputColumnCollection.RemoveAll();
                IDTSVirtualInput100 virtualInput = input.GetVirtualInput();
                foreach (string name in columns)
                {
                    IDTSInputColumn100 inputColumn = design.SetUsageType(input.ID, virtualInput,
                        FindVirtualColumn(virtualInput, name).LineageID, DTSUsageType.UT_READONLY);
                    IDTSCustomProperty100 mapping = FindOrAddProperty(inputColumn.CustomPropertyCollection, "OutputColumnLineageID");
                    mapping.ContainsID = true;
                    mapping.Value = outputColumns[name].LineageID;
                }
            }
        }

        // =====================================================================
        // Pipeline helpers
        // =====================================================================
        private static void LoadComponentClassIds(Application app)
        {
            if (componentClassIds != null) return;
            componentClassIds = new Dictionary<string, string>();
            foreach (PipelineComponentInfo info in app.PipelineComponentInfos)
                componentClassIds[info.Name] = info.CreationName;
        }

        private static IDTSComponentMetaData100 AddComponent(MainPipe pipe, string componentType, string name, string description,
                                                             out CManagedComponentWrapper design)
        {
            string classId;
            if (!componentClassIds.TryGetValue(componentType, out classId))
                throw new InvalidOperationException("SSIS component not installed: " + componentType);

            IDTSComponentMetaData100 component = pipe.ComponentMetaDataCollection.New();
            component.ComponentClassID = classId;
            design = component.Instantiate();
            design.ProvideComponentProperties();
            component.Name = name;
            component.Description = description;
            return component;
        }

        private static void Connect(MainPipe pipe, IDTSOutput100 from, IDTSInput100 to)
        {
            IDTSPath100 path = pipe.PathCollection.New();
            path.AttachPathAndPropagateNotifications(from, to);
        }

        private static IDTSOutput100 GetOutput(IDTSComponentMetaData100 component, bool errorOutput)
        {
            foreach (IDTSOutput100 output in component.OutputCollection)
                if (output.IsErrorOut == errorOutput) return output;
            throw new InvalidOperationException(component.Name + " has no " + (errorOutput ? "error" : "regular") + " output.");
        }

        private static IDTSOutput100 GetOutputByName(IDTSComponentMetaData100 component, string name)
        {
            foreach (IDTSOutput100 output in component.OutputCollection)
                if (output.Name == name) return output;
            throw new InvalidOperationException(component.Name + " has no output named " + name + ".");
        }

        private static IDTSVirtualInputColumn100 FindVirtualColumn(IDTSVirtualInput100 virtualInput, string name)
        {
            IDTSVirtualInputColumn100 found = null;
            foreach (IDTSVirtualInputColumn100 column in virtualInput.VirtualInputColumnCollection)
            {
                if (column.Name != name) continue;
                if (found != null) throw new InvalidOperationException("Upstream column name is ambiguous: " + name);
                found = column;
            }
            if (found == null) throw new InvalidOperationException("Upstream column not found: " + name);
            return found;
        }

        private static string FindRawLineColumn(IDTSOutput100 errorOutput)
        {
            foreach (IDTSOutputColumn100 column in errorOutput.OutputColumnCollection)
                if (column.Name != "ErrorCode" && column.Name != "ErrorColumn") return column.Name;
            throw new InvalidOperationException("The Flat File Source error output has no raw line column.");
        }

        private static IDTSCustomProperty100 FindOrAddProperty(IDTSCustomPropertyCollection100 properties, string name)
        {
            foreach (IDTSCustomProperty100 property in properties)
                if (property.Name == name) return property;
            IDTSCustomProperty100 added = properties.New();
            added.Name = name;
            return added;
        }

        /// <summary>
        /// Converts "[Column]" references in a designer-style expression into the
        /// "#lineageId" form the components store, adding each referenced column to the input.
        /// </summary>
        private static string ToLineageExpression(IDTSComponentMetaData100 component, CManagedComponentWrapper design, string friendly)
        {
            IDTSInput100 input = component.InputCollection[0];
            return Regex.Replace(friendly, @"(?<!@)\[([^\]]+)\]", delegate(Match match)
            {
                IDTSVirtualInput100 virtualInput = input.GetVirtualInput();
                IDTSVirtualInputColumn100 column = FindVirtualColumn(virtualInput, match.Groups[1].Value);
                if (column.UsageType == DTSUsageType.UT_IGNORED)
                    design.SetUsageType(input.ID, virtualInput, column.LineageID, DTSUsageType.UT_READONLY);
                return "#" + column.LineageID;
            });
        }

        private static void AddDerivedColumn(IDTSComponentMetaData100 component, CManagedComponentWrapper design, string name,
                                             string friendlyExpression, Wrapper.DataType dataType, int length, int codePage,
                                             bool ignoreTruncation)
        {
            IDTSOutput100 output = GetOutput(component, false);
            IDTSOutputColumn100 column = output.OutputColumnCollection.New();
            column.Name = name;
            column.SetDataTypeProperties(dataType, length, 0, 0, codePage);
            column.ExternalMetadataColumnID = 0;
            column.ErrorRowDisposition = DTSRowDisposition.RD_FailComponent;
            column.TruncationRowDisposition = ignoreTruncation ? DTSRowDisposition.RD_IgnoreFailure : DTSRowDisposition.RD_FailComponent;

            IDTSCustomProperty100 expression = FindOrAddProperty(column.CustomPropertyCollection, "Expression");
            expression.ContainsID = true;
            expression.Value = ToLineageExpression(component, design, friendlyExpression);

            IDTSCustomProperty100 friendly = FindOrAddProperty(column.CustomPropertyCollection, "FriendlyExpression");
            friendly.ExpressionType = DTSCustomPropertyExpressionType.CPET_NOTIFY;
            friendly.Value = friendlyExpression;
        }

        private static IDTSOutput100 AddSplitOutput(IDTSComponentMetaData100 split, CManagedComponentWrapper design,
                                                    string name, string friendlyExpression)
        {
            IDTSOutput100 defaultOutput = GetDefaultSplitOutput(split);
            IDTSOutput100 output = design.InsertOutput(DTSInsertPlacement.IP_BEFORE, defaultOutput.ID);
            output.Name = name;
            output.IsErrorOut = false;
            output.SynchronousInputID = split.InputCollection[0].ID;
            output.ExclusionGroup = defaultOutput.ExclusionGroup;

            IDTSCustomProperty100 expression = FindOrAddProperty(output.CustomPropertyCollection, "Expression");
            expression.ContainsID = true;
            expression.Value = ToLineageExpression(split, design, friendlyExpression);

            IDTSCustomProperty100 friendly = FindOrAddProperty(output.CustomPropertyCollection, "FriendlyExpression");
            friendly.ExpressionType = DTSCustomPropertyExpressionType.CPET_NOTIFY;
            friendly.Value = friendlyExpression;

            FindOrAddProperty(output.CustomPropertyCollection, "EvaluationOrder").Value = 0;
            return output;
        }

        private static IDTSOutput100 GetDefaultSplitOutput(IDTSComponentMetaData100 split)
        {
            foreach (IDTSOutput100 output in split.OutputCollection)
                foreach (IDTSCustomProperty100 property in output.CustomPropertyCollection)
                    if (property.Name == "IsDefaultOut" && Convert.ToBoolean(property.Value)) return output;
            throw new InvalidOperationException("Conditional Split default output not found.");
        }

        private static void ConfigureFastLoad(IDTSComponentMetaData100 destination, CManagedComponentWrapper design,
                                              ConnectionManager database, string table, string fastLoadOptions)
        {
            destination.RuntimeConnectionCollection[0].ConnectionManager = DtsConvert.GetExtendedInterface(database);
            destination.RuntimeConnectionCollection[0].ConnectionManagerID = database.ID;
            design.SetComponentProperty("AccessMode", 3);               // table or view - fast load
            design.SetComponentProperty("OpenRowset", table);
            design.SetComponentProperty("FastLoadKeepNulls", false);    // unmapped columns get their defaults
            design.SetComponentProperty("FastLoadKeepIdentity", false);
            design.SetComponentProperty("FastLoadOptions", fastLoadOptions);
        }

        /// <summary>Maps upstream columns to table columns: key = table column, value = upstream column.</summary>
        private static void MapDestination(IDTSComponentMetaData100 destination, CManagedComponentWrapper design,
                                           ConnectionManager database, Dictionary<string, string> map)
        {
            design.AcquireConnections(null);
            design.ReinitializeMetaData();
            design.ReleaseConnections();

            IDTSInput100 input = destination.InputCollection[0];
            IDTSVirtualInput100 virtualInput = input.GetVirtualInput();
            foreach (IDTSExternalMetadataColumn100 external in input.ExternalMetadataColumnCollection)
            {
                string upstream;
                if (!map.TryGetValue(external.Name, out upstream)) continue;   // identity / defaulted column
                IDTSInputColumn100 column = design.SetUsageType(input.ID, virtualInput,
                    FindVirtualColumn(virtualInput, upstream).LineageID, DTSUsageType.UT_READONLY);
                design.MapInputColumn(input.ID, column.ID, external.ID);
            }
        }

        // =====================================================================
        // Control flow helpers
        // =====================================================================
        private static void AddVariable(Package package, string name, object value, string description)
        {
            Variable variable = package.Variables.Add(name, false, "User", value);
            variable.Description = description;
        }

        private static ConnectionManager AddDatabaseConnection(Package package, string serverName, string databaseName)
        {
            ConnectionManager database = package.Connections.Add("OLEDB");
            database.Name = DatabaseConnectionName;
            database.Description = "HealthcareClaims database (Windows authentication). Server and database come from variables.";
            database.ConnectionString = "Data Source=" + serverName + ";Initial Catalog=" + databaseName +
                                        ";Provider=MSOLEDBSQL;Integrated Security=SSPI;Application Name=HealthcareClaims ETL;";
            database.SetExpression("ServerName", "@[User::ServerName]");
            database.SetExpression("InitialCatalog", "@[User::DatabaseName]");
            return database;
        }

        private static ConnectionManager AddFileConnection(Package package, ImportPackageSpec spec)
        {
            ConnectionManager file = package.Connections.Add("FLATFILE");
            file.Name = spec.FileConnectionName;
            file.Description = "Comma-separated file with a header row; the path comes from User::SourceFilePath.";
            file.ConnectionString = spec.BuildSourceFilePath;

            Wrapper.IDTSConnectionManagerFlatFile100 flatFile = (Wrapper.IDTSConnectionManagerFlatFile100)file.InnerObject;
            flatFile.Format = "Delimited";
            flatFile.ColumnNamesInFirstDataRow = true;
            flatFile.HeaderRowDelimiter = "\r\n";
            flatFile.TextQualifier = "\"";
            flatFile.CodePage = AnsiCodePage;
            flatFile.Unicode = false;

            for (int i = 0; i < spec.Columns.Length; i++)
            {
                Wrapper.IDTSConnectionManagerFlatFileColumn100 column = flatFile.Columns.Add();
                column.ColumnType = "Delimited";
                column.ColumnDelimiter = i == spec.Columns.Length - 1 ? "\r\n" : ",";
                column.DataType = Wrapper.DataType.DT_STR;
                column.MaximumWidth = FieldWidth;
                column.TextQualified = true;
                ((Wrapper.IDTSName100)column).Name = spec.Columns[i];
            }

            file.SetExpression("ConnectionString", "@[User::SourceFilePath]");
            return file;
        }

        private static TaskHost AddSqlTask(Executables executables, string name, string description,
                                           ConnectionManager connection, string sql, ResultSetType resultSetType)
        {
            TaskHost host = (TaskHost)executables.Add("STOCK:SQLTask");
            host.Name = name;
            host.Description = description;
            ExecuteSQLTask task = (ExecuteSQLTask)host.InnerObject;
            task.Connection = connection.ID;
            task.SqlStatementSourceType = SqlStatementSourceType.DirectInput;
            task.SqlStatementSource = sql;
            task.ResultSetType = resultSetType;
            return host;
        }

        private static void AddParameter(TaskHost host, int ordinal, string variableName, int oleDbType, int size)
        {
            ExecuteSQLTask task = (ExecuteSQLTask)host.InnerObject;
            IDTSParameterBinding binding = (IDTSParameterBinding)task.ParameterBindings.Add();
            binding.ParameterName = ordinal.ToString();
            binding.DtsVariableName = variableName;
            binding.ParameterDirection = ParameterDirections.Input;
            binding.DataType = oleDbType;
            binding.ParameterSize = size;
        }

        private static void AddResult(TaskHost host, string columnName, string variableName)
        {
            ExecuteSQLTask task = (ExecuteSQLTask)host.InnerObject;
            IDTSResultBinding binding = (IDTSResultBinding)task.ResultSetBindings.Add();
            binding.ResultName = columnName;
            binding.DtsVariableName = variableName;
        }
    }
}
