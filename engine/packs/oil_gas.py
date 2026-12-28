"""Upstream oil and gas, as an extension of the universal default. Declarations only: nothing here edits the
default or the core. New: wells/assets on d5, fields and basins, joint-venture working interests billed to
partners (JIB), field overhead allocated to assets by production, depletion and asset retirement obligations.
Also: AFEs (authorisations for expenditure) on d6, each mapped to the one asset it builds, with capex claims checked
against that mapping; field crews assigned across fields by share; the operator-of-record's accountable person as a
responsibility; and tie-ins (a well needs the facility it flows through) as dependencies."""

EXT = {
    # shipped by the vendor as a release (decision 51): installed on the default, extended by a tenant, upgraded by version
    'vendor_pack': {'code': 'oil_gas', 'version': 1, 'industry': 'Upstream oil and gas'},
    'units': [{'code': 'NOK', 'kind': 'currency', 'scale': 2}, {'code': 'BOE', 'kind': 'energy', 'scale': 2}],
    'dims': [{'code': 'Asset', 'role': 'custom', 'slot': 5}, {'code': 'Field', 'role': 'derived'}, {'code': 'Basin', 'role': 'derived'},
             {'code': 'AFE', 'role': 'custom', 'slot': 6}, {'code': 'Crew', 'role': 'derived'}],
    'members': {
        'Account': [
            {'code': 'Lease_Operating_Expense', 'class': 'expense', 'cf': 'operating'},
            {'code': 'Depletion', 'class': 'expense', 'cf': 'non_cash'},
            {'code': 'ARO_Accretion', 'class': 'expense', 'cf': 'non_cash'},
            {'code': 'Accumulated_Depletion', 'class': 'asset', 'cf': 'non_cash'},
            {'code': 'Oil_Gas_Properties', 'class': 'asset', 'cf': 'investing'},
            {'code': 'Asset_Retirement_Obligation', 'class': 'liability', 'cf': 'non_cash'},
            {'code': 'JIB_Receivable', 'class': 'asset', 'cf': 'operating'},
            {'code': 'BOE_Produced', 'class': 'statistical', 'measure': 'quantity', 'unit': 'BOE', 'time': 'flow'},
        ],
        'Counterparty': [{'code': c, 'attrs': {'kind': 'partner'}} for c in ('PARTNER_A', 'PARTNER_B', 'PARTNER_C')],
    },
    'link_types': [
        {'code': 'asset_rollup', 'semantic': 'hierarchy', 'from': 'Asset', 'to': 'Asset'},
        {'code': 'asset_field', 'semantic': 'mapping', 'from': 'Asset', 'to': 'Field', 'min_per_from': 1},
        {'code': 'field_basin', 'semantic': 'mapping', 'from': 'Field', 'to': 'Basin', 'min_per_from': 1},
        # the operator entity of each asset: costs booked on an asset in any other entity are misbookings
        {'code': 'asset_operator', 'semantic': 'mapping', 'from': 'Asset', 'to': 'Entity', 'min_per_from': 1,
         'observed': {'from': 'd5', 'to': 'entity_id'}, 'effects': ['journals', 'eliminations']},
        # joint venture: each asset's working interests, which must sum to 100%
        {'code': 'working_interest', 'semantic': 'allocation', 'from': 'Asset', 'to': 'Counterparty', 'weights': 'sum_to_one',
         'effects': ['allocations', 'journals']},
        # field overhead CCs spread to the assets they support, by production
        {'code': 'overhead_asset', 'driver_account': 'BOE_Produced', 'semantic': 'allocation', 'from': 'CostCentre', 'to': 'Asset', 'weights': 'driver',
         'effects': ['allocations']},
        # an AFE builds one asset: capex booked on an AFE carries that asset, or it is a misbooking
        {'code': 'afe_asset', 'semantic': 'mapping', 'from': 'AFE', 'to': 'Asset', 'min_per_from': 1, 'observed': {'from': 'd6', 'to': 'd5'}},
        # a field crew works across fields by share (assignment: shares sum to one at every date)
        {'code': 'crew_field', 'semantic': 'assignment', 'from': 'Crew', 'to': 'Field', 'min_per_from': 1},
        # the operator of record answers for an asset: the person accountable to partners and the regulator.
        # (Which company operates stays the asset_operator mapping above: a company is not a person.)
        {'code': 'operator_of_record', 'semantic': 'responsibility', 'from': 'Asset', 'to_kind': 'principal', 'max_per_from': 1},
        # a well needs the facility it flows through: shutting the facility in reaches every well tied into it
        {'code': 'asset_tie_in', 'semantic': 'dependency', 'from': 'Asset', 'to': 'Asset'},
    ],
    'trees': [{'type': 'account_rollup', 'tree': {'Operating_Expense': ['Lease_Operating_Expense', 'Depletion', 'ARO_Accretion'],
                                                    'Assets': ['Accumulated_Depletion', 'Oil_Gas_Properties', 'JIB_Receivable'],
                                                    'Liabilities': ['Asset_Retirement_Obligation'], 'STAT': ['BOE_Produced']}}],
    'definitions': [
        {'kind': 'allocation', 'code': 'field_overhead', 'link_type': 'overhead_asset', 'sender_col': 'd1', 'receiver_col': 'd5',
         'statement_class': ['expense'], 'exclude_accounts': ['Allocated_In', 'Allocated_Out']},
        # joint interest billing: an asset's costs, including the overhead it received, billed by working interest
        {'kind': 'allocation', 'code': 'jib', 'link_type': 'working_interest', 'sender_col': 'd5', 'receiver_col': 'counterparty_id',
         'statement_class': ['expense'], 'exclude_accounts': ['Allocated_In', 'Allocated_Out', 'Depletion', 'ARO_Accretion'],
         'inputs': ['field_overhead']},
    ],
}


def master(assets_by_entity):
    """assets_by_entity: {entity: [(asset, field, basin, {partner: share})]}"""
    m = {'Asset': [], 'Field': [], 'Basin': []}
    links, tree = [], {'ALL_ASSETS': {}}
    for ent, assets in assets_by_entity.items():
        tree['ALL_ASSETS']['AG_' + ent] = [a[0] for a in assets]
        for a, f, b, wi in assets:
            m['Asset'].append(a)
            if f not in m['Field']:
                m['Field'].append(f)
                links.append({'type': 'field_basin', 'from': f, 'to': b})
            if b not in m['Basin']:
                m['Basin'].append(b)
            links += [{'type': 'asset_field', 'from': a, 'to': f}, {'type': 'asset_operator', 'from': a, 'to': ent}]
            links += [{'type': 'working_interest', 'from': a, 'to': p, 'weight': w} for p, w in wi.items()]
    return {'members': m, 'trees': [{'type': 'asset_rollup', 'tree': tree}], 'links': links}

# decision 202: a meaning card on every measure and qualifier this pack adds (Pentatope's "Every measure", 2026-12-28)
EXT['meanings'] = [
    dict(dim='Account', code='Lease_Operating_Expense', description='Costs of running producing wells and leases: labour, power, chemicals, repairs', synonyms=['LOE', 'lifting cost', 'opex per well'], owner='Asset controller', example='Pump repairs on a Permian lease'),
    dict(dim='Account', code='Depletion', description='The charge for producing oil and gas reserves, by units of production', synonyms=['DD&A', 'unit of production depletion'], owner='Controller', example='Depletion on barrels produced in March'),
    dict(dim='Account', code='ARO_Accretion', description='The unwinding of the discount on asset retirement obligations', synonyms=['accretion expense'], owner='Controller', example='This month\'s accretion on plugging obligations'),
    dict(dim='Account', code='Accumulated_Depletion', description='Depletion charged to date on oil and gas properties; reduces their carrying value', synonyms=['acc depletion'], owner='Controller', example='Depletion to date on a field'),
    dict(dim='Account', code='Oil_Gas_Properties', description='Capitalised costs of acquiring, exploring and developing oil and gas properties', synonyms=['O&G properties', 'full cost pool', 'proved properties'], owner='Controller', example='Drilling costs of a new well'),
    dict(dim='Account', code='Asset_Retirement_Obligation', description='The discounted cost of plugging wells and restoring sites at the end of their lives', synonyms=['ARO', 'decommissioning provision'], owner='Controller', example='Plugging cost of a field\'s wells'),
    dict(dim='Account', code='JIB_Receivable', description='Amounts joint venture partners owe from joint interest billing', synonyms=['joint interest billing receivable', 'partner receivable'], owner='JV accounting lead', example='A partner\'s share of a well\'s costs billed this month'),
    dict(dim='Account', code='BOE_Produced', description='Production in barrels of oil equivalent (gas at 6 mcf to 1 barrel)', synonyms=['production', 'BOE', 'volumes'], owner='Production engineer', example='12,000 BOE produced in March'),
    dict(dimension='Asset', description='A producing or development asset, such as a lease or a well group, that costs and volumes are booked to', synonyms=['lease', 'well', 'property'], owner='Asset controller', example='Permian lease 14'),
    dict(dimension='AFE', description='An authorisation for expenditure: the approved budget of one drilling or capital project', synonyms=['authorization for expenditure', 'capital project'], owner='Asset controller', example='AFE for a new horizontal well'),
]
