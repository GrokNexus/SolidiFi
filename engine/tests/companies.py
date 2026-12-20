"""The four companies: outlines (master data any company has), extension master data and their own activity.
Test data only. The platform code and the default are shared and unchanged across all four."""
import sys; sys.path.insert(0, __import__('os').environ.get('UL_ROOT', '.'))
from packs import oil_gas, meta_like, apple_like, anthropic_like

# ---------------------------------------------------------------- oil and gas
OIL = dict(entities=[('Upstream_Holdings', 'USD', None, 1, 'full', 'Corporate'), ('US_Onshore', 'USD', 'Upstream_Holdings', 1, 'full', 'North_America'),
                     ('Canada_Oilsands', 'CAD', 'Upstream_Holdings', 1, 'full', 'North_America'),
                     ('North_Sea_AS', 'NOK', 'Upstream_Holdings', 0.6, 'full', 'International')],
           locations={'NA': ['HOUSTON', 'MIDLAND', 'CALGARY'], 'EU': ['STAVANGER']}, ccs_per_entity=3, positions_per_cc=3,
           products={'North_America': ['CRUDE', 'NGL'], 'International': ['GAS']}, ic=[('US_Onshore', 'Canada_Oilsands')],
           dividends=[('North_Sea_AS', 3, 'Upstream_Holdings', 4_000_000_00)], holding={'Upstream_Holdings': True},
           empty_ccs=['CC_North_Sea_AS_02'])
OIL_ASSETS = {'US_Onshore': [('WELL_PB_001', 'PERMIAN_A', 'PERMIAN', {'PARTNER_A': 0.75, 'PARTNER_B': 0.25}),
                             ('WELL_PB_002', 'PERMIAN_A', 'PERMIAN', {'PARTNER_A': 0.5, 'PARTNER_C': 0.5}),
                             ('WELL_EF_001', 'EAGLE_FORD', 'GULF', {'PARTNER_B': 1})],
              'Canada_Oilsands': [('PAD_ATH_01', 'ATHABASCA', 'WCSB', {'PARTNER_A': 1})],
              'North_Sea_AS': [('PLATFORM_JOH', 'JOHAN', 'NORTH_SEA', {'PARTNER_B': 0.4, 'PARTNER_C': 0.6})]}
OIL_AFES = {'AFE_26_001': 'WELL_PB_001', 'AFE_26_002': 'WELL_PB_002', 'AFE_26_003': 'PAD_ATH_01', 'AFE_26_004': 'PLATFORM_JOH'}
OIL_AFE_ENT = {'AFE_26_001': 'US_Onshore', 'AFE_26_002': 'US_Onshore', 'AFE_26_003': 'Canada_Oilsands', 'AFE_26_004': 'North_Sea_AS'}
def oil_master():
    m = oil_gas.master(OIL_ASSETS)
    for ent, assets in OIL_ASSETS.items():   # each entity's first CC is its field-overhead CC, spread over its assets by production
        m['links'] += [{'type': 'overhead_asset', 'from': f'CC_{ent}_00', 'to': a[0]} for a in assets]
    m['members']['AFE'] = list(OIL_AFES)
    m['members']['Crew'] = ['CREW_PERMIAN', 'CREW_ROVING', 'CREW_ATHABASCA']
    m['principals'] = [{'name': 'Ops_Lead_Permian'}, {'name': 'Ops_Lead_Canada'}]
    m['links'] += [{'type': 'afe_asset', 'from': a, 'to': w} for a, w in OIL_AFES.items()]
    m['links'] += [{'type': 'crew_field', 'from': 'CREW_PERMIAN', 'to': 'PERMIAN_A'},
                   {'type': 'crew_field', 'from': 'CREW_ROVING', 'to': 'PERMIAN_A', 'weight': 0.6},
                   {'type': 'crew_field', 'from': 'CREW_ROVING', 'to': 'EAGLE_FORD', 'weight': 0.4},
                   {'type': 'crew_field', 'from': 'CREW_ATHABASCA', 'to': 'ATHABASCA'}]
    m['links'] += [{'type': 'operator_of_record', 'from': w, 'to': 'Ops_Lead_Permian'} for w in ('WELL_PB_001', 'WELL_PB_002', 'WELL_EF_001')]
    m['links'] += [{'type': 'operator_of_record', 'from': 'PAD_ATH_01', 'to': 'Ops_Lead_Canada'}]
    # WELL_PB_002 flows through WELL_PB_001's pad facility
    m['links'] += [{'type': 'asset_tie_in', 'from': 'WELL_PB_002', 'to': 'WELL_PB_001'}]
    return m
def oil_hook(g, e):
    r = g.r
    for p in g.per:
        for ent, assets in OIL_ASSETS.items():
            k = 1 if g.cur[ent] == 'JPY' else 100
            g.jrn(ent, p[0], ('Other_Opex', {'dims': {'CostCentre': f'CC_{ent}_00'}}), 'Payables', r.randint(50, 150) * 1000 * k)
            for a, f, b, wi in assets:
                g.jrn(ent, p[0], ('Lease_Operating_Expense', {'dims': {'Asset': a}}), 'Payables', r.randint(100, 400) * 1000 * k)
                g.jrn(ent, p[0], ('Depletion', {'dims': {'Asset': a}}), 'Accumulated_Depletion', r.randint(50, 200) * 1000 * k)
                g.jrn(ent, p[0], ('ARO_Accretion', {'dims': {'Asset': a}}), 'Asset_Retirement_Obligation', r.randint(1, 9) * 1000 * k)
                g.post(ent, 'BOE_Produced', r.randint(20, 90) * 1000 * 100, p[0], dims={'Asset': a})
    for afe, well in OIL_AFES.items():          # drilling capex on each AFE, carrying the asset the AFE builds
        g.jrn(OIL_AFE_ENT[afe], g.per[1][0], ('Oil_Gas_Properties', {'dims': {'AFE': afe, 'Asset': well}}), 'Payables', 2_500_000_00)
OIL_PLANTS = [dict(kind='raw', args=dict(ent='Canada_Oilsands', acc='Lease_Operating_Expense', amt=77_000_00, pid=None, dims={'Asset': 'WELL_PB_002'})),
              dict(kind='raw', args=dict(ent='Canada_Oilsands', acc='Payables', amt=-77_000_00, pid=None)),
              # capex on AFE_26_001 booked to the wrong well
              dict(kind='raw', args=dict(ent='US_Onshore', acc='Oil_Gas_Properties', amt=310_000_00, pid=None, dims={'AFE': 'AFE_26_001', 'Asset': 'WELL_EF_001'})),
              dict(kind='raw', args=dict(ent='US_Onshore', acc='Payables', amt=-310_000_00, pid=None)),
              # pay booked on a cost centre with no positions; a JV partner's billing booked on an intercompany account
              dict(kind='payroll_no_staff', entity='North_Sea_AS', cc='CC_North_Sea_AS_02'),
              dict(kind='ic_not_group', entity='US_Onshore', cp='PARTNER_A')]

# ---------------------------------------------------------------- consumer internet
META = dict(entities=[('Platforms_Inc', 'USD', None, 1, 'full', 'Family_of_Apps'), ('Platforms_Ireland', 'EUR', 'Platforms_Inc', 1, 'full', 'Family_of_Apps'),
                      ('Platforms_Singapore', 'SGD', 'Platforms_Inc', 1, 'full', 'Family_of_Apps'), ('Platforms_India', 'INR', 'Platforms_Singapore', 0.9, 'full', 'Family_of_Apps'),
                      ('Reality_Devices', 'USD', 'Platforms_Inc', 1, 'full', 'Reality_Labs')],
            locations={'US': ['MENLO_PARK', 'PRINEVILLE'], 'EMEA': ['DUBLIN', 'LULEA'], 'APAC': ['SINGAPORE', 'HYDERABAD']},
            ccs_per_entity=4, positions_per_cc=4, products={'Family_of_Apps': ['ADS_FEED', 'ADS_STORIES'], 'Reality_Labs': ['HEADSET']},
            ic=[('Platforms_Ireland', 'Platforms_Inc'), ('Platforms_India', 'Platforms_Singapore'), ('Platforms_Inc', 'Reality_Devices')],
            dividends=[('Platforms_India', 4, 'Platforms_Singapore', 30_000_000_00)], empty_ccs=['CC_Reality_Devices_03'])
META_MARKETS = {'MKT_US': 'US', 'MKT_DE': 'EMEA', 'MKT_IE': 'EMEA', 'MKT_IN': 'APAC', 'MKT_SG': 'APAC'}
META_APPS = {'FEED_APP': 'Family_of_Apps', 'PHOTO_APP': 'Family_of_Apps', 'CHAT_APP': 'Family_of_Apps', 'VR_PLATFORM': 'Reality_Labs'}
def meta_master():
    links = [{'type': 'app_segment', 'from': a, 'to': s} for a, s in META_APPS.items()]
    links += [{'type': 'dc_location', 'from': 'DC_PRINEVILLE', 'to': 'PRINEVILLE'}, {'type': 'dc_location', 'from': 'DC_LULEA', 'to': 'LULEA'},
              {'type': 'cc_datacenter', 'from': 'CC_Platforms_Inc_00', 'to': 'DC_PRINEVILLE'}, {'type': 'cc_datacenter', 'from': 'CC_Platforms_Ireland_00', 'to': 'DC_LULEA'}]
    for cc in ('CC_Platforms_Inc_00', 'CC_Platforms_Ireland_00'):
        links += [{'type': 'infra_app', 'from': cc, 'to': a} for a in META_APPS]
    # reciprocal services in Platforms_Inc: IT (01) and HR (02) serve each other and the product CCs
    links += [{'type': 'cc_allocation', 'from': 'CC_Platforms_Inc_01', 'to': 'CC_Platforms_Inc_02', 'weight': 0.2},
              {'type': 'cc_allocation', 'from': 'CC_Platforms_Inc_01', 'to': 'CC_Platforms_Inc_03', 'weight': 0.8},
              {'type': 'cc_allocation', 'from': 'CC_Platforms_Inc_02', 'to': 'CC_Platforms_Inc_01', 'weight': 0.1},
              {'type': 'cc_allocation', 'from': 'CC_Platforms_Inc_02', 'to': 'CC_Platforms_Inc_03', 'weight': 0.9}]
    links += [{'type': 'admarket_region', 'from': k, 'to': v} for k, v in META_MARKETS.items()]
    # engineers in CC_Platforms_Inc_03 (positions 13 to 16) across product teams, one of them split
    links += [{'type': 'position_team', 'from': 'POS_000013', 'to': 'TEAM_FEED'},
              {'type': 'position_team', 'from': 'POS_000014', 'to': 'TEAM_FEED', 'weight': 0.5},
              {'type': 'position_team', 'from': 'POS_000014', 'to': 'TEAM_ADS', 'weight': 0.5},
              {'type': 'position_team', 'from': 'POS_000015', 'to': 'TEAM_ADS'}, {'type': 'position_team', 'from': 'POS_000016', 'to': 'TEAM_VR'}]
    links += [{'type': 'capitalised_from', 'from': 'FEED_APP', 'to': 'PRJ_FEED_RANKING'}, {'type': 'capitalised_from', 'from': 'VR_PLATFORM', 'to': 'PRJ_VR_OS'},
              {'type': 'capitalised_from', 'from': 'PHOTO_APP', 'to': 'PRJ_FEED_RANKING'}]
    return {'members': {'App': list(META_APPS), 'DataCenter': ['DC_PRINEVILLE', 'DC_LULEA'], 'AdMarket': list(META_MARKETS),
                        'ProductTeam': ['TEAM_FEED', 'TEAM_ADS', 'TEAM_VR'], 'Project': ['PRJ_FEED_RANKING', 'PRJ_VR_OS'],
                        'Counterparty': [{'code': 'CUST_ADVERTISER_A', 'attrs': {'kind': 'customer'}}]},
            'trees': [{'type': 'app_rollup', 'tree': {'ALL_APPS': {'FOA': ['FEED_APP', 'PHOTO_APP', 'CHAT_APP'], 'RL': ['VR_PLATFORM']}}}], 'links': links}
def meta_hook(g, e):
    r = g.r
    for p in g.per:
        for ent in ('Platforms_Inc', 'Platforms_Ireland'):
            g.jrn(ent, p[0], ('Infrastructure_Cost', {'dims': {'CostCentre': f'CC_{ent}_00'}}), 'Payables', r.randint(800, 1600) * 1000 * 100)
        for i, a in enumerate(META_APPS):
            g.post('Platforms_Inc', 'Compute_Units', r.randint(10, 90) * 1000 * 100, p[0], dims={'App': a})
            if a != 'VR_PLATFORM':
                g.jrn('Platforms_Ireland', p[0], 'Receivables', ('Ad_Revenue', {'dims': {'App': a, 'AdMarket': sorted(META_MARKETS)[(p[0] + i) % 5]}}),
                      r.randint(1000, 5000) * 1000 * 100)
        g.jrn('Reality_Devices', p[0], 'Receivables', ('Hardware_Revenue', {'dims': {'App': 'VR_PLATFORM'}}), r.randint(100, 400) * 1000 * 100)
        for cc in ('CC_Platforms_Inc_01', 'CC_Platforms_Inc_02'):
            g.jrn('Platforms_Inc', p[0], ('Other_Opex', {'dims': {'CostCentre': cc}}), 'Payables', r.randint(100, 300) * 1000 * 100)
META_PLANTS = [dict(kind='te_wrong_cc', entity='Platforms_Ireland', cc='CC_Platforms_Ireland_02', position='POS_000020'),
               dict(kind='payroll_wrong_cc', entity='Platforms_Inc', cc='CC_Platforms_Inc_03', position='POS_000002'),
               dict(kind='payroll_no_staff', entity='Reality_Devices', cc='CC_Reality_Devices_03'),
               dict(kind='ic_not_group', entity='Platforms_Ireland', cp='CUST_ADVERTISER_A'),
               dict(kind='ic_not_group', entity='Platforms_Singapore', cp='IC_Platforms_Singapore')]

# ---------------------------------------------------------------- consumer hardware
APPLE = dict(entities=[('Devices_Inc', 'USD', None, 1, 'full', 'Americas'), ('Devices_Europe', 'EUR', 'Devices_Inc', 1, 'full', 'Europe'),
                       ('Devices_Japan', 'JPY', 'Devices_Inc', 1, 'full', 'Japan'), ('Devices_Canada', 'CAD', 'Devices_Inc', 1, 'full', 'Americas'),
                       ('Retail_Brazil', 'BRL', 'Devices_Inc', 0.7, 'full', 'Americas')],
             locations={'AMER': ['CUPERTINO', 'NEW_YORK', 'TORONTO', 'SAO_PAULO'], 'EUROPE': ['CORK', 'LONDON'], 'JAPAN': ['TOKYO']},
             ccs_per_entity=4, positions_per_cc=3,
             products={'Americas': ['PHONE_A_128', 'PHONE_A_256', 'LAPTOP_14'], 'Europe': ['TABLET_11'], 'Japan': ['WATCH_45']},
             ic=[('Devices_Inc', 'Devices_Europe'), ('Devices_Inc', 'Devices_Japan'), ('Devices_Inc', 'Devices_Canada'), ('Devices_Inc', 'Retail_Brazil')],
             dividends=[('Devices_Japan', 5, 'Devices_Inc', 2_000_000_000)], empty_ccs=['CC_Devices_Canada_03'],
             missing_controls=[('Devices_Japan', 'Receivables')])
APPLE_STORES = {'STORE_5TH_AVE': ('NEW_YORK', 'CC_Devices_Inc_03'), 'STORE_REGENT_ST': ('LONDON', 'CC_Devices_Europe_03'),
                'STORE_GINZA': ('TOKYO', 'CC_Devices_Japan_03')}
SKUS = ['PHONE_A_128', 'PHONE_A_256', 'LAPTOP_14', 'TABLET_11', 'WATCH_45']
def apple_master():
    links = []
    for st, (loc, cc) in APPLE_STORES.items():
        links += [{'type': 'store_channel', 'from': st, 'to': 'RETAIL'}, {'type': 'store_location', 'from': st, 'to': loc},
                  {'type': 'store_cc', 'from': st, 'to': cc}]
    links += [{'type': 'procurement_sku', 'from': 'CC_Devices_Inc_00', 'to': s} for s in SKUS]
    links += [{'type': 'rule_after', 'from': 'supply_plan', 'to': 'demand_plan'}]
    return {'members': {'Store': list(APPLE_STORES)}, 'links': links}
def apple_hook(g, e):
    r = g.r
    cc_loc = {}
    for ltid, f, q, t, pr, w, props, stg in e.links(g.per[0][4]):
        if e.ltype_code.get(ltid) == 'cc_location':
            cc_loc[e.code[f]] = e.code[t]
    for p in g.per:
        g.jrn('Devices_Inc', p[0], ('Component_Cost', {'dims': {'CostCentre': 'CC_Devices_Inc_00', 'Location': cc_loc['CC_Devices_Inc_00']}}), 'Payables', r.randint(5000, 9000) * 1000 * 100)
        for sku in SKUS:
            g.post('Devices_Inc', 'Units_Shipped', r.randint(10, 200) * 1000 * 100, p[0], dims={'Product': sku})
            for ch in ('DIRECT_ONLINE', 'RETAIL', 'CARRIER'):
                g.jrn('Devices_Inc', p[0], 'Receivables', ('Hardware_Sales', {'dims': {'Product': sku, 'Channel': ch}}), r.randint(500, 3000) * 1000 * 100)
        for st, (loc, cc) in APPLE_STORES.items():
            ent = cc[3:].rsplit('_', 1)[0]
            k = 1 if g.cur[ent] == 'JPY' else 100
            g.jrn(ent, p[0], ('Rent', {'dims': {'CostCentre': cc, 'Location': cc_loc[cc]}}), 'Payables', r.randint(200, 600) * 1000 * k)
APPLE_PLANTS = [dict(kind='raw', args=dict(ent='Devices_Europe', acc='Rent', amt=55_000_00, pid=None, dims={'CostCentre': 'CC_Devices_Europe_03', 'Location': 'CORK'})),
                dict(kind='raw', args=dict(ent='Devices_Europe', acc='Payables', amt=-55_000_00, pid=None)),
                dict(kind='payroll_no_staff', entity='Devices_Canada', cc='CC_Devices_Canada_03'),
                dict(kind='ic_not_group', entity='Devices_Inc', cp='VEND_ASSEMBLER_A')]

# ---------------------------------------------------------------- AI models
ANTH = dict(entities=[('AI_Lab_PBC', 'USD', None, 1, 'full', 'AI_Platform'), ('AI_Lab_UK', 'GBP', 'AI_Lab_PBC', 1, 'full', 'AI_Platform'),
                      ('AI_Lab_Ireland', 'EUR', 'AI_Lab_PBC', 1, 'full', 'AI_Platform'), ('AI_Lab_Japan', 'JPY', 'AI_Lab_PBC', 1, 'full', 'AI_Platform')],
            locations={'US': ['SAN_FRANCISCO', 'SEATTLE', 'IOWA_DC'], 'EU': ['LONDON', 'DUBLIN'], 'APAC': ['TOKYO']},
            ccs_per_entity=4, positions_per_cc=4, products={'AI_Platform': ['API', 'CONSUMER_APP', 'ENTERPRISE']},
            ic=[('AI_Lab_PBC', 'AI_Lab_UK'), ('AI_Lab_PBC', 'AI_Lab_Ireland'), ('AI_Lab_PBC', 'AI_Lab_Japan')], empty_ccs=['CC_AI_Lab_Japan_03'])
ANTH_CUSTOMERS = {'CUST_001': 'TIER_ENTERPRISE', 'CUST_002': 'TIER_ENTERPRISE', 'CUST_003': 'TIER_SCALE', 'CUST_004': 'TIER_SCALE',
                  'CUST_005': 'TIER_BUILD', 'CUST_006': None}     # CUST_006 has no tier: a planted finding
MODELS = {'MODEL_L': 'API', 'MODEL_M': 'API', 'MODEL_S': 'CONSUMER_APP', 'MODEL_RESEARCH': 'ENTERPRISE'}
CLUSTERS = {'CL_IOWA': 'IOWA_DC', 'CL_OREGON': 'SEATTLE', 'CL_EU': 'DUBLIN'}
PAIRS = [('CL_IOWA', 'MODEL_L'), ('CL_IOWA', 'MODEL_M'), ('CL_IOWA', 'MODEL_RESEARCH'), ('CL_OREGON', 'MODEL_M'), ('CL_OREGON', 'MODEL_S'),
         ('CL_EU', 'MODEL_S'), ('CL_EU', 'MODEL_L')]
def anth_master():
    links = [{'type': 'model_product', 'from': m, 'to': p} for m, p in MODELS.items()]
    links += [{'type': 'cluster_location', 'from': c, 'to': l} for c, l in CLUSTERS.items()]
    links += [{'type': 'cc_cluster', 'from': 'CC_AI_Lab_PBC_00', 'to': c, 'weight': w} for c, w in (('CL_IOWA', 0.5), ('CL_OREGON', 0.3), ('CL_EU', 0.2))]
    links += [{'type': 'cluster_model', 'from': c, 'to': m} for c, m in PAIRS]
    links += [{'type': 'customer_tier', 'from': c, 'to': tr} for c, tr in ANTH_CUSTOMERS.items() if tr]
    # researchers in CC_AI_Lab_PBC_01 (positions 5 to 8) across training runs, one of them split
    links += [{'type': 'researcher_run', 'from': 'POS_000005', 'to': 'RUN_L_PRETRAIN'},
              {'type': 'researcher_run', 'from': 'POS_000006', 'to': 'RUN_L_PRETRAIN', 'weight': 0.7},
              {'type': 'researcher_run', 'from': 'POS_000006', 'to': 'RUN_M_POSTTRAIN', 'weight': 0.3},
              {'type': 'researcher_run', 'from': 'POS_000007', 'to': 'RUN_M_POSTTRAIN'}]
    links += [{'type': 'compute_requester', 'from': c, 'to': 'Infra_Lead'} for c in CLUSTERS]
    links += [{'type': 'compute_approver', 'from': 'CL_IOWA', 'to': 'Compute_Approver'}, {'type': 'compute_approver', 'from': 'CL_OREGON', 'to': 'Compute_Approver'},
              {'type': 'compute_approver', 'from': 'CL_EU', 'to': 'Infra_Lead'}]       # planted: the requester approves her own spend
    links += [{'type': 'run_needs_cluster', 'from': 'RUN_L_PRETRAIN', 'to': 'CL_IOWA'}, {'type': 'run_needs_cluster', 'from': 'RUN_M_POSTTRAIN', 'to': 'CL_OREGON'}]
    return {'principals': [{'name': 'Infra_Lead'}, {'name': 'Compute_Approver'}],
            'members': {'Model': list(MODELS), 'Cluster': list(CLUSTERS), 'Project': ['RUN_L_PRETRAIN', 'RUN_M_POSTTRAIN'],
                        'Counterparty': [{'code': c, 'attrs': {'kind': 'customer'}} for c in ANTH_CUSTOMERS]},
            'trees': [{'type': 'model_family', 'tree': {'ALL_MODELS': {'FRONTIER': ['MODEL_L', 'MODEL_M', 'MODEL_S'], 'RESEARCH': ['MODEL_RESEARCH']}}}],
            'links': links + [{'type': 'project_model', 'from': 'RUN_L_PRETRAIN', 'to': 'MODEL_L'}, {'type': 'project_model', 'from': 'RUN_M_POSTTRAIN', 'to': 'MODEL_M'}]}
def anth_hook(g, e):
    r = g.r
    for p in g.per:
        g.jrn('AI_Lab_PBC', p[0], ('Compute_Cost', {'dims': {'CostCentre': 'CC_AI_Lab_PBC_00'}}), 'Payables', r.randint(20000, 40000) * 1000 * 100)
        for c in CLUSTERS:
            g.jrn('AI_Lab_PBC', p[0], ('Compute_Cost', {'dims': {'Cluster': c}}), 'Payables', r.randint(5000, 15000) * 1000 * 100)
        for c, m in PAIRS:
            g.post('AI_Lab_PBC', 'GPU_Hours', r.randint(100, 900) * 1000 * 100, p[0], dims={'Cluster': c, 'Model': m})
        for m, prod in MODELS.items():
            if m != 'MODEL_RESEARCH':
                g.jrn('AI_Lab_PBC', p[0], 'Receivables', ('API_Revenue', {'dims': {'Model': m, 'Product': prod}}), r.randint(3000, 9000) * 1000 * 100)
        for i, cust in enumerate(ANTH_CUSTOMERS):     # API usage by customer, for usage by tier
            g.post('AI_Lab_PBC', 'API_Tokens', (i + 1) * 1_000_000_00, p[0], cp=cust, dims={'Model': 'MODEL_M'})
ANTH_PLANTS = [dict(kind='raw', args=dict(ent='AI_Lab_PBC', acc='GPU_Hours', amt=12_345_00, pid=None, dims={'Cluster': 'CL_EU', 'Model': 'MODEL_RESEARCH'})),
               dict(kind='payroll_no_staff', entity='AI_Lab_Japan', cc='CC_AI_Lab_Japan_03'),
               dict(kind='ic_not_group', entity='AI_Lab_UK', cp='CUST_003')]

COMPANIES = {
    'oil_gas': dict(outline=OIL, ext=oil_gas.EXT, master=oil_master, hook=oil_hook, plants=OIL_PLANTS, total='TOTAL',
                    expect=[('declared_vs_observed', 'asset_operator', 'WELL_PB_002 -> Canada_Oilsands'),
                            ('declared_vs_observed', 'afe_asset', 'AFE_26_001 -> WELL_EF_001'),
                            ('observed_needs_link', 'payroll_has_positions', 'CC_North_Sea_AS_02'),
                            ('observed_needs_link', 'ic_partner_is_group_entity', 'PARTNER_A')],
                    rates={'USD': 1, 'CAD': '0.74', 'NOK': '0.094'}),
    'meta_like': dict(outline=META, ext=meta_like.EXT, master=meta_master, hook=meta_hook, plants=META_PLANTS, total='TOTAL',
                      expect=[('declared_vs_observed', 'position_cc', 'POS_000020 -> CC_Platforms_Ireland_02'),
                              ('declared_vs_observed', 'position_cc', 'POS_000002 -> CC_Platforms_Inc_03'),
                              ('observed_needs_link', 'payroll_has_positions', 'CC_Reality_Devices_03'),
                              ('observed_needs_link', 'ic_partner_is_group_entity', 'CUST_ADVERTISER_A'),
                              ('observed_needs_link', 'ic_partner_is_group_entity', 'IC_Platforms_Singapore in Platforms_Singapore')]),
    'apple_like': dict(outline=APPLE, ext=apple_like.EXT, master=apple_master, hook=apple_hook, plants=APPLE_PLANTS, total='TOTAL',
                       expect=[('declared_vs_observed', 'cc_location', 'CC_Devices_Europe_03 -> CORK'),
                               ('observed_needs_link', 'payroll_has_positions', 'CC_Devices_Canada_03'),
                               ('observed_needs_link', 'ic_partner_is_group_entity', 'VEND_ASSEMBLER_A'),
                               ('covered', 'key_accounts_controlled', 'Receivables x Devices_Japan')]),
    'anthropic_like': dict(outline=ANTH, ext=anthropic_like.EXT, master=anth_master, hook=anth_hook, plants=ANTH_PLANTS, total='TOTAL',
                           expect=[('declared_vs_observed', 'cluster_model', 'CL_EU -> MODEL_RESEARCH'),
                                   ('observed_needs_link', 'payroll_has_positions', 'CC_AI_Lab_Japan_03'),
                                   ('observed_needs_link', 'ic_partner_is_group_entity', 'CUST_003'),
                                   ('segregation_of_duties', 'compute_spend_sod', 'CL_EU'),
                                   ('attr_requires_link', 'customers_have_tier', 'CUST_006')]),
}
