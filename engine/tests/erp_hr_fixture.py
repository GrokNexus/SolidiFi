"""A synthetic ERP and HR extract, for testing the ERP/HR onboarding builder (ulp/ai.py build_erp_hr_pack,
decision 52). NOT real ERP or HR data: every company, person, name and number is made up.

No ERP or HR system was available, so this writes what a migration team is usually handed, in the layouts those
exports come in (one CSV each, a header row, a first comment line saying the file is synthetic):
  companies.csv     company code, name, currency, parent company, owner's share
  coa.csv           chart of accounts: posting accounts and summary (rollup) accounts with their parent, the ERP's
                    account type (A asset, L liability, O owners' equity, R revenue, E expense) and an IC flag
  cost_centres.csv  cost centres and their summary nodes: company, parent, department type, location
  tb.csv            the trial balance: OPEN = balances at 2025-12-31, then each month's net activity, by company,
                    account, cost centre (P&L) and partner company (IC accounts); debit and credit in local currency
  rates.csv         month-end closing and month average rates to USD
  roster.csv        the HR roster: employee, position, company, cost centre, grade, FTE, start and end dates,
                    manager, location, annual salary
  payroll.csv       the payroll register: gross pay and employer costs per employee and month
What it exercises: four companies in three currencies, a second-level subsidiary owned 80% (NCI), intercompany
management fees billed in USD, an investment per subsidiary at the opening rate, ERP summary accounts two levels
deep, an account the builder cannot place by its name (6990 Sundry), a leaver and a joiner, and two planted
differences between payroll and the ledger: a bonus accrual booked in the ledger in May for cost centre 2200 that
payroll never paid, and a cost centre (4200 Support UK) whose wages are booked although no employee sits in it.
"""
import os, csv, random
from fractions import Fraction as F
from datetime import date

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, 'fixtures', 'erp_hr')
NOTE = '# SYNTHETIC test file: every company, person, name and number in it is made up\n'

COMPANIES = [('100', 'Halden Group Holdings Inc', 'USD', '', ''),
             ('200', 'Halden Products LLC', 'USD', '100', '1'),
             ('300', 'Halden Europa GmbH', 'EUR', '100', '1'),
             ('400', 'Halden Britannia Ltd', 'GBP', '300', '0.8')]
# account, description, type, summary, parent, ic
COA = [('9000', 'Trial balance', '', 'Y', '', 'N'),
       ('9100', 'Total assets', 'A', 'Y', '9000', 'N'), ('9200', 'Total liabilities', 'L', 'Y', '9000', 'N'),
       ('9300', 'Total equity', 'O', 'Y', '9000', 'N'), ('9400', 'Total revenue', 'R', 'Y', '9000', 'N'),
       ('9500', 'Total expenses', 'E', 'Y', '9000', 'N'), ('9510', 'Personnel costs', 'E', 'Y', '9500', 'N'),
       ('9520', 'Other operating costs', 'E', 'Y', '9500', 'N'), ('9530', 'Finance and tax', 'E', 'Y', '9500', 'N'),
       ('1000', 'Cash at bank', 'A', 'N', '9100', 'N'), ('1010', 'Petty cash', 'A', 'N', '9100', 'N'),
       ('1100', 'Trade debtors', 'A', 'N', '9100', 'N'), ('1150', 'Intercompany receivable', 'A', 'N', '9100', 'Y'),
       ('1200', 'Stock', 'A', 'N', '9100', 'N'), ('1500', 'Plant and machinery', 'A', 'N', '9100', 'N'),
       ('1550', 'Accumulated depreciation plant', 'A', 'N', '9100', 'N'),
       ('1600', 'Investment in subsidiaries', 'A', 'N', '9100', 'Y'),
       ('2000', 'Trade creditors', 'L', 'N', '9200', 'N'), ('2050', 'Intercompany payable', 'L', 'N', '9200', 'Y'),
       ('2100', 'Accrued wages and salaries', 'L', 'N', '9200', 'N'), ('2500', 'Bank loan', 'L', 'N', '9200', 'N'),
       ('3000', 'Share capital', 'O', 'N', '9300', 'N'), ('3100', 'Retained earnings', 'O', 'N', '9300', 'N'),
       ('4000', 'Product sales', 'R', 'N', '9400', 'N'), ('4100', 'Service fees', 'R', 'N', '9400', 'N'),
       ('4500', 'Intercompany management fees', 'R', 'N', '9400', 'Y'),
       ('5000', 'Cost of goods sold', 'E', 'N', '9520', 'N'),
       ('6000', 'Wages and salaries', 'E', 'N', '9510', 'N'), ('6010', 'Employer taxes and benefits', 'E', 'N', '9510', 'N'),
       ('6100', 'Office rent', 'E', 'N', '9520', 'N'), ('6200', 'Travel and subsistence', 'E', 'N', '9520', 'N'),
       ('6300', 'Depreciation charge', 'E', 'N', '9520', 'N'), ('6500', 'Intercompany management charges', 'E', 'N', '9520', 'Y'),
       ('6990', 'Sundry', 'E', 'N', '9520', 'N'),
       ('7000', 'Bank interest', 'E', 'N', '9530', 'N'), ('8000', 'Corporation tax', 'E', 'N', '9530', 'N')]
# cost centre, name, company, parent, department type, location ('' for summary nodes)
CCS = [('CC_ALL', 'All cost centres', '', '', '', ''),
       ('G100', 'Holdings', '', 'CC_ALL', '', ''), ('G200', 'Products', '', 'CC_ALL', '', ''),
       ('G300', 'Europa', '', 'CC_ALL', '', ''), ('G400', 'Britannia', '', 'G300', '', ''),
       ('1100', 'Group finance', '100', 'G100', 'Admin', 'Lakeport'),
       ('2100', 'Production', '200', 'G200', 'Manufacturing', 'Ridgefield'),
       ('2200', 'Sales Americas', '200', 'G200', 'Sales', 'Lakeport'),
       ('2300', 'Engineering', '200', 'G200', 'R&D', 'Ridgefield'),
       ('3100', 'Sales Europe', '300', 'G300', 'Sales', 'Altdorf'),
       ('3200', 'Engineering Europe', '300', 'G300', 'R&D', 'Altdorf'),
       ('4100', 'Sales UK', '400', 'G400', 'Sales', 'Kingsbridge'),
       ('4200', 'Support UK', '400', 'G400', 'Operations', 'Kingsbridge')]
MONTHS = ['2026-01', '2026-02', '2026-03', '2026-04', '2026-05', '2026-06']
FIRST = ['Avery', 'Jordan', 'Riley', 'Morgan', 'Casey', 'Quinn', 'Rowan', 'Sasha', 'Emery', 'Harper', 'Kai', 'Reese']
LAST = ['Arden', 'Bramley', 'Corwin', 'Dunmore', 'Ellery', 'Fenwick', 'Galloway', 'Hartwell', 'Ingram', 'Kestrel']
BONUS = ('2026-05', '2200', 500_000)          # cents booked in the ledger, never in payroll
RATES0 = {'EUR': F('1.08'), 'GBP': F('1.27')}


def month_bounds(m):
    y, mo = int(m[:4]), int(m[5:])
    end = date(y + (mo == 12), mo % 12 + 1, 1)
    return date(y, mo, 1), date.fromordinal(end.toordinal() - 1)


def write(out=OUT, seed=52):
    r = random.Random(seed)
    os.makedirs(out, exist_ok=True)

    def w(name, header, rows):
        with open(os.path.join(out, name), 'w', newline='') as fh:
            fh.write(NOTE)
            wr = csv.writer(fh, lineterminator='\n')
            wr.writerow(header)
            wr.writerows(rows)
    w('companies.csv', ['company', 'name', 'currency', 'parent', 'owner_share'], COMPANIES)
    w('coa.csv', ['account', 'description', 'type', 'summary', 'parent', 'intercompany'], COA)
    w('cost_centres.csv', ['cost_centre', 'name', 'company', 'parent', 'department', 'location'], CCS)
    cur = {c[0]: c[2] for c in COMPANIES}
    # ---- rates: a random walk from the year-end rate, average halfway between closings
    rates, close = [], {}
    for c, r0 in RATES0.items():
        prev = r0
        rates.append(('2025-12', c, 'USD', str(r0), str(r0)))
        close[(c, '2025-12')] = r0
        for m in MONTHS:
            nr = prev * F(1000 + r.randint(-25, 25), 1000)
            rates.append((m, c, 'USD', str(nr), str((prev + nr) / 2)))
            close[(c, m)] = nr
            avg = (prev + nr) / 2
            close[(c, m, 'avg')] = avg
            prev = nr
    w('rates.csv', ['period', 'from_currency', 'to_currency', 'closing', 'average'], [(a, b, c, f'{F(d):.6f}' if '/' in d else d, f'{F(e):.6f}' if '/' in e else e) for a, b, c, d, e in rates])
    # the rates as written (6 decimals) are the rates; read them back so the investment uses what the file says
    rd = {}
    for per, c, _, cl, av in [(a, b, c_, (f'{F(d):.6f}' if '/' in d else d), (f'{F(e):.6f}' if '/' in e else e)) for a, b, c_, d, e in rates]:
        rd[(c, per, 'closing')], rd[(c, per, 'average')] = F(cl), F(av)
    rate = lambda c, per, typ: F(1) if c == 'USD' else rd[(c, per, typ)]
    # ---- roster: 3 to 5 people in each staffed cost centre; Support UK (4200) has nobody
    roster, eid = [], 1000
    mgr = {}
    for cc, name, co, parent, dept, loc in CCS:
        if not co or cc == '4200':
            continue
        n = r.randint(3, 5)
        for i in range(n):
            eid += 1
            sal = r.randint(55, 180) * 1000 * 100 if cur[co] != 'GBP' else r.randint(45, 140) * 1000 * 100
            fte = '1' if r.random() > 0.15 else '0.5'
            start, end = '2019-06-01', ''
            roster.append(dict(employee_id=f'E{eid}', first_name=r.choice(FIRST), last_name=r.choice(LAST), company=co, cost_centre=cc,
                               position_id=f'P{eid}', job_title=('Manager' if i == 0 else 'Specialist') + ' ' + dept, grade=('G4' if i == 0 else r.choice(['G1', 'G2', 'G3'])),
                               fte=fte, start_date=start, end_date=end, manager_id='', location=loc, annual_salary=sal))
            if i == 0:
                mgr[cc] = f'E{eid}'
    for p in roster:
        if mgr.get(p['cost_centre']) != p['employee_id']:
            p['manager_id'] = mgr[p['cost_centre']]
    managers = set(mgr.values())
    leaver = next(p for p in roster if p['cost_centre'] == '2100' and p['employee_id'] not in managers)
    leaver['end_date'] = '2026-03-31'
    eid += 1
    roster.append(dict(employee_id=f'E{eid}', first_name='Sasha', last_name='Ingram', company='300', cost_centre='3200', position_id=f'P{eid}',
                       job_title='Specialist R&D', grade='G2', fte='1', start_date='2026-04-01', end_date='', manager_id=mgr['3200'],
                       location='Altdorf', annual_salary=7_200_000))
    hdr = ['employee_id', 'first_name', 'last_name', 'company', 'cost_centre', 'position_id', 'job_title', 'grade', 'fte',
           'start_date', 'end_date', 'manager_id', 'location', 'annual_salary']
    w('roster.csv', hdr, [[p[h] if h != 'annual_salary' else f"{p[h] / 100:.2f}" for h in hdr] for p in roster])
    # ---- payroll register
    payroll = []
    pay_cc = {}
    for m in MONTHS:
        a, b = month_bounds(m)
        for p in roster:
            if date.fromisoformat(p['start_date']) > b or (p['end_date'] and date.fromisoformat(p['end_date']) < a):
                continue
            gross = int(F(p['annual_salary']) * F(p['fte']) / 12)
            emp = int(F(gross) * F(12, 100))
            payroll.append((m, p['employee_id'], p['company'], p['cost_centre'], f'{gross / 100:.2f}', f'{emp / 100:.2f}'))
            k = (m, p['company'], p['cost_centre'])
            g0, e0 = pay_cc.get(k, (0, 0))
            pay_cc[k] = (g0 + gross, e0 + emp)
    w('payroll.csv', ['period', 'employee_id', 'company', 'cost_centre', 'gross_pay', 'employer_costs'], payroll)
    # ---- the trial balance: balanced journals, summed to one line per period, company, account, cost centre, partner
    tb = {}

    def post(per, co, acc, cents, cc='', partner=''):
        if cents:
            k = (per, co, acc, cc, partner)
            tb[k] = tb.get(k, 0) + cents
    # opening balances (balanced per company); each holding's investment = its share of the subsidiary's opening
    # equity at the year-end rate (goodwill only from rounding)
    eq = {}
    for co, _, c, parent, share in COMPANIES:
        k = 100
        sc, re_ = r.randint(50, 200) * 100_000 * k, r.randint(20, 120) * 100_000 * k
        eq[co] = sc + re_
        cash, ar, stock, ppe = (r.randint(30, 90) * 100_000 * k, r.randint(10, 60) * 100_000 * k, r.randint(5, 30) * 100_000 * k,
                                r.randint(50, 150) * 100_000 * k)
        ad, ap, acr = -ppe // 4, -r.randint(10, 40) * 100_000 * k, -r.randint(1, 5) * 100_000 * k
        lines = [('1000', cash), ('1010', 50_000), ('1100', ar), ('1200', stock), ('1500', ppe), ('1550', ad), ('2000', ap), ('2100', acr),
                 ('3000', -sc), ('3100', -re_)]
        for acc, v in lines:
            post('OPEN', co, acc, v)
        post('OPEN', co, '2500', -sum(v for _, v in lines))
    for co, _, c, parent, share in COMPANIES:
        if parent:
            v = int(F(eq[co]) * F(share) * rate(c, '2025-12', 'closing') / rate(cur[parent], '2025-12', 'closing')) // 100 * 100
            post('OPEN', parent, '1600', v, partner=co)
            post('OPEN', parent, '2500', -v)
    # monthly activity
    for m in MONTHS:
        for co, _, c, parent, share in COMPANIES:
            ccs = [x for x in CCS if x[2] == co]
            sales = [x[0] for x in ccs if x[4] == 'Sales'] or [x[0] for x in ccs][:1]
            for cc in sales:
                v = r.randint(200, 900) * 10_000 * 100 // 10
                post(m, co, '1100', v); post(m, co, '4000', -v, cc)
                cogs = int(F(v) * F(r.randint(40, 60), 100))
                post(m, co, '5000', cogs, cc); post(m, co, '1200', -cogs)
                s2 = r.randint(10, 90) * 10_000
                post(m, co, '1100', s2); post(m, co, '4100', -s2, cc)
            for cc in [x[0] for x in ccs]:
                g, e_ = pay_cc.get((m, co, cc), (0, 0))
                if cc == '4200':
                    g, e_ = 1_850_000, 222_000            # contractor-style wages: no one on the roster
                if (m, cc) == BONUS[:2]:
                    g += BONUS[2]
                post(m, co, '6000', g, cc); post(m, co, '6010', e_, cc); post(m, co, '2100', -(g + e_))
                paid = g + e_ - (BONUS[2] if (m, cc) == BONUS[:2] else 0)
                post(m, co, '2100', paid); post(m, co, '1000', -paid)
                for acc, lo, hi in (('6100', 20, 60), ('6200', 2, 15)):
                    v = r.randint(lo, hi) * 10_000
                    post(m, co, acc, v, cc); post(m, co, '1000', -v)
            v = r.randint(1, 9) * 10_000
            post(m, co, '6990', v, ccs[0][0]); post(m, co, '1000', -v)
            dep = r.randint(20, 80) * 10_000
            post(m, co, '6300', dep, ccs[0][0]); post(m, co, '1550', -dep)
            col = r.randint(150, 700) * 10_000 * 10
            post(m, co, '1000', col); post(m, co, '1100', -col)
            pay = r.randint(100, 400) * 10_000 * 10
            post(m, co, '2000', pay); post(m, co, '1000', -pay)
            buy = r.randint(100, 400) * 10_000 * 10
            post(m, co, '1200', buy); post(m, co, '2000', -buy)
            i = r.randint(5, 30) * 10_000
            post(m, co, '7000', i); post(m, co, '1000', -i)
            t = r.randint(10, 60) * 10_000
            post(m, co, '8000', t); post(m, co, '1000', -t)
        # the holding bills each direct subsidiary a USD management fee; the subsidiary books it at the month's average rate
        for co, _, c, parent, share in COMPANIES:
            if parent == '100':
                fee = r.randint(20, 60) * 100_000
                post(m, '100', '1150', fee, partner=co); post(m, '100', '4500', -fee, '1100', partner=co)
                loc = fee if c == 'USD' else int(F(fee) / rate(c, m, 'average'))
                post(m, co, '6500', loc, [x[0] for x in CCS if x[2] == co][0], partner='100'); post(m, co, '2050', -loc, partner='100')
    rows = []
    for (per, co, acc, cc, partner), v in sorted(tb.items(), key=lambda kv: (kv[0][0] != 'OPEN', kv[0])):
        rows.append((per, co, acc, cc, partner, f'{max(v, 0) / 100:.2f}', f'{max(-v, 0) / 100:.2f}', cur[co]))
    w('tb.csv', ['period', 'company', 'account', 'cost_centre', 'partner', 'debit', 'credit', 'currency'], rows)
    return out


if __name__ == '__main__':
    print(write())
