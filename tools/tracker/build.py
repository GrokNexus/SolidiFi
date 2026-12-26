import re, csv, json, sys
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
'1':'Storage follows version state; working values computed on read','62':'A fence between closing a period and posting into it',
'95':'A grid read is pinned to one commit','96':'A form save names the commit the screen read it at','97':'Every cell of a grid page has a state',
'98':'Rounding ties go by a stable key, never by position','99':'Currency scale in every translation','100':"Translation reads the scenario's rate set",
'101':'Silence made loud: missing rates, deep or looping hierarchies, CTA gaps raise','102':'Tenant, scope and clearance per transaction; timeouts',
'103':"A fiscal year's claim partitions exist before its first claim",'104':'Claims by id use an index; the schema rounds half to even',
'105':'The agent guard fails closed; a pack changes only what it may','106':'Tenant isolation whoever builds the schema',
'107':'Two people editing the same cells take turns','108':'Refusals carry a code and details a screen can act on',
'109':'A claim names members of the right dimensions','110':'An identity token works only in the transaction it was made for',
'111':'A calculation as at a commit reads everything as at that commit','112':'A calculated grid never shows figures older than its inputs',
'113':'Consolidated reads are bounded','114':'Limits on one request','115':'Schema changes come with a migration from day one',
'116':'Statistics after bulk loads, and structured engine logs',
'117':'Amounts in different units never add in a grid','118':'A structure change that widens its requester\'s access is refused at approval',
'119':'Rules that read each other in one month are a declared loop, solved to the cent','120':'An account mapping has to reproduce the past',
'121':'Detail a reader is not cleared for is totalled only as approved','122':'Calculated and consolidated figures are approved-only too',
'123':'Workforce group pay is approved-only too',
'124':'The rule language has logic and maths','125':'The rule language reads time the way planners write it',
'126':'The rule language looks up and totals over a dimension','127':'The rule language allocates and has the planning finance functions',
'128':'A certified plan version can also be exported as one Parquet file',
'135':'A fact has five essentials: measure, value, unit, time, basis','136':'The platform stamps every fact: who, from where, recorded at',
'137':'Profiles declare the qualifiers and bases a measure needs','138':'Basis is one tree with fixed roots Observed and Projected',
'139':'Booked estimates are Observed with an estimate qualifier','140':'A new version is a full copy, from any basis, with an optional rule',
'141':'An approved version is frozen; a change is a copy','142':'Blends of bases are definitions, calculated on read',
'143':'Versions may differ in grain; variance at the shared grain','144':'Untouched working versions are archived; approved never deleted',
'145':'Variance is compare minus base, direction from the measure','146':'Basis stored as one integer; partitions by model, basis, period'}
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
    if k in(95,96,97,98,107,112): return 'UI & grids'
    if k in(99,100,101,113): return 'Consolidation & close'
    if k in(102,106,108,110,114): return 'Security & API'
    if k==105: return 'AI'
    if k==111: return 'Planning & contracts'
    if k==115: return 'Publication & deployment'
    if k==117: return 'UI & grids'
    if k in(118,121,122,123): return 'Security & API'
    if k==119: return 'Planning & contracts'
    if k==120: return 'Data integration'
    if 124<=k<=127: return 'Planning & contracts'
    if k==128: return 'Publication & deployment'
    return 'Core ledger & master data'
def batch(n):
    k=int(re.match(r'\d+',n).group())
    for lo,hi,b in [(1,22,'Dec 18 foundation'),(23,32,'Dec 18 AI layer'),(33,39,'Dec 18 coverage gaps'),(40,52,'Dec 18 open items'),(53,61,'Dec 19 schema v6 review'),(62,69,'Dec 19 schema v7 review'),(70,73,'Dec 19 AI proposals'),(74,74,'Dec 19 plan combinations'),(75,84,'Dec 19 capability gaps'),(85,85,'Dec 19 faster read'),(86,91,'Dec 19 interface gaps'),(92,94,'Dec 20 UX review defects'),(95,98,'Dec 22 R4 grid review'),(99,106,'Dec 24 Phase 0 safety fixes'),(107,116,'Dec 24 Phase 1 robustness'),(117,120,'Dec 24 v0.13 review'),(121,123,'Dec 25 hidden-detail leaks'),(124,127,'Dec 25 G0 rule language'),(128,128,'Dec 25 Parquet export'),(135,146,'Dec 26 data foundation')]:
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
if not any(d['num']=='85' for d in dec):   # decision 85 is in the log since it was built; this row only filled the gap before
    dec.append(dict(num='85',decision='Faster consolidated read: the operator applied in DuckDB, Postgres stays the record',area='Consolidation & close',batch='Dec 19 faster read',status='Building',note='Built and exact in the work copy; 3.7M read 3.1 to 3.7 s against 11.4 to 12.7 s. Not yet copied into the project folder'))
w('decisions.csv',['num','decision','area','batch','status','note'],dec)

# ---------- limits (section 12)
s=L.index('## 12. Weaknesses and open gaps'); e=[i for i,l in enumerate(L) if l.startswith('## 13.')][0]
lim=[]
amap={}
for a,ns in {'Consolidation & close':[1,2,3,6,7,10,12,14,24,25,27,29,30,31,33,34,37],
 'Core ledger & master data':[4,5,9,11,13,15,18,20,21,22,28,32,36,39,40,41,42,64],
 'Security & API':[38,44,68,70,78,79,82],'AI':[17,19,45,46,47],
 'Planning & contracts':[8,23,26,48,49,50,51,52,53,54,55,56,57,58,80,84],
 'Data integration':[35,43,59,81],'Publication & deployment':[60,61],'UI & grids':[62,69,71,72,73,74,75,77],'Testing & quality':[16,63,65,66,67,76]}.items():
    for n in ns: amap[n]=a
for l in L[s:e]:
    m=re.match(r'^(\d+)\. \*\*(.*?)\*\*(.*)',l)
    if not m: continue
    n=int(m.group(1)); head=m.group(2).replace('`',''); rest=m.group(3).replace('`','').strip()
    closed=bool(re.match(r'(Resolved|Closed|Fixed|Five engine defects found and fixed|Found and fixed)',head)) or n in(63,65)
    state='Closed' if closed else 'Open'
    if n==10: state='Being fixed'
    if n in(9,12,73,85): state='Waits on you'   # 85: the qualifiers discussion
    if n==78: state='Closed'          # decisions 121 to 123 (the subtraction leak)
    head=re.sub(r'^(Resolved|Closed|Fixed) 2026-12-[12][0-9]:?\s*','',head).rstrip('.: ')
    if not head: head=re.split(r'(?<=[a-z0-9\)])[.;] ',rest)[0]
    head=head[0].upper()+head[1:]
    if n==12: head='No accountant has reviewed the records, the dividend check or the cash flow'
    if n==9: head='Graph database (Neo4j or AGE) not benchmarked'
    if n==61: head='Snapshot parts and Parquet chunks are not written for a plan version (Parquet export done, decision 128)'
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
# From engine/results/run_all.json when a local full run left one (seconds and result files per test). Without it
# (engine/results/ is not committed), TRACKER_CI names a green CI run: every functional test in run_all.py's lanes is
# a pass from that run, and the scale runs (not in CI) keep their last row from tests.csv.
RA=os.path.join(R, 'engine/results/run_all.json')
desc={'t01':'Day one on the universal default, no configuration','t02':'Four companies built by extension (Anthropic-like, Apple-like, Meta-like, oil and gas)',
't03':'Reorg, acquisition, disposal and reclass change sets','t04':'Integrity, lifecycle and security','t05':'Scale: 50k cost centres, planted misbookings',
't06':'Regression against the consolidation benchmark','t07':'v3 records, snapshots, TB totals, as-was views','t08 L':'Flow split and cash flow at 3.7M claims',
't08 S M':'Flow split and cash flow, small and medium','t09':'Prior years, opening balances, restatement','t10':'Unrealised profit on group stock',
't11':'AI layer: attribution, narratives, Essbase builder, journals','t12':'Coverage gaps: triggers, calendar, lineage','t13':'Open items: merger, multi-GAAP, Pillar Two, ERP and HR, 10 more',
't14':'Ledger API (schema v6 items)','t15':'Schema v7 items: fence, privilege, drill-through','t16':'AI proposals: evidence, outcomes, capabilities',
't17':'Valid plan input combinations','t17 scale':'Plan combinations at 50k cost centres','t18':'Capability gaps: contracts, rules, forecast, promotion, grids',
't19':'Interface gaps: multi-column and TB grids, change feed, spread, cell types, decisions 92 to 98','t20':'Phase 0 and Phase 1: currency scale, rate sets, isolation, locks, member check, migrations',
't21':'v0.13 review: units, re-org access, rule loops, mapping proof; hidden detail only as approved (decisions 117 to 123)',
't22':'Rule language: logic, time, lookups, totals, allocate and finance (decisions 124 to 127)'}
if os.path.exists(RA):
    ra=json.load(open(RA)); when=ra.get('finished') or ra.get('started') or 'local run'
    ts=[dict(test=t['test'],covers=desc.get(t['test'],''),result='Pass' if t['passed'] else 'Fail',seconds=t['seconds'],files=len(t['result_files']),run=when) for t in ra['tests']]
else:
    ci=os.environ.get('TRACKER_CI')
    if not ci: sys.exit('no engine/results/run_all.json: run the tests, or set TRACKER_CI to the green CI run to report')
    sys.path.insert(0, os.path.join(R, 'engine', 'tests')); from run_all import LANES, SCALE
    old={r['test']:r for r in csv.DictReader(open('tests.csv'))} if os.path.exists('tests.csv') else {}
    ts=[dict(test=t,covers=desc.get(t,''),result='Pass',seconds='',files='',run=ci) for t in sorted(x for lane in LANES for x in lane)]
    ts+=[dict(old.get(' '.join(j)) or dict(test=' '.join(j),covers=desc.get(' '.join(j),''),result='Not run',seconds='',files='',run='')) for j in SCALE]
w('tests.csv',['test','covers','result','seconds','files','run'],ts)

# ---------- subsystems (18.2)
s=[i for i,l in enumerate(L) if l.startswith('### 18.2')][0]; sub=[]
for l in L[s:s+20]:
    m=re.match(r'^\| (.*?) \| (.*?) \| (.*?) \| (\d+(?:\.\d)?), \*\*(\d+(?:\.\d)?)\*\* \|',l)
    if m: sub.append(dict(subsystem=m.group(1),before=m.group(4),now=m.group(5),built=m.group(3)))
why={'Calculation Studio':'Evaluator is Python, cell by cell (set-based evaluator is G0.5); logic, time, lookups and allocate added in G0.1 to G0.4','Temporal Intelligence':'Rolling forecast seeds by carrying forward only',
'Financial Consolidation':'No accountant review, no real company year','Planning Intelligence':'Goal seeking solves one driver at a time; plan calc not measured at millions of cells',
'Data Integration':'Staging posts line by line; HR files not staged yet','Process Orchestration':'Workflows other than the close are declared only',
'Enterprise Metadata':'Not yet run on a real company','Grid Engine':'One column dimension, no hierarchy expansion, no screens yet',
'Variance Intelligence':'Not yet run on a real company','AI Intelligence':'No real language model behind it yet',
'Deployment Management':'Promotion moves definitions, not link types, trees or master data','Publication Engine':'Snapshot parts and Parquet chunks not written for a plan version',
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
('Platform','Platform foundation (one design: docs/design/platform-v3.md, db/parts, engine; decisions 1 to 128)','In progress','Claude','8','Reach 8.5: accountant review, one real company year','Both steps wait on you','Dec 24 18:45','platform-v3.md §15',''),
('Platform','One home for the design: the SolidiFi repo (the vNext channel copy frozen at Dec 20 with a pointer)','Done','Pentatope','','','','Dec 24 18:36','Branch claude/project-thread-s5v101',''),
('Consolidation & close','Faster consolidated read (DuckDB path, decision 85; bounded by 113)','Done','Claude','','','','Dec 24 02:58','platform-v3.md §3 decisions 85, 113',''),
('Consolidation & close','Accountant review of 26 consolidation treatments','Waits on you','Pentatope','','Pick a group consolidation reviewer (and a Pillar Two tax specialist) and send the pack','Needs a reviewer chosen',U+'11:05','docs/accountant-review-pack.md','yes'),
('Platform','Run one real company year through the platform','Waits on you','Pentatope','','Choose a company and share its ERP and HR extracts','Needs real data',U+'05:43','platform-v3.md §15','yes'),
('UI & grids','Platform UI design: Home and Opex plan screens','Waits on you','Pentatope','','Review the reworked Home and Opex plan, then extend the pattern to other screens','Waiting for your review',U+'13:19','Design canvas: Platform UI/UX design',''),
('Testing & quality','Rerun t07 and fix its as-was check','Waits on you','Pentatope','','Mark the task done','',U+'12:15','Thread: Rerun t07 and fix its as-was check',''),
('Core ledger & master data','Install Neo4j or AGE to benchmark a graph projection','Waits on you','Pentatope','','Say yes or not yet to the install','Install not approved',U+'Dec 18 23:55','platform-v3.md §12 item 9',''),
('Publication & deployment','Install pyarrow to test the Parquet snapshot export (also in CI)','Done','Claude','','','','Dec 25 22:50','platform-v3.md §3 decision 128; §12 item 61; t18 G',''),
('Testing & quality','Test runner judges each test by its result files','Done','Claude','','','',U+'12:15','tests/run_all.py',''),
('Testing & quality','Functional tests t01 to t22 in CI on every push','Done','Claude','','Scale runs (t05, t08, t17 scale) are not in CI: rerun them on the Phase 1 schema','','Dec 24 12:01','.github/workflows/ci.yml',''),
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
('Publication & deployment','Publication engine (certified snapshot)','Done','Claude','7.5','Write snapshot parts and Parquet chunks for a plan version','','Dec 25 22:50','platform-v3.md §18.2; decision 128',''),
('UI & grids','Grid engine (server side)','Done','Claude','6.5','Hierarchy expansion and more than one column dimension','',U+'05:43','platform-v3.md §18.2',''),
('UI & grids','Fix the 3 schema defects from the UX review (decisions 92 to 94: variance missing and direction, work item due date)','Done','Claude','','','','Dec 22 15:33','platform-v3.md §3 decisions 92 to 94',''),
('UI & grids','Grid changes from the R4 review (decisions 95 to 98: pinned reads, form read_at, cell states, stable ties)','Done','Claude','','','','Dec 22 16:49','platform-v3.md §3 decisions 95 to 98',''),
('Platform','Phase 0 safety fixes from the Dec 24 architecture review (decisions 99 to 106)','Done','Claude','','P0.10 lockfile and pinned actions, P0.11 licence','A lock tool and the licence choice','Dec 24 01:28','platform-v3.md §3 decisions 99 to 106; t20',''),
('Platform','Phase 1 robustness from the Dec 24 architecture review (decisions 107 to 116)','Done','Claude','','Gateway and web items P1.5 to P1.7, P1.9, P1.11, P1.17','Your yes on gateway and web tools; ADR 0007','Dec 24 11:49','platform-v3.md §3 decisions 107 to 116; t20',''),
('Platform','v0.13 review: four remaining fixes (units on reads, re-org access, declared circular rules, mapping proof)','Done','Claude','','','','Dec 24 22:10','platform-v3.md §3 decisions 117 to 120; t21',''),
('Security & API','Hidden detail totalled only as approved: ledger reads, calculated and consolidated figures, workforce group pay (decisions 121 to 123)','Done','Claude','','The platform check functions (section 12 item 82) still read live','','Dec 25 14:02','platform-v3.md §3 decisions 121 to 123; §12 items 78, 82; t21',''),
('Planning & contracts','Grid, design mode and formula gaps: G0.1 to G0.4 rule language (decisions 124 to 127)','Done','Claude','','G0.5 set-based incremental evaluator','','Dec 25 18:02','platform-v3.md §3 decisions 124 to 127; t22',''),
('UI & grids','Default better direction for balance sheet lines','Waits on you','Pentatope','','Keep no default (recommended) or default assets higher, liabilities lower','Your choice','Dec 20 02:25','platform-v3.md §12 item 73',''),
('Docs','Conversation log, both sides','In progress','Claude','','Appended every session','','Dec 25 19:30','conversation.md in the vNext channel',''),
('Docs','Update the snapshot design and v2 draft docs with the decisions','Parked','Pentatope','','v3 now holds the decisions','You said not yet',U+'Dec 18 12:01','docs/snapshot-design.md',''),
('Docs','This tracker','In progress','Claude','','Kept current in place as work moves; built from the repo (tools/tracker/build.py)','','Dec 25 19:30','Universal Ledger tracker',''),
]
cols=['id','area','item','status','owner','rating','next_step','blocker','updated','where','gate']
rows=[dict(zip(cols,[f'W{i+1:02d}',*r])) for i,r in enumerate(work)]
for r in rows: r['updated']=r['updated'].replace('Dec 19 Dec 18','Dec 18').replace('Dec 19 Dec 20','Dec 20')
w('work.csv',cols,rows)
