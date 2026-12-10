/* =============================================================================
   dbo.usp_Patients_Search
   Patient picker for the create-claim form: matches an MRN exactly, or the
   start of a last name (optionally "Last, First"). Returns at most @MaxRows.
   ============================================================================= */
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Patients_Search
    @SearchText nvarchar(100),
    @MaxRows    int = 20
AS
BEGIN
    SET NOCOUNT ON;

    SET @SearchText = NULLIF(LTRIM(RTRIM(@SearchText)), N'');
    IF @SearchText IS NULL OR LEN(@SearchText) < 2
        THROW 50400, N'Enter at least 2 characters to search for a patient.', 1;
    IF @MaxRows IS NULL OR @MaxRows NOT BETWEEN 1 AND 50
        SET @MaxRows = 20;

    -- "Last, First" -> last-name prefix + first-name prefix
    DECLARE @Comma int = CHARINDEX(N',', @SearchText);
    DECLARE @Last  nvarchar(100) = LTRIM(RTRIM(CASE WHEN @Comma > 0 THEN LEFT(@SearchText, @Comma - 1) ELSE @SearchText END));
    DECLARE @First nvarchar(100) = CASE WHEN @Comma > 0 THEN NULLIF(LTRIM(RTRIM(SUBSTRING(@SearchText, @Comma + 1, 100))), N'') END;

    -- Escape LIKE wildcards in user input.
    SET @Last  = REPLACE(REPLACE(REPLACE(@Last,  N'\', N'\\'), N'%', N'\%'), N'_', N'\_') + N'%';
    SET @First = REPLACE(REPLACE(REPLACE(@First, N'\', N'\\'), N'%', N'\%'), N'_', N'\_') + N'%';

    SELECT TOP (@MaxRows)
           p.PatientId, p.MRN, p.FirstName, p.LastName, p.DateOfBirth,
           p.PrimaryPayerId, py.PayerName AS PrimaryPayerName, p.MemberId
    FROM dbo.Patients AS p
    LEFT JOIN dbo.InsurancePayers AS py ON py.PayerId = p.PrimaryPayerId
    WHERE p.MRN = @SearchText
       OR (p.LastName LIKE @Last ESCAPE '\' AND (@First IS NULL OR p.FirstName LIKE @First ESCAPE '\'))
    ORDER BY CASE WHEN p.MRN = @SearchText THEN 0 ELSE 1 END, p.LastName, p.FirstName, p.PatientId;
END;
GO
