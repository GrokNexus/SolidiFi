"""A consumer-hardware and services company, as an extension of the universal default. Declarations only.
New: SKUs under the default product tree, sales channel on d5, retail stores (derived) mapped to channel and
location, Location promoted from derived to booked (d6) so store costs carry it, a declared-vs-observed check that
costs booked on a CC carry that CC's location, and component procurement allocated to SKUs by units shipped.
Also: customers and vendors as counterparties of the default's kinds, and a supply plan that must run after the
demand plan (two rule definitions joined by the default rule_after dependency)."""

EXT = {
    # shipped by the vendor as a release (decision 51): installed on the default, extended by a tenant, upgraded by version
    'vendor_pack': {'code': 'consumer_hardware', 'version': 1, 'industry': 'Consumer hardware'},
    'dims': [{'code': 'Channel', 'role': 'custom', 'slot': 5}, {'code': 'Store', 'role': 'derived'}],
    'promote': [{'dim': 'Location', 'slot': 6}],
    'members': {
        'Account': [
            {'code': 'Hardware_Sales', 'class': 'revenue', 'cf': 'operating'},
            {'code': 'Services_Revenue', 'class': 'revenue', 'cf': 'operating'},
            {'code': 'Component_Cost', 'class': 'expense', 'cf': 'operating'},
            {'code': 'Warranty_Provision', 'class': 'liability', 'cf': 'operating'},
            {'code': 'Warranty_Expense', 'class': 'expense', 'cf': 'operating'},
            {'code': 'Units_Shipped', 'class': 'statistical', 'measure': 'count', 'unit': 'EA', 'time': 'flow'},
        ],
        'Channel': ['DIRECT_ONLINE', 'RETAIL', 'CARRIER', 'RESELLER'],
        'Counterparty': [{'code': 'CUST_CARRIER_A', 'attrs': {'kind': 'customer'}}, {'code': 'CUST_RESELLER_B', 'attrs': {'kind': 'customer'}},
                         {'code': 'VEND_ASSEMBLER_A', 'attrs': {'kind': 'vendor'}}, {'code': 'VEND_CHIPS_B', 'attrs': {'kind': 'vendor'}}],
    },
    'link_types': [
        {'code': 'channel_rollup', 'semantic': 'hierarchy', 'from': 'Channel', 'to': 'Channel'},
        {'code': 'store_channel', 'semantic': 'mapping', 'from': 'Store', 'to': 'Channel', 'min_per_from': 1},
        {'code': 'store_location', 'semantic': 'mapping', 'from': 'Store', 'to': 'Location', 'min_per_from': 1},
        {'code': 'store_cc', 'semantic': 'equivalence', 'from': 'Store', 'to': 'CostCentre'},
        {'code': 'procurement_sku', 'driver_account': 'Units_Shipped', 'semantic': 'allocation', 'from': 'CostCentre', 'to': 'Product', 'weights': 'driver',
         'effects': ['allocations']},
    ],
    # costs booked on a CC must carry the location the CC is mapped to (now that location is booked)
    'link_type_updates': [{'code': 'cc_location', 'observed': {'from': 'd1', 'to': 'd6'}}],
    'trees': [{'type': 'account_rollup', 'tree': {'Net_Revenue': ['Hardware_Sales', 'Services_Revenue'],
                                                    'Operating_Expense': ['Component_Cost', 'Warranty_Expense'],
                                                    'Liabilities': ['Warranty_Provision'], 'STAT': ['Units_Shipped']}},
              {'type': 'channel_rollup', 'tree': {'ALL_CHANNELS': {'OWNED': ['DIRECT_ONLINE', 'RETAIL'], 'PARTNER': ['CARRIER', 'RESELLER']}}}],
    'definitions': [
        {'kind': 'allocation', 'code': 'components_to_skus', 'link_type': 'procurement_sku', 'sender_col': 'd1', 'receiver_col': 'd2',
         'statement_class': ['expense'], 'exclude_accounts': ['Allocated_In', 'Allocated_Out']},
        # planning rules: unit demand by SKU, then the supply plan that must meet it
        {'kind': 'rule', 'code': 'demand_plan', 'target': 'Units_Shipped', 'scenario': 'Plan'},
        {'kind': 'rule', 'code': 'supply_plan', 'target': 'Component_Cost', 'scenario': 'Plan'},
    ],
}

# decision 202: a meaning card on every measure and qualifier this pack adds (Pentatope's "Every measure", 2026-12-28)
EXT['meanings'] = [
    dict(dim='Account', code='Hardware_Sales', description='Revenue from selling devices', synonyms=['device revenue', 'product sales'], owner='FP&A', example='Phones sold in March'),
    dict(dim='Account', code='Services_Revenue', description='Revenue from services: subscriptions, app store, support', synonyms=['services', 'recurring services'], owner='FP&A', example='Music subscriptions in March'),
    dict(dim='Account', code='Component_Cost', description='The cost of components in devices sold', synonyms=['bill of materials', 'BOM cost', 'materials'], owner='Supply chain finance', example='Chips and screens in phones sold'),
    dict(dim='Account', code='Warranty_Provision', description='The estimated cost of repairing devices still under warranty', synonyms=['warranty reserve'], owner='Controller', example='Expected repairs on this year\'s phones'),
    dict(dim='Account', code='Warranty_Expense', description='The charge for warranty cover on devices sold', synonyms=['warranty cost'], owner='Controller', example='Warranty charge on March sales'),
    dict(dim='Account', code='Units_Shipped', description='Devices shipped', synonyms=['units', 'shipments', 'volume'], owner='FP&A', example='1.2 million phones shipped in March'),
    dict(dimension='Channel', description='How a device reached the customer: own stores, online, carriers, resellers', synonyms=['sales channel', 'route to market'], owner='FP&A', example='Online store'),
]
