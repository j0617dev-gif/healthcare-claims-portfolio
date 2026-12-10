/* =============================================================================
   010_reference_tables.sql
   Small lookup tables. Their rows are loaded by seed-data/010_reference_data.sql.
   ============================================================================= */
SET NOCOUNT ON;
GO

/* Claim lifecycle statuses.
   IsOpen = 1 means the claim still counts toward insurance accounts receivable. */
CREATE TABLE dbo.ClaimStatuses
(
    StatusCode   varchar(20)  NOT NULL,
    DisplayName  nvarchar(50) NOT NULL,
    Description  nvarchar(200) NOT NULL,
    IsOpen       bit          NOT NULL,
    SortOrder    tinyint      NOT NULL,
    CONSTRAINT PK_ClaimStatuses PRIMARY KEY CLUSTERED (StatusCode)
);
GO

/* Allowed status changes. IsManual = 1 means a billing user may make the change
   through the API; IsManual = 0 means only payment posting may make it
   (for example Submitted -> Paid). */
CREATE TABLE dbo.ClaimStatusTransitions
(
    FromStatusCode varchar(20) NOT NULL,
    ToStatusCode   varchar(20) NOT NULL,
    IsManual       bit         NOT NULL,
    CONSTRAINT PK_ClaimStatusTransitions PRIMARY KEY CLUSTERED (FromStatusCode, ToStatusCode),
    CONSTRAINT FK_ClaimStatusTransitions_From FOREIGN KEY (FromStatusCode) REFERENCES dbo.ClaimStatuses (StatusCode),
    CONSTRAINT FK_ClaimStatusTransitions_To   FOREIGN KEY (ToStatusCode)   REFERENCES dbo.ClaimStatuses (StatusCode),
    CONSTRAINT CK_ClaimStatusTransitions_NotSame CHECK (FromStatusCode <> ToStatusCode)
);
GO

/* Claim Adjustment Reason Codes (CARC), stored as GroupCode-Code, e.g. CO-45.
   Group codes: CO = contractual obligation, PR = patient responsibility,
   OA = other adjustment, PI = payer-initiated reduction.
   Descriptions are short paraphrases written for this project.
   IsDenial = 1 marks codes used to deny a claim; Category groups them for
   the denial analysis report. */
CREATE TABLE dbo.AdjustmentReasonCodes
(
    ReasonCode   varchar(10)   NOT NULL,
    GroupCode    char(2)       NOT NULL,
    Description  nvarchar(200) NOT NULL,
    Category     varchar(30)   NOT NULL,
    IsDenial     bit           NOT NULL,
    CONSTRAINT PK_AdjustmentReasonCodes PRIMARY KEY CLUSTERED (ReasonCode),
    CONSTRAINT CK_AdjustmentReasonCodes_GroupCode CHECK (GroupCode IN ('CO', 'PR', 'OA', 'PI')),
    CONSTRAINT CK_AdjustmentReasonCodes_Format CHECK (ReasonCode LIKE '[A-Z][A-Z]-%')
);
GO
