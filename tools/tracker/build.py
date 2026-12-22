import re, csv, json
import os; R = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..')
L=open(os.path.join(R, 'docs/design/platform-v3.md')).read().split('\n')
def w(name, cols, rows):
    with open(name,'w',newline='') as f:
        x=csv.writer(f); x.writerow(cols); [x.writerow([r.get(c,'') for c in cols]) for r in rows]
    print(name, len(rows))

# ---------- decisions
fix={'3a':'Break checks on records: basis, price, line edit','3c':'Step acquisition at fair value; a partial sale that keeps control goes to equity',
'8':'MDM is integral; everything connected at schema level','8a':'The structure graph lives in Postgres as the single source',
'11':'Universal default that works on day one; extensions never edit the core','13':'CFA = cash flow adjustments; CTA = currency translation adjustments',
'16':'Your scenarios: workforce chain, T&E misbooking, plan grain, process gaps, reports, AI requirements','18':'Three core changes from the company builds absorbed into the default',
'19':'One consolidation engine, compiled from the link table','23':'Exact variance explanation: volume, structure, closing and average rate',
'26':'Consolidation journals drafted from the engine as proposals','36':'Payroll and intercompany checks written as definitions of one engine',
'37':'Four-company examples built by extension only','46':'Pillar Two per jurisdiction (core computation)','49':'Price, volume, mix split of revenue',
'50':'Emissions, scopes 1 to 3','55':'Claims written only under a live, unsealed commit','58':'One rounding rule: half to even',
'61':'Actuals only by load or approved, balanced journal','64':'Sensitivity hides the grain, never the money','67':'Access exceptions on top of responsibility links',
'73':'Platform checks run when a proposal is made and when it is approved','25':'Essbase-to-vNext config builder','15':'The 20 platform scenarios',
'52':'Onboarding from ERP and HR files','56':'Keys the v2 draft left out','63':'Least privilege on the way in','65':'Drill-through to every claim behind a cell',
'66':'Allocate and post in one call','68':'One insert per submission','69':'Ten custom dimension slots, d1 to d10','74':'Valid plan input combinations come from the links',
'75':'Cross-model contracts between five plan models','76':'Typed rule language, compiled into the engine','84':'Grids, server side',
'21':'Consolidated read runs inception to date; prior years close on read','22':'Unrealised profit on stock bought from a group company',
'24':'A narrative may only cite the attribution table','28':'The database recomputes the builder reconciliation itself',
'45':'Functional currency change and hyperinflation as entity events','59':'A number read through the API carries the claims behind it',
'53':'Who is calling comes from the database login','57':"A claim's sensitivity can be raised, never lowered",'33':'What a change triggers is declared per semantic',
'10':'About 10 core semantics and one typed link table','2':'Consolidation entries: engine output while working, stored only in the snapshot',
'1':'Storage follows version state; working values computed on read','62':'A fence between closing a period and posting into it'}
def area(n):
    k=int(re.match(r'\d+',n).group())
    if n in('14b','14c'): return 'Security & API'
    if k in(1,5,6,8,9,10,11,12,14,15,16,17,18,20,33,34,35,36,37,38,39,56,58,59,60,61,62,65,66,68,69): return 'Core ledger & master data'
    if k in(2,3,4,7,13,19,21,22,40,41,42,43,45,46,47,48,49,50,82,85): return 'Consolidation & close'
    if 23<=k<=32 or 70<=k<=73: return 'AI'
    if k in(44,74,75,76,77,78): return 'Planning & contracts'
    if k in(52,79): return 'Data integration'
    if k in(53,54,55,57,63,64,67): return 'Security & API'
    if k in(51,80,81,83): return 'Publication & deployment'
    if k in(84,87,88,90,91,92,93): return 'UI & grids'
    if k in(86,89): return 'Security & API'
    if k==94: return 'Consolidation & close'
    return 'Core ledger & master data'
def batch(n):
    k=int(re.match(r'\d+',n).group())
    for lo,hi,b in [(1,22,'Dec 18 foundation'),(23,32,'Dec 18 AI layer'),(33,39,'Dec 18 coverage gaps'),(40,52,'Dec 18 open items'),(53,61,'Dec 19 schema v6 review'),(62,69,'Dec 19 schema v7 review'),(70,73,'Dec 19 AI proposals'),(74,74,'Dec 19 plan combinations'),(75,84,'Dec 19 capability gaps'),(85,85,'Dec 19 faster read'),(86,91,'Dec 19 interface gaps'),(92,94,'Dec 20 UX review defects')]:
        if lo<=k<=hi: return b
dec=[]
_d0=L.index('## 3. Decision log'); _d1=[i for i,l in enumerate(L) if l.startswith('## 4.')][0]
for l in L[_d0:_d1]:
    if l.startswith('| ') and not l.startswith('|---'):
        c=[x.strip() for x in l.strip().strip('|').split('|')]
        if not re.match(r'\d', c[0]): continue
        n=c[0]; t=re.sub(r'`','',c[1]); t=re.sub(r'\s*\((your|from|the last)[^)]*\)','',t)
        s=fix.get(n, re.split(r'(?<=[a-z0-9\)])[.;:] ',t)[0])
        st=c[-1].replace('`','')
        word='Built, untested' if st.startswith('Built, untested') else 'Done' if st.startswith(('Done','6 Done')) else 'Partial' if st.startswith(('Partial','Mixed')) else 'Not yet' if st.startswith('Not yet') else 'Rule' if st.startswith('Rule') else st
        note=re.sub(r'^(Built, untested|Done|Partial|Not yet|Rule|Mixed)[.:;,]?\s*','',st)
        if note.startswith('(') and note.endswith(')'): note=note[1:-1]
        if word=='Done' and st.startswith('6 Done'): note=st
        dec.append(dict(num=n,decision=s,area=area(n),batch=batch(n),status=word,note=note[:160]))
dec.append(dict(num='85',decision='Faster consolidated read: the operator applied in DuckDB, Postgres stays the record',area='Consolidation & close',batch='Dec 19 faster read',status='Building',note='Built and exact in the work copy; 3.7M read 3.1 to 3.7 s against 11.4 to 12.7 s. Not yet copied into the project folder'))
w('decisions.csv',['num','decision','area','batch','status','note'],dec)

# ---------- limits (section 12)
s=L.index('## 12. Weaknesses and open gaps'); e=[i for i,l in enumerate(L) if l.startswith('## 13.')][0]
lim=[]
amap={}
for a,ns in {'Consolidation & close':[1,2,3,6,7,10,12,14,24,25,27,29,30,31,33,34,37],
 'Core ledger & master data':[4,5,9,11,13,15,18,20,21,22,28,32,36,39,40,41,42,64],
 'Security & API':[38,44,68,70],'AI':[17,19,45,46,47],
 'Planning & contracts':[8,23,26,48,49,50,51,52,53,54,55,56,57,58],
 'Data integration':[35,43,59],'Publication & deployment':[60,61],'UI & grids':[62,69,71,72,73,74,75],'Testing & quality':[16,63,65,66,67,76]}.items():
    for n in ns: amap[n]=a
for l in L[s:e]:
    m=re.match(r'^(\d+)\. \*\*(.*?)\*\*(.*)',l)
    if not m: continue
    n=int(m.group(1)); head=m.group(2).replace('`',''); rest=m.group(3).replace('`','').strip()
    closed=bool(re.match(r'(Resolved|Fixed|Five engine defects found and fixed|Found and fixed)',head)) or n in(63,65)
    state='Closed' if closed else 'Open'
    if n==10: state='Being fixed'
    if n in(9,12,61,73,76): state='Waits on you'
    head=re.sub(r'^(Resolved|Fixed) 2026-12-1[89]:?\s*','',head).rstrip('.: ')
    if not head: head=re.split(r'(?<=[a-z0-9\)])[.;] ',rest)[0]
    head=head[0].upper()+head[1:]
    if n==12: head='No accountant has reviewed the records, the dividend check or the cash flow'
    if n==9: head='Graph database (Neo4j or AGE) not benchmarked'
    if n==61: head='Certified publication writes text rows; Parquet needs pyarrow'
    if n==10: head='The flow-split read takes 15 to 19 s at 3.7M claims'
    lim.append(dict(num=n,limit=head[:150],area=amap.get(n,'Core ledger & master data'),state=state))
w('limits.csv',['num','limit','area','state'],lim)

# ---------- scenarios (section 9)
s=L.index('## 9. The 20 platform scenarios'); sc=[]
for l in L[s:s+30]:
    m=re.match(r'^\| (\d+) \| (.*?) \| .* \| (.*?) \|$',l)
    if m:
        st=m.group(3).replace('`','')
        word='Done' if st.startswith('Done') else 'Partial'
        note=re.sub(r'^(Done|Partial)[:\s]*','',st).strip('() ')
        sc.append(dict(num=m.group(1),scenario=m.group(2),status=word,note=note[:160]))
w('scenarios.csv',['num','scenario','status','note'],sc)

# ---------- tests
ra=json.load(open(os.path.join(R, 'engine/results/run_all.json')))
desc={'t01':'Day one on the universal default, no configuration','t02':'Four companies built by extension (Anthropic-like, Apple-like, Meta-like, oil and gas)',
't03':'Reorg, acquisition, disposal and reclass change sets','t04':'Integrity, lifecycle and security','t05':'Scale: 50k cost centres, planted misbookings',
't06':'Regression against the consolidation benchmark','t07':'v3 records, snapshots, TB totals, as-was views','t08 L':'Flow split and cash flow at 3.7M claims',
't08 S M':'Flow split and cash flow, small and medium','t09':'Prior years, opening balances, restatement','t10':'Unrealised profit on group stock',
't11':'AI layer: attribution, narratives, Essbase builder, journals','t12':'Coverage gaps: triggers, calendar, lineage','t13':'Open items: merger, multi-GAAP, Pillar Two, ERP and HR, 10 more',
't14':'Ledger API (schema v6 items)','t15':'Schema v7 items: fence, privilege, drill-through','t16':'AI proposals: evidence, outcomes, capabilities',
't17':'Valid plan input combinations','t17 scale':'Plan combinations at 50k cost centres','t18':'Capability gaps: contracts, rules, forecast, promotion, grids'}
ts=[dict(test=t['test'],covers=desc.get(t['test'],''),result='Pass' if t['passed'] else 'Fail',seconds=t['seconds'],files=len(t['result_files']),run='Dec 19 11:41 UTC') for t in ra['tests']]
w('tests.csv',['test','covers','result','seconds','files','run'],ts)

# ---------- subsystems (18.2)
s=[i for i,l in enumerate(L) if l.startswith('### 18.2')][0]; sub=[]
for l in L[s:s+20]:
    m=re.match(r'^\| (.*?) \| (.*?) \| (.*?) \| (\d+(?:\.\d)?), \*\*(\d+(?:\.\d)?)\*\* \|',l)
    if m: sub.append(dict(subsystem=m.group(1),before=m.group(4),now=m.group(5),built=m.group(3)))
why={'Calculation Studio':'Rule language has no conditionals or allocation functions; evaluator is Python','Temporal Intelligence':'Rolling forecast seeds by carrying forward only',
'Financial Consolidation':'No accountant review, no real company year','Planning Intelligence':'Goal seeking solves one driver at a time; plan calc not measured at millions of cells',
'Data Integration':'Staging posts line by line; HR files not staged yet','Process Orchestration':'Workflows other than the close are declared only',
'Enterprise Metadata':'Not yet run on a real company','Grid Engine':'One column dimension, no hierarchy expansion, no screens yet',
'Variance Intelligence':'Not yet run on a real company','AI Intelligence':'No real language model behind it yet',
'Deployment Management':'Promotion moves definitions, not link types, trees or master data','Publication Engine':'Writes CSV because Parquet needs pyarrow',
'Cross-model contracts':'Database checks what stops a contract, not its amounts'}
for r in sub: r['holds_back']=why.get(r['subsystem'],'')
w('subsystems.csv',['subsystem','before','now','built','holds_back'],sub)

# ---------- review items (section 13 + pack flags)
s=L.index('## 13. What an accountant should check'); rv=[]
flags={7:'May be wrong',8:'May be wrong',9:'May be wrong',13:'May be wrong',17:'May be wrong',21:'May be wrong',24:'May be wrong',25:'May be wrong',10:'Judgement',11:'Judgement',18:'Judgement',22:'Judgement',23:'Judgement'}
for l in L[s:s+45]:
    m=re.match(r'^\| (\d+) \| (.*?) \| (.*?) \| (.*?) \|',l)
    if m:
        n=int(m.group(1)); a=re.sub(r'\s*\(judgment\)','',m.group(2))
        rv.append(dict(num=n,item=a,check=m.group(4).replace('`','')[:170],flag=flags.get(n,'Plain'),status='Waiting for a reviewer'))
w('review.csv',['num','item','check','flag','status'],rv)

# ---------- limit title overrides (rewrite limits.csv)
ov={3:'Two consolidation engines merged into one',4:'Ring check took 82 to 110 s at 50k cost centres',7:'Record kinds drafted, written and read by the engine',
11:'50k scale rerun on v3',13:'Engine SQL assumed the app role existed',14:'Five silent engine defects found by tests',16:'t06 rerun on the final engine',
17:'AI layer gaps: no language model wired in',19:'AI guard checks the owner only; clearance changes not approval-controlled',
27:'Entity events, proportionate and GAAP views run on the platform engine path only',32:'Vendor packs: no outside signature, no rollback',
33:'Intercompany disputes: no notification or escalation',36:'Some definitions that name an account read that account only',
40:'Coordinate registry, per-cell grants and slice rules left out on purpose',48:"Plan rules are derived, so a link type's meaning decides",
52:'ledger.valid_members tests every member of the dimension',53:'The database checks what stops a contract, not its amounts',
60:'Promotion moves definitions, not link types, trees or master data',63:'Headcount added into money totals; schema build raced itself',
21:"'Claims' and 'plans' in a preview are shown, never judged",39:"Some SQL functions still round half away from zero",
12:'No accountant has reviewed the records, the dividend check or the cash flow',24:'Entity merge inside consolidation',26:'Plan grain for any pair of dimensions'}
for r in lim:
    if r['num'] in ov: r['limit']=ov[r['num']]
w('limits.csv',['num','limit','area','state'],lim)

# ---------- work: the main grid
U='Dec 19 '
work=[
# area, item, status, owner, rating, next, blocker, updated, where, gate
('Platform','Platform foundation (one design: schema-v3.sql, platform-v3.md, one engine)','In progress','Claude','8','Reach 8.5: accountant review, one real company year, faster consolidated read','Two of the three steps wait on you',U+'05:43','platform-v3.md §15',''),
('Consolidation & close','Faster consolidated read (DuckDB path)','In progress','Claude','','Rerun every test through the new runner, copy into the project folder, log it','',U+'13:25','Thread: Speed up the vNext consolidated read','yes'),
('Consolidation & close','Accountant review of 26 consolidation treatments','Waits on you','Pentatope','','Pick a group consolidation reviewer (and a Pillar Two tax specialist) and send the pack','Needs a reviewer chosen',U+'11:05','docs/accountant-review-pack.md','yes'),
('Platform','Run one real company year through the platform','Waits on you','Pentatope','','Choose a company and share its ERP and HR extracts','Needs real data',U+'05:43','platform-v3.md §15','yes'),
('UI & grids','Platform UI design: Home and Opex plan screens','Waits on you','Pentatope','','Review the reworked Home and Opex plan, then extend the pattern to other screens','Waiting for your review',U+'13:19','Design canvas: Platform UI/UX design',''),
('Testing & quality','Rerun t07 and fix its as-was check','Waits on you','Pentatope','','Mark the task done','',U+'12:15','Thread: Rerun t07 and fix its as-was check',''),
('Core ledger & master data','Install Neo4j or AGE to benchmark a graph projection','Waits on you','Pentatope','','Say yes or not yet to the install','Install not approved',U+'Dec 18 23:55','platform-v3.md §12 item 9',''),
('Publication & deployment','Install pyarrow to test the Parquet snapshot export','Waits on you','Pentatope','','Say yes or not yet to the install','Install not approved',U+'Dec 18 23:55','platform-v3.md §12 item 61',''),
('Testing & quality','Test runner judges each test by its result files','Done','Claude','','','',U+'12:15','tests/run_all.py',''),
('Testing & quality','Full test suite on the project copy (t01 to t18, 20 runs)','Done','Claude','','Rerun after the DuckDB path is merged','',U+'11:41','link-model/results/run_all.json',''),
('Consolidation & close','Consolidation engine (one operator, records, IC, NCI, CTA, cash flow)','Done','Claude','8','Accountant review','',U+'05:43','platform-v3.md §18.2',''),
('Consolidation & close','Pillar Two beyond the core computation','Open','Claude','','GloBE adjustments, deferred tax recast, UTPR, safe harbours','Needs a tax specialist first',U+'05:43','platform-v3.md §12 item 29',''),
('Consolidation & close','Carve-out financial statements','Open','Claude','','Build statements for a carved-out part as a group of its own','',U+'05:43','platform-v3.md §12 item 37',''),
('Consolidation & close','Unrealised profit: deferred tax and margin by purchase layer','Open','Claude','','Decide after the accountant review (item 17)','',U+'05:43','platform-v3.md §12 item 3',''),
('Consolidation & close','Dividends paid up a chain of part-owned entities','Open','Claude','','Extend the dividend check beyond the direct owner','',U+'05:43','platform-v3.md §12 item 2',''),
('Consolidation & close','Variance intelligence','Done','Claude','8.5','','',U+'05:43','platform-v3.md §18.2',''),
('Consolidation & close','Process orchestration (close calendar, status, go-live checks)','Done','Claude','7.5','Workflows other than the close are declared only','',U+'05:43','platform-v3.md §18.2',''),
('Planning & contracts','Cross-model contracts (five models, six contracts)','Done','Claude','8','Database recompute of contract amounts','',U+'05:43','platform-v3.md §18.2',''),
('Planning & contracts','Calculation Studio (typed rule language)','Done','Claude','7','Add conditionals and allocation functions; measure plan calc at millions of cells','',U+'05:43','platform-v3.md §18.2',''),
('Planning & contracts','Planning intelligence (driver rules, goal seek)','Done','Claude','7','Goal seek with several drivers','',U+'05:43','platform-v3.md §18.2',''),
('Planning & contracts','Temporal intelligence (rolling forecast)','Done','Claude','7.5','Seed the forecast from a plan or trend, not only carry forward','',U+'05:43','platform-v3.md §18.2',''),
('Planning & contracts','Valid plan input combinations from the links','Done','Claude','7.5','Let a what-if carry its own change set','',U+'03:46','platform-v3.md §12 items 48 to 52',''),
('Data integration','Data integration (staging, ERP and HR onboarding)','Done','Claude','7','Rewrite reconciliation as joins for a million-line TB; stage HR files','Tested on synthetic files only',U+'05:43','platform-v3.md §12 items 35, 59',''),
('Core ledger & master data','Enterprise metadata (link model, universal default, 4 packs)','Done','Claude','8','','',U+'05:43','platform-v3.md §18.2',''),
('Security & API','Ledger API and security (schema v6 and v7 items)','Done','Claude','','Keep the platform service login away from people and tools','',U+'02:40','platform-v3.md §12 item 38',''),
('AI','AI layer (attribution, narratives, journals, proposals)','Done','Claude','6.5','Wire a real language model and test its narratives','No model connected yet',U+'05:43','platform-v3.md §16, §18.2',''),
('AI','Essbase-to-vNext config builder','Done','Claude','','Run one real Essbase outline and export through it','Needs a real Essbase export',U+'Dec 18 21:15','platform-v3.md §16.3',''),
('Publication & deployment','Deployment management (promotion dev to test to prod)','Done','Claude','7','Promote link types, trees and master data too','',U+'05:43','platform-v3.md §18.2',''),
('Publication & deployment','Publication engine (certified snapshot)','Done','Claude','7.5','Parquet export once pyarrow is installed','Install not approved',U+'05:43','platform-v3.md §18.2',''),
('UI & grids','Grid engine (server side)','Done','Claude','6.5','Hierarchy expansion and more than one column dimension','',U+'05:43','platform-v3.md §18.2',''),
('UI & grids','Fix the 3 schema defects from the UX review (decisions 92 to 94: variance missing and direction, work item due date)','Waits on you','Pentatope','','Say yes to installing psycopg, duckdb and numpy, then run the full suite','Built, untested: you said not yet to the install (Dec 20 02:36)','Dec 20 02:36','platform-v3.md §3 decisions 92 to 94, §12 items 73 to 76','yes'),
('UI & grids','Default better direction for balance sheet lines','Waits on you','Pentatope','','Keep no default (recommended) or default assets higher, liabilities lower','Your choice','Dec 20 02:25','platform-v3.md §12 item 73',''),
('Docs','Conversation log, both sides','In progress','Claude','','Appended every session','',U+'13:19','conversation.md',''),
('Docs','Update the snapshot design and v2 draft docs with the decisions','Parked','Pentatope','','v3 now holds the decisions','You said not yet',U+'Dec 18 12:01','docs/snapshot-design.md',''),
('Docs','This tracker','In progress','Claude','','Kept current in place as work moves','','Dec 20 02:40','Universal Ledger tracker',''),
]
cols=['id','area','item','status','owner','rating','next_step','blocker','updated','where','gate']
rows=[dict(zip(cols,[f'W{i+1:02d}',*r])) for i,r in enumerate(work)]
for r in rows: r['updated']=r['updated'].replace('Dec 19 Dec 18','Dec 18').replace('Dec 19 Dec 20','Dec 20')
w('work.csv',cols,rows)
