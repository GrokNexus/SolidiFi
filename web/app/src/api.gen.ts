// Generated from api/openapi.json by scripts/gen_client.mjs. Do not edit.

export type AdjustPreview = { "cells": Record<string, unknown>[]; "holds"?: number[]; "op": string; "value": string };
export type ChangeItemDecide = { "outcome": string };
export type ChangeItemRef = { "item": number };
export type ChangeItemStage = { "after"?: Record<string, unknown> | null; "evidence"?: Record<string, unknown> | null; "key": Record<string, unknown>; "kind": string; "op": string; "reason"?: string | null };
export type ChangeOpStage = { "action": Record<string, unknown>; "dimension": string; "selector": string };
export type ChangeSetApprove = { "fingerprint": string };
export type ChangeSetOpen = { "effective"?: string | null; "kind": string; "title": string };
export type ChangeSetRef = { "change_set": string };
export type Commit = { "commit": number };
export type DimensionLink = { "application": string; "dimension": string };
export type ExplorePage = { "as_of_tx": number; "axes": Record<string, string[]>; "calculating": boolean; "cells": number[][]; "columns": Record<string, unknown>[]; "from": string; "page": number; "page_size": number; "pov": Record<string, unknown>[]; "read_ms": number; "rows": Record<string, unknown>[]; "states": Record<string, unknown>[]; "structure": Record<string, unknown>; "to": string; "total_rows": number; "units": Record<string, Record<string, unknown>>; "values": ((string | null)[])[] };
export type ExploreView = { "columns"?: string[] | null; "cut"?: number | null; "expanded"?: Record<string, string[] | string>; "from"?: string | null; "page"?: number; "page_size"?: number | null; "pov"?: Record<string, string>; "rows"?: string[] | null; "suppress"?: string | null; "to"?: string | null };
export type FileMapping = { "code": string; "dimension": string; "match"?: string | null; "member": string; "to"?: string | null };
export type FileMappingKey = { "code": string; "dimension": string; "match"?: string; "to"?: string | null };
export type FileMappings = { "mappings": FileMapping[] };
export type GridCell = { "column": Record<string, string>; "row": Record<string, string>; "value": string | null };
export type GridPage = { "columns": string[]; "grid": string; "rows": Record<string, unknown>[] };
export type GridPageV2 = { "as_of_tx"?: number | null; "axes": Record<string, string[]>; "columns": Record<string, unknown>[]; "compare"?: Record<string, unknown> | null; "context": Record<string, unknown>[]; "empty_rows"?: string | null; "grid": string; "hidden_as_of"?: Record<string, unknown> | null; "model"?: string | null; "page": number; "page_size": number; "read_from"?: string | null; "rows": Record<string, unknown>[]; "scenarios"?: string[]; "source": string; "states": Record<string, unknown>[][]; "structure"?: Record<string, unknown> | null; "title"?: string | null; "total_rows": number; "units": Record<string, Record<string, unknown>>; "values": ((string | null)[])[]; "version": number; "writable": boolean };
export type GridView = { "columns"?: string[] | null; "compare"?: Record<string, string[]> | null; "context"?: Record<string, string>; "cut"?: number | null; "expanded"?: Record<string, string[]>; "from"?: string | null; "lens"?: Record<string, string[]> | null; "page"?: number; "page_size"?: number | null; "rows"?: string[] | null; "structure"?: string | Record<string, string> | null; "suppress"?: string | null; "to"?: string | null };
export type ModelStage = { "document": Record<string, unknown>; "read_hash": string };
export type NewApplication = { "calendar": string; "code": string; "currency": string; "dimensions"?: string[]; "model": string; "model_kind"?: string; "name": string; "scenario"?: string; "scenario_class"?: string };
export type NewDimension = { "code": string };
export type Person = { "people": string[]; "person": string | null };
export type PlanFile = { "csv": string; "file_name": string; "preview"?: boolean };
export type Problem = { "code"?: string | null; "detail"?: Record<string, unknown> | null; "line"?: number | null; "message": string; "request_id": string };
export type Rows = { "columns": string[]; "rows": Record<string, unknown>[] };
export type SignIn = { "person": string };
export type SpreadPreview = { "cell": Record<string, unknown>; "holds"?: string[]; "profile"?: string | null; "total": string };
export type SubmitCells = { "cells": GridCell[]; "context"?: Record<string, string>; "read_at": number; "request_id": string };
export type SubmitForm = { "cells": Record<string, unknown>[]; "read_at": number; "request_id": string };
export type TreeImport = { "absent"?: string; "csv": string; "date"?: string | null; "layout"?: string; "title"?: string | null };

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

/** Create Application */
export const createApplication = (body: NewApplication) =>
  call<Record<string, unknown>>('POST', `/v1/applications`, undefined, body);

/** My Applications */
export const myApplications = () =>
  call<Record<string, unknown>>('GET', `/v1/applications/mine`);

/** Switch Application */
export const switchApplication = (code: string) =>
  call<Record<string, unknown>>('POST', `/v1/applications/${encodeURIComponent(code)}/switch`);

/** Explore Catalogue */
export const exploreCatalogue = (appCode: string) =>
  call<Record<string, unknown>>('GET', `/v1/apps/${encodeURIComponent(appCode)}/catalogue`);

/** Explore Cells */
export const exploreCells = (appCode: string, body: SubmitCells) =>
  call<Commit>('POST', `/v1/apps/${encodeURIComponent(appCode)}/cells`, undefined, body);

/** Save File Mappings */
export const saveFileMappings = (appCode: string, body: FileMappings) =>
  call<Record<string, unknown>>('POST', `/v1/apps/${encodeURIComponent(appCode)}/file-mappings`, undefined, body);

/** Load File */
export const loadFile = (appCode: string, body: PlanFile) =>
  call<Record<string, unknown>>('POST', `/v1/apps/${encodeURIComponent(appCode)}/files`, undefined, body);

/** Recent Loads */
export const recentLoads = (appCode: string) =>
  call<Record<string, unknown>[]>('GET', `/v1/apps/${encodeURIComponent(appCode)}/loads`);

/** Undo Load */
export const undoLoad = (appCode: string, load: string) =>
  call<Record<string, unknown>>('POST', `/v1/apps/${encodeURIComponent(appCode)}/loads/${encodeURIComponent(load)}/undo`);

/** Explore Query */
export const exploreQuery = (appCode: string, body: ExploreView) =>
  call<ExplorePage>('POST', `/v1/apps/${encodeURIComponent(appCode)}/query`, undefined, body);

/** Catalogue Health */
export const catalogueHealth = () =>
  call<Rows>('GET', `/v1/catalogue/health`);

/** Catalogue Kinds */
export const catalogueKinds = () =>
  call<Rows>('GET', `/v1/catalogue/kinds`);

/** Catalogue Search */
export const catalogueSearch = (query: { q: string; limit?: number }) =>
  call<Rows>('GET', `/v1/catalogue/search`, query);

/** Cs List */
export const csList = () =>
  call<Rows>('GET', `/v1/change-sets`);

/** Cs Open */
export const csOpen = (body: ChangeSetOpen) =>
  call<ChangeSetRef>('POST', `/v1/change-sets`, undefined, body);

/** Cs Preview */
export const csPreview = (cs: string) =>
  call<Record<string, unknown>>('GET', `/v1/change-sets/${encodeURIComponent(cs)}`);

/** Cs Apply */
export const csApply = (cs: string) =>
  call<Commit>('POST', `/v1/change-sets/${encodeURIComponent(cs)}/apply`);

/** Cs Approve */
export const csApprove = (cs: string, body: ChangeSetApprove) =>
  call<ChangeSetRef>('POST', `/v1/change-sets/${encodeURIComponent(cs)}/approve`, undefined, body);

/** Cs Consumers */
export const csConsumers = (cs: string) =>
  call<Rows>('GET', `/v1/change-sets/${encodeURIComponent(cs)}/consumers`);

/** Cs Acknowledge */
export const csAcknowledge = (cs: string, item: number, check: string, query: { note?: string | null } = {}) =>
  call<Commit>('POST', `/v1/change-sets/${encodeURIComponent(cs)}/findings/${encodeURIComponent(item)}/${encodeURIComponent(check)}/acknowledge`, query);

/** Cs Stage */
export const csStage = (cs: string, body: ChangeItemStage) =>
  call<ChangeItemRef>('POST', `/v1/change-sets/${encodeURIComponent(cs)}/items`, undefined, body);

/** Cs Decide */
export const csDecide = (cs: string, item: number, body: ChangeItemDecide) =>
  call<ChangeItemRef>('POST', `/v1/change-sets/${encodeURIComponent(cs)}/items/${encodeURIComponent(item)}/decide`, undefined, body);

/** Model Stage */
export const modelStage = (cs: string, body: ModelStage) =>
  call<ChangeItemRef>('POST', `/v1/change-sets/${encodeURIComponent(cs)}/model`, undefined, body);

/** Cs Stage Op */
export const csStageOp = (cs: string, body: ChangeOpStage) =>
  call<Record<string, unknown>>('POST', `/v1/change-sets/${encodeURIComponent(cs)}/operations`, undefined, body);

/** Cs Submit */
export const csSubmit = (cs: string) =>
  call<ChangeSetRef>('POST', `/v1/change-sets/${encodeURIComponent(cs)}/submit`);

/** Changes */
export const changes = (query: { after?: number; limit?: number } = {}) =>
  call<Rows>('GET', `/v1/changes`, query);

/** Consumer Run */
export const consumerRun = (consumer: string) =>
  call<Record<string, unknown>>('POST', `/v1/consumers/${encodeURIComponent(consumer)}/runs`);

/** Dev Sign In */
export const devSignIn = (body: SignIn) =>
  call<Person>('POST', `/v1/dev/sign-in`, undefined, body);

/** Member Page */
export const memberPage = (dimension: string, code: string, query: { date?: string | null } = {}) =>
  call<Record<string, unknown>>('GET', `/v1/dimensions/${encodeURIComponent(dimension)}/members/${encodeURIComponent(code)}`, query);

/** Explain */
export const explain = (query: { scenario: string; period: string; cell: string; cut?: number | null; limit?: number }) =>
  call<Rows>('GET', `/v1/explain`, query);

/** Explain Received */
export const explainReceived = (query: { scenario: string; period: string; cell: string }) =>
  call<Record<string, unknown>>('GET', `/v1/explain-received`, query);

/** File Mappings */
export const fileMappings = () =>
  call<Record<string, unknown>>('GET', `/v1/file-mappings`);

/** Change File Mappings */
export const changeFileMappings = (body: FileMappings) =>
  call<Record<string, unknown>>('POST', `/v1/file-mappings`, undefined, body);

/** End File Mapping */
export const endFileMapping = (body: FileMappingKey) =>
  call<Record<string, unknown>>('POST', `/v1/file-mappings/end`, undefined, body);

/** Read Grid */
export const readGrid = (grid: string, query: { params?: string; sort?: string; page?: number; page_size?: number | null } = {}) =>
  call<GridPage>('GET', `/v1/grids/${encodeURIComponent(grid)}`, query);

/** Adjust Preview */
export const adjustPreview = (grid: string, body: AdjustPreview) =>
  call<Record<string, unknown>>('POST', `/v1/grids/${encodeURIComponent(grid)}/adjust-preview`, undefined, body);

/** Submit Cells */
export const submitCells = (grid: string, body: SubmitCells) =>
  call<Commit>('POST', `/v1/grids/${encodeURIComponent(grid)}/cells`, undefined, body);

/** Spread Preview */
export const spreadPreview = (grid: string, body: SpreadPreview) =>
  call<Record<string, unknown>>('POST', `/v1/grids/${encodeURIComponent(grid)}/spread-preview`, undefined, body);

/** Submit */
export const submit = (grid: string, body: SubmitForm) =>
  call<Commit>('POST', `/v1/grids/${encodeURIComponent(grid)}/submit`, undefined, body);

/** Grid View */
export const gridView = (grid: string, body: GridView) =>
  call<GridPageV2>('POST', `/v1/grids/${encodeURIComponent(grid)}/view`, undefined, body);

/** Health */
export const health = () =>
  call<Record<string, unknown>>('GET', `/v1/health`);

/** Library */
export const library = () =>
  call<Record<string, unknown>>('GET', `/v1/library`);

/** Create Dimension */
export const createDimension = (body: NewDimension) =>
  call<Record<string, unknown>>('POST', `/v1/library/dimensions`, undefined, body);

/** Link Dimension */
export const linkDimension = (body: DimensionLink) =>
  call<Record<string, unknown>>('POST', `/v1/library/links`, undefined, body);

/** Me */
export const me = () =>
  call<Person>('GET', `/v1/me`);

/** Set Label Set */
export const setLabelSet = (query: { set?: string | null } = {}) =>
  call<unknown>('PUT', `/v1/me/label-set`, query);

/** Members */
export const members = (query: { dimension: string; parent?: string | null; search?: string | null; hierarchy?: string | null; labels?: string | null; date?: string | null }) =>
  call<Rows>('GET', `/v1/members`, query);

/** Member Match */
export const memberMatch = (query: { dimension: string; code?: string | null; name?: string | null; system?: string | null; key?: string | null; date?: string | null }) =>
  call<Rows>('GET', `/v1/members/match`, query);

/** Member Select */
export const memberSelect = (query: { dimension: string; expr: string; date?: string | null; hierarchy?: string | null }) =>
  call<Rows>('GET', `/v1/members/select`, query);

/** Model */
export const model = () =>
  call<Record<string, unknown>>('GET', `/v1/model`);

/** Model Document */
export const modelDocument = (model: string) =>
  call<Record<string, unknown>>('GET', `/v1/models/${encodeURIComponent(model)}`);

/** My Issues */
export const myIssues = () =>
  call<Rows>('GET', `/v1/my-issues`);

/** Sign Out */
export const signOut = () =>
  call<Record<string, unknown>>('POST', `/v1/sign-out`);

/** Structure Dimensions */
export const structureDimensions = (query: { date?: string | null } = {}) =>
  call<Record<string, unknown>[]>('GET', `/v1/structure/dimensions`, query);

/** Tree Compare */
export const treeCompare = (tree: string, query: { from: string; to: string; tx?: number | null }) =>
  call<Rows>('GET', `/v1/trees/${encodeURIComponent(tree)}/compare`, query);

/** Tree Export */
export const treeExport = (tree: string, query: { date?: string | null; tx?: number | null; labels?: string | null; layout?: string; format?: string } = {}) =>
  call<unknown>('GET', `/v1/trees/${encodeURIComponent(tree)}/export`, query);

/** Tree Import */
export const treeImport = (tree: string, body: TreeImport) =>
  call<Record<string, unknown>>('POST', `/v1/trees/${encodeURIComponent(tree)}/import`, undefined, body);

/** Cert Diff */
export const certDiff = (tree: string, root: string) =>
  call<Rows>('GET', `/v1/trees/${encodeURIComponent(tree)}/members/${encodeURIComponent(root)}/certification`);

/** Certify */
export const certify = (tree: string, root: string, query: { answer: string; note?: string | null }) =>
  call<Record<string, unknown>>('POST', `/v1/trees/${encodeURIComponent(tree)}/members/${encodeURIComponent(root)}/certification`, query);

/** Valid Members */
export const validMembers = (query: { period: string; dimension: string; cell: string }) =>
  call<Rows>('GET', `/v1/valid-members`, query);
