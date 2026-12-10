// Types for the API's JSON (camelCase versions of backend/HealthcareClaims.Api/Models).
// Dates arrive as ISO strings: "2026-11-30" for dates, "2026-11-30T14:05:00" for times.

export type Role = 'ClaimsViewer' | 'ClaimsBiller';

export interface PagedResult<T> {
  items: T[];
  totalCount: number;
  page: number;
  pageSize: number;
}

// ---- Reference data -----------------------------------------------------------

export interface Payer {
  payerId: number;
  payerCode: string;
  payerName: string;
  payerType: string;
  isActive: boolean;
}

export interface Provider {
  providerId: number;
  npi: string;
  providerName: string;
  specialty: string | null;
  isActive: boolean;
}

export interface ClaimStatus {
  statusCode: string;
  displayName: string;
  description: string | null;
  isOpen: boolean;
  sortOrder: number;
}

export interface AdjustmentReason {
  reasonCode: string;
  groupCode: string;
  description: string;
  category: string;
  isDenial: boolean;
}

export interface StatusTransition {
  fromStatusCode: string;
  toStatusCode: string;
  toStatusName: string;
}

export interface Lookups {
  payers: Payer[];
  providers: Provider[];
  statuses: ClaimStatus[];
  adjustmentReasons: AdjustmentReason[];
  statusTransitions: StatusTransition[];
}

export interface PatientMatch {
  patientId: number;
  mrn: string;
  firstName: string;
  lastName: string;
  dateOfBirth: string;
  primaryPayerId: number | null;
  primaryPayerName: string | null;
  memberId: string | null;
}

// ---- Claims -------------------------------------------------------------------

export interface ClaimSearch {
  claimNumber?: string;
  patient?: string;
  payerId?: number;
  providerId?: number;
  status?: string;
  serviceFrom?: string;
  serviceTo?: string;
  minBalance?: number;
  sort: ClaimSortColumn;
  direction: SortDirection;
  page: number;
  pageSize: number;
}

export type ClaimSortColumn =
  | 'ClaimNumber'
  | 'PatientName'
  | 'PayerName'
  | 'ServiceFromDate'
  | 'SubmittedDate'
  | 'StatusCode'
  | 'TotalCharge'
  | 'BalanceAmount';

export type SortDirection = 'asc' | 'desc';

export interface ClaimSummary {
  claimId: number;
  claimNumber: string;
  patientId: number;
  mrn: string;
  patientName: string;
  providerId: number;
  providerName: string;
  payerId: number;
  payerName: string;
  serviceFromDate: string;
  submittedDate: string;
  statusCode: string;
  statusName: string;
  totalCharge: number;
  paidAmount: number;
  balanceAmount: number;
}

export interface ClaimHeader {
  claimId: number;
  claimNumber: string;
  patientId: number;
  mrn: string;
  patientFirstName: string;
  patientLastName: string;
  patientDateOfBirth: string;
  memberId: string | null;
  providerId: number;
  providerName: string;
  providerNpi: string;
  payerId: number;
  payerName: string;
  payerType: string;
  serviceFromDate: string;
  serviceToDate: string;
  submittedDate: string;
  statusCode: string;
  statusName: string;
  isOpen: boolean;
  totalCharge: number;
  paidAmount: number;
  adjustmentAmount: number;
  balanceAmount: number;
  denialReasonCode: string | null;
  denialReasonDescription: string | null;
  deniedDate: string | null;
  createdAt: string;
  createdBy: string;
  modifiedAt: string | null;
  modifiedBy: string | null;
  /** Base64; send back unchanged with a status change. */
  rowVersion: string;
}

export interface ClaimLine {
  claimDetailId: number;
  lineNumber: number;
  serviceDate: string;
  procedureCode: string;
  modifier: string | null;
  diagnosisCode: string;
  units: number;
  chargeAmount: number;
}

export interface ClaimPayment {
  paymentId: number;
  paymentReference: string;
  paymentDate: string;
  amount: number;
  paymentMethod: string;
  paymentSource: string;
  createdAt: string;
  createdBy: string;
}

export interface ClaimAdjustment {
  adjustmentId: number;
  paymentId: number | null;
  reasonCode: string;
  groupCode: string;
  reasonDescription: string;
  adjustmentDate: string;
  amount: number;
  createdAt: string;
  createdBy: string;
}

export interface ClaimStatusChange {
  claimStatusHistoryId: number;
  fromStatusCode: string | null;
  toStatusCode: string;
  toStatusName: string;
  changedAt: string;
  changedBy: string;
  note: string | null;
}

export interface ClaimDetail {
  claim: ClaimHeader;
  lines: ClaimLine[];
  payments: ClaimPayment[];
  adjustments: ClaimAdjustment[];
  statusHistory: ClaimStatusChange[];
}

export interface CreateClaimRequest {
  patientId: number;
  providerId: number;
  payerId: number;
  serviceFromDate: string;
  serviceToDate: string;
  lines: {
    serviceDate: string;
    procedureCode: string;
    modifier: string | null;
    diagnosisCode: string;
    units: number;
    chargeAmount: number;
  }[];
}

export interface CreateClaimResult {
  claimId: number;
  claimNumber: string;
}

export interface UpdateStatusRequest {
  newStatusCode: string;
  denialReasonCode: string | null;
  note: string | null;
  rowVersion: string;
}

export interface PostPaymentRequest {
  paymentReference: string;
  paymentDate: string;
  amount: number;
  paymentMethod: string;
  paymentSource: string;
  adjustmentAmount: number | null;
  adjustmentReasonCode: string | null;
}

export interface PostPaymentResult {
  paymentId: number;
  newStatusCode: string;
  newBalance: number;
}

export interface DeniedClaim {
  claimId: number;
  claimNumber: string;
  mrn: string;
  patientName: string;
  payerName: string;
  denialReasonCode: string;
  denialReasonDescription: string;
  denialCategory: string;
  deniedDate: string;
  daysSinceDenial: number;
  serviceFromDate: string;
  totalCharge: number;
  balanceAmount: number;
}

export interface DeniedSearch {
  payerId?: number;
  denialReasonCode?: string;
  deniedFrom?: string;
  deniedTo?: string;
  page: number;
  pageSize: number;
}

// ---- Dashboard and reports ---------------------------------------------------------
// Percent fields are 0-100 with one decimal, or null when there is nothing to divide by.

export interface DashboardSummary {
  totals: {
    openClaims: number;
    openBalance: number;
    balanceOver90Days: number;
    deniedClaims: number;
    deniedBalance: number;
    paymentsMonthToDate: number;
    paymentsPriorMonth: number;
    denialRatePct: number | null;
    asOfDate: string;
  };
  byStatus: {
    statusCode: string;
    statusName: string;
    isOpen: boolean;
    claimCount: number;
    balance: number;
  }[];
}

export interface AgingRow {
  payerId: number;
  payerName: string;
  payerType: string;
  providerId: number | null;
  providerName: string | null;
  openClaims: number;
  days0To30: number;
  days31To60: number;
  days61To90: number;
  days91To120: number;
  over120: number;
  totalBalance: number;
  weightedAverageDays: number | null;
  percentOver90: number | null;
}

export interface RevenueMonth {
  monthStart: string;
  monthLabel: string;
  claimsSubmitted: number;
  grossCharges: number;
  payments: number;
  contractualAdjustments: number;
  patientResponsibility: number;
  netCollectionRatePct: number | null;
  paymentsPriorMonth: number | null;
  paymentsChangePct: number | null;
  paymentsYearToDate: number;
  paymentsThreeMonthAvg: number;
}

export interface DenialsByPayer {
  payerId: number;
  payerName: string;
  payerType: string;
  claimsSubmitted: number;
  chargesSubmitted: number;
  claimsDenied: number;
  deniedCharges: number;
  denialRatePct: number | null;
  claimsAppealed: number;
  appealsOverturned: number;
  appealOverturnRatePct: number | null;
  claimsRecovered: number;
  denialRecoveryRatePct: number | null;
  stillDenied: number;
  stillDeniedBalance: number;
  denialRateRank: number;
}

export interface DenialsByReason {
  payerId: number;
  payerName: string;
  payerClaimsSubmitted: number;
  payerClaimsDenied: number;
  payerDenialRatePct: number | null;
  denialReasonCode: string;
  reasonDescription: string;
  reasonCategory: string;
  claimsDenied: number;
  deniedCharges: number;
  stillDeniedBalance: number;
  shareOfPayerDenialsPct: number | null;
  reasonRankForPayer: number;
}

// ---- Imports (SSIS run history) ------------------------------------------------

export interface ImportRun {
  importLogId: number;
  packageName: string;
  sourceFileName: string;
  executionId: string | null;
  status: string;
  startedAt: string;
  endedAt: string | null;
  durationMs: number | null;
  rowsRead: number | null;
  rowsLoaded: number | null;
  rowsRejected: number | null;
  rowsSkipped: number | null;
  errorMessage: string | null;
  executedBy: string | null;
}

export interface ImportRunDetail {
  run: ImportRun;
  errorSummary: { errorCode: string; errorSource: string; errorCount: number }[];
  errors: PagedResult<{
    importErrorId: number;
    stagingRowId: number | null;
    recordKey: string | null;
    errorSource: string;
    errorCode: string;
    errorColumn: string | null;
    errorMessage: string;
    rawData: string | null;
    createdAt: string;
  }>;
}
