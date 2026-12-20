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
