// Writes the typed client for the gateway from api/openapi.json (the one HTTP contract; never hand-write a request or
// response type, .claude/rules/api.md). Usage: node gen_client.mjs <openapi.json> <out.ts> [--check]
import { readFileSync, writeFileSync, existsSync } from 'node:fs';
const [, , src, out, flag] = process.argv;
const spec = JSON.parse(readFileSync(src, 'utf8'));
const ref = (r) => r.split('/').pop();
const ts = (s) => {
  if (!s) return 'unknown';
  if (s.$ref) return ref(s.$ref);
  if (s.anyOf) return s.anyOf.map(ts).join(' | ');
  if (s.enum) return s.enum.map((v) => JSON.stringify(v)).join(' | ');
  switch (s.type) {
    case 'string': return 'string';
    case 'integer': case 'number': return 'number';
    case 'boolean': return 'boolean';
    case 'null': return 'null';
    case 'array': { const t = ts(s.items); return (t.includes(" | ") ? `(${t})` : t) + "[]"; }
    case 'object':
      if (s.properties) {
        const req = new Set(s.required || []);
        return `{ ${Object.entries(s.properties).map(([k, v]) => `${JSON.stringify(k)}${req.has(k) ? '' : '?'}: ${ts(v)}`).join('; ')} }`;
      }
      return s.additionalProperties && s.additionalProperties !== true ? `Record<string, ${ts(s.additionalProperties)}>` : 'Record<string, unknown>';
    default: return 'unknown';
  }
};
let o = '// Generated from api/openapi.json by scripts/gen_client.mjs. Do not edit.\n\n';
for (const [name, s] of Object.entries(spec.components?.schemas || {})) o += `export type ${name} = ${ts(s)};\n`;
o += `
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
`;
const camel = (s) => s.replace(/[_-](\w)/g, (_, c) => c.toUpperCase());
for (const [path, ops] of Object.entries(spec.paths)) {
  for (const [method, op] of Object.entries(ops)) {
    const ps = op.parameters || [];
    const pathP = ps.filter((p) => p.in === 'path'), queryP = ps.filter((p) => p.in === 'query');
    const resp = op.responses?.['200']?.content?.['application/json']?.schema;
    const body = op.requestBody?.content?.['application/json']?.schema;
    const args = [...pathP.map((p) => `${camel(p.name)}: ${ts(p.schema)}`)];
    if (queryP.length) args.push(`query: { ${queryP.map((p) => `${p.name}${p.required ? '' : '?'}: ${ts(p.schema)}`).join('; ')} }${queryP.some((p) => p.required) ? '' : ' = {}'}`);
    if (body) args.push(`body: ${ts(body)}`);
    const url = '`' + path.replace(/\{(\w+)\}/g, (_, n) => '${encodeURIComponent(' + camel(n) + ')}') + '`';
    o += `\n/** ${(op.summary || '').replace(/\*\//g, '')} */\nexport const ${camel(op.operationId.replace(/_v1_.*$/, '').replace(/_(get|post)$/, ''))} = (${args.join(', ')}) =>\n  call<${ts(resp)}>('${method.toUpperCase()}', ${url}${queryP.length ? ', query' : body ? ', undefined' : ''}${body ? ', body' : ''});\n`;
  }
}
if (flag === '--check') {
  if (!existsSync(out) || readFileSync(out, 'utf8') !== o) { console.error(`${out} is not what ${src} generates: run npm run gen`); process.exit(1); }
} else writeFileSync(out, o);
