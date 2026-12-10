import { HttpClient, HttpParams } from '@angular/common/http';
import { Injectable, inject } from '@angular/core';
import { Observable, shareReplay } from 'rxjs';
import {
  AgingRow,
  ClaimDetail,
  ClaimSearch,
  ClaimSummary,
  CreateClaimRequest,
  CreateClaimResult,
  DashboardSummary,
  DeniedClaim,
  DeniedSearch,
  DenialsByPayer,
  DenialsByReason,
  ImportRun,
  ImportRunDetail,
  Lookups,
  PagedResult,
  PatientMatch,
  PostPaymentRequest,
  PostPaymentResult,
  RevenueMonth,
  UpdateStatusRequest,
} from './models';

type QueryValue = string | number | boolean | null | undefined | readonly number[];

/** Builds query parameters, leaving out empty values. Arrays become repeated keys (?payerIds=1&payerIds=4). */
export function toParams(values: Record<string, QueryValue>): HttpParams {
  let params = new HttpParams();
  for (const [key, value] of Object.entries(values)) {
    if (value === null || value === undefined || value === '') continue;
    if (Array.isArray(value)) {
      for (const item of value) params = params.append(key, String(item));
    } else {
      params = params.set(key, String(value));
    }
  }
  return params;
}

/**
 * One method per API endpoint. Requests go to /api on the same origin; the
 * Angular dev server forwards them to the API (proxy.conf.json).
 */
@Injectable({ providedIn: 'root' })
export class Api {
  private readonly http = inject(HttpClient);

  // Reference data changes rarely, so it is fetched once per session and shared.
  private lookups$?: Observable<Lookups>;

  lookups(): Observable<Lookups> {
    this.lookups$ ??= this.http.get<Lookups>('/api/lookups').pipe(shareReplay({ bufferSize: 1, refCount: false }));
    return this.lookups$;
  }

  /** Forget cached reference data (on sign-out). */
  clearCache(): void {
    this.lookups$ = undefined;
  }

  searchPatients(search: string): Observable<PatientMatch[]> {
    return this.http.get<PatientMatch[]>('/api/patients', { params: toParams({ search, maxRows: 20 }) });
  }

  searchClaims(search: ClaimSearch): Observable<PagedResult<ClaimSummary>> {
    return this.http.get<PagedResult<ClaimSummary>>('/api/claims', { params: toParams({ ...search }) });
  }

  getClaim(claimId: number): Observable<ClaimDetail> {
    return this.http.get<ClaimDetail>(`/api/claims/${claimId}`);
  }

  createClaim(request: CreateClaimRequest): Observable<CreateClaimResult> {
    return this.http.post<CreateClaimResult>('/api/claims', request);
  }

  updateStatus(claimId: number, request: UpdateStatusRequest): Observable<{ rowVersion: string }> {
    return this.http.put<{ rowVersion: string }>(`/api/claims/${claimId}/status`, request);
  }

  postPayment(claimId: number, request: PostPaymentRequest): Observable<PostPaymentResult> {
    return this.http.post<PostPaymentResult>(`/api/claims/${claimId}/payments`, request);
  }

  deniedClaims(search: DeniedSearch): Observable<PagedResult<DeniedClaim>> {
    return this.http.get<PagedResult<DeniedClaim>>('/api/claims/denied', { params: toParams({ ...search }) });
  }

  dashboard(): Observable<DashboardSummary> {
    return this.http.get<DashboardSummary>('/api/dashboard');
  }

  aging(filter: { asOfDate?: string; agingBasis: string; detail: string; payerIds: number[] }): Observable<AgingRow[]> {
    return this.http.get<AgingRow[]>('/api/reports/aging', { params: toParams(filter) });
  }

  revenue(filter: { fromMonth: string; toMonth: string; payerIds: number[] }): Observable<RevenueMonth[]> {
    return this.http.get<RevenueMonth[]>('/api/reports/revenue', { params: toParams(filter) });
  }

  denialsByPayer(filter: { fromDate: string; toDate: string; payerIds: number[] }): Observable<DenialsByPayer[]> {
    return this.http.get<DenialsByPayer[]>('/api/reports/denials', { params: toParams(filter) });
  }

  denialsByReason(filter: { fromDate: string; toDate: string; payerIds: number[] }): Observable<DenialsByReason[]> {
    return this.http.get<DenialsByReason[]>('/api/reports/denials/by-reason', { params: toParams(filter) });
  }

  imports(page: number, pageSize: number): Observable<PagedResult<ImportRun>> {
    return this.http.get<PagedResult<ImportRun>>('/api/imports', { params: toParams({ page, pageSize }) });
  }

  importRun(importLogId: number, page: number): Observable<ImportRunDetail> {
    return this.http.get<ImportRunDetail>(`/api/imports/${importLogId}`, { params: toParams({ page, pageSize: 50 }) });
  }
}
