import re, sys
src, out, stamp = sys.argv[1], sys.argv[2], sys.argv[3]
txt = open(src).read()
parts = re.split(r'^-- ==== part: (\S+) ====\n', txt, flags=re.M)
blocks = [(parts[i], parts[i + 1]) for i in range(1, len(parts), 2)]
rows, body = [], []
for name, sql in blocks:
    sql = sql.rstrip('\n')
    tables = []
    for m in re.finditer(r'^\s*create (?:unlogged )?table (?:if not exists )?([\w.]+)', sql, flags=re.M | re.I):
        if m.group(1) not in tables: tables.append(m.group(1))
    funcs = sorted(set(m.group(1) for m in re.finditer(r'create (?:or replace )?function ([\w.]+)\s*\(', sql, flags=re.I)))
    rows.append(f'| {name} | {len(tables)} | {len(funcs)} |')
    body += [f'## {name}', '']
    if tables: body += ['**Tables:** ' + ', '.join(f'`{t}`' for t in tables), '']
    if funcs: body += ['**Functions:** ' + ', '.join(f'`{f}`' for f in funcs), '']
    body += ['```sql', sql, '```', '']
head = open(out).read().split('\n## Contents')[0].split('\n')
head[2] = stamp
open(out, 'w').write('\n'.join(head) + '\n## Contents\n\n| Part | Tables | Functions |\n|---|---|---|\n' + '\n'.join(rows) + '\n\n' + '\n'.join(body))
