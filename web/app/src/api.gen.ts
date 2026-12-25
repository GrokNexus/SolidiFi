// Generated from api/openapi.json by scripts/gen_client.mjs. Do not edit.

export type Commit = { "commit": number };
export type GridPage = { "columns": string[]; "grid": string; "rows": Record<string, unknown>[] };
export type Person = { "people": string[]; "person": string | null };
export type Problem = { "code"?: string | null; "line"?: number | null; "message": string; "request_id": string };
export type Rows = { "columns": string[]; "rows": Record<string, unknown>[] };
export type SignIn = { "person": string };
export type SubmitForm = { "cells": Record<string, unknown>[]; "read_at"?: number | null; "request_id": string };

export class GatewayError extends Error {
  constructor(public status: number, public problem: Problem) { super(problem.message); }
}

async function call<T>(method: string, path: string, query?: Record<string, unknown>, body?: unknown): Promise<T> {
  const q = new URLSearchParams();
  for (const [k, v] of Object.entries(query || {})) if (v !== undefined && v !== null) q.set(k, typeof v === 'string' ? v : JSON.stringify(v));
  const r = await fetch(path + (q.toString() ? '?' + q : ''), {
    method, credentials: 'same-origin', headers: body === undefined ? {} : { 'content-type': 'application/json' },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const j = await r.json();
  if (!r.ok) throw new GatewayError(r.status, j.message !== undefined ? j : { message: JSON.stringify(j.detail ?? j), request_id: '' });
  return j as T;
}

/** Changes */
export const changes = (query: { after?: number; limit?: number } = {}) =>
  call<Rows>('GET', `/v1/changes`, query);

/** Dev Sign In */
export const devSignIn = (body: SignIn) =>
  call<Person>('POST', `/v1/dev/sign-in`, undefined, body);

/** Explain */
export const explain = (query: { scenario: string; period: string; cell: string; cut?: number | null; limit?: number }) =>
  call<Rows>('GET', `/v1/explain`, query);

/** Read Grid */
export const readGrid = (grid: string, query: { params?: string; sort?: string; page?: number; page_size?: number | null } = {}) =>
  call<GridPage>('GET', `/v1/grids/${encodeURIComponent(grid)}`, query);

/** Submit */
export const submit = (grid: string, body: SubmitForm) =>
  call<Commit>('POST', `/v1/grids/${encodeURIComponent(grid)}/submit`, undefined, body);

/** Health */
export const health = () =>
  call<Record<string, unknown>>('GET', `/v1/health`);

/** Me */
export const me = () =>
  call<Person>('GET', `/v1/me`);

/** Sign Out */
export const signOut = () =>
  call<Record<string, unknown>>('POST', `/v1/sign-out`);

/** Valid Members */
export const validMembers = (query: { period: string; dimension: string; cell: string }) =>
  call<Rows>('GET', `/v1/valid-members`, query);
