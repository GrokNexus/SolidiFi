"""Test-data builder: turns a compact company outline into master data (members and links) in the pack format.
Not platform code; it only writes what any company's own master data would contain."""
import random

FUNCS = ['Cost_of_Sales', 'Research_Development', 'Sales_Marketing', 'General_Admin', 'Operations']


def master(outline, seed=1):
    """outline = dict(
         entities=[(code, currency, investor or None, economic share, method, segment)],
         locations={region: [location, ...]},
         ccs_per_entity=n, positions_per_cc=n, products={segment: [product, ...]},
         ic_entities=True)"""
    rnd = random.Random(seed)
    m = {'Entity': [], 'Counterparty': [], 'CostCentre': [], 'Position': [], 'Person': [], 'Location': [], 'Region': [],
         'Segment': [], 'Product': [], 'ProfitCentre': [], 'Control': []}
    links, trees = [], []
    segs = sorted({e[5] for e in outline['entities']} | set(outline.get('products', {})))
    m['Segment'] = segs
    # entity rollup: segment nodes under TOTAL, entities under their segment node
    pending = set(outline.get('pending', ()))   # entities whose ownership and rollup place a change set will add (an acquisition)
    ent_tree = {'TOTAL': {('S_' + s): [e[0] for e in outline['entities'] if e[5] == s and e[0] not in pending]
                          for s in segs if any(e[5] == s for e in outline['entities'])}}
    trees.append({'type': 'entity_rollup', 'tree': ent_tree})
    for code, cur, inv, sh, meth, seg in outline['entities']:
        m['Entity'].append({'code': code, 'attrs': {'currency': cur}})
        m['Counterparty'].append({'code': 'IC_' + code, 'attrs': {'kind': 'intercompany'}})
        links.append({'type': 'counterparty_entity', 'from': 'IC_' + code, 'to': code})
        links.append({'type': 'entity_segment', 'from': code, 'to': seg})
    for code, cur, inv, sh, meth, seg in outline['entities']:
        if inv and code not in pending:
            links.append({'type': 'ownership', 'from': code, 'to': inv, 'weight': sh,
                          'props': {'method': meth, 'voting': sh}, 'from_date': outline.get('since', {}).get(code)})
    for reg, locs in outline['locations'].items():
        m['Region'].append(reg)
        for l in locs:
            m['Location'].append(l)
            links.append({'type': 'location_region', 'from': l, 'to': reg})
    # profit centres: one per segment, under a group node; every cost centre maps to its entity's segment's PC
    pc_tree = {'ALL_PC': []}
    for seg in segs:
        m['ProfitCentre'].append('PC_' + seg)
        pc_tree['ALL_PC'].append('PC_' + seg)
        links.append({'type': 'profit_centre_segment', 'from': 'PC_' + seg, 'to': seg})
    trees.append({'type': 'pc_rollup', 'tree': pc_tree})
    # controls over the default's key accounts, one per entity and account, in the process that covers the account
    missing = set(map(tuple, outline.get('missing_controls', ())))
    for code, cur, inv, sh, meth, seg in outline['entities']:
        for acc, proc, tag in (('Cash', 'Record_to_Report', 'CASH'), ('Receivables', 'Order_to_Cash', 'AR'),
                               ('Revenue', 'Order_to_Cash', 'REV'), ('Payables', 'Procure_to_Pay', 'AP')):
            if (code, acc) in missing:
                continue
            ctl = f'CTL_{code}_{tag}'
            m['Control'].append(ctl)
            links += [{'type': 'control_process', 'from': ctl, 'to': proc},
                      {'type': 'control_covers', 'from': ctl, 'to': acc, 'qualifier': code}]
    all_locs = [l for ls in outline['locations'].values() for l in ls]
    cc_tree = {'ALL_CC': {}}
    pn = 0
    for code, cur, inv, sh, meth, seg in outline['entities']:
        if outline.get('holding', {}).get(code):
            continue
        cc_tree['ALL_CC']['CCG_' + code] = []
        for i in range(outline['ccs_per_entity']):
            cc = f'CC_{code}_{i:02d}'
            f = FUNCS[i % len(FUNCS)]
            loc = rnd.choice(all_locs)
            m['CostCentre'].append(cc)
            cc_tree['ALL_CC']['CCG_' + code].append(cc)
            links += [{'type': 'cc_entity', 'from': cc, 'to': code}, {'type': 'cc_function', 'from': cc, 'to': f},
                      {'type': 'cc_location', 'from': cc, 'to': loc}, {'type': 'cc_profit_centre', 'from': cc, 'to': 'PC_' + seg}]
            if cc in outline.get('empty_ccs', ()):
                continue              # a cost centre with no positions (a new team, or a contractor pool)
            for j in range(outline['positions_per_cc']):
                pn += 1
                pos, per = f'POS_{pn:06d}', f'PER_{pn:06d}'
                m['Position'].append({'code': pos, 'attrs': {'grade': rnd.choice(['G1', 'G2', 'G3', 'G4'])}})
                m['Person'].append({'code': per, 'attrs': {'annual_pay': rnd.randint(60, 250) * 1000}})
                links += [{'type': 'position_cc', 'from': pos, 'to': cc, 'weight': 1},
                          {'type': 'position_location', 'from': pos, 'to': loc},
                          {'type': 'person_position', 'from': per, 'to': pos}]
    trees.append({'type': 'cc_rollup', 'tree': cc_tree})
    prod_tree = {'ALL_PRODUCTS': {}}
    for seg, prods in outline.get('products', {}).items():
        prod_tree['ALL_PRODUCTS']['PG_' + seg] = prods
        for p in prods:
            links.append({'type': 'product_segment', 'from': p, 'to': seg})
    if outline.get('products'):
        trees.append({'type': 'product_rollup', 'tree': prod_tree})
    loc_tree = {'WORLD': {('LR_' + r): ls for r, ls in outline['locations'].items()}}
    trees.append({'type': 'location_rollup', 'tree': loc_tree})
    # members first, then trees (which create rollup nodes), then links
    return {'members': {k: v for k, v in m.items() if v}, 'trees': trees, 'links': links}
