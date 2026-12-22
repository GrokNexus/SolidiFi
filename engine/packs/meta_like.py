"""A consumer-internet and advertising company, as an extension of the universal default. Declarations only.
New: apps on d5 with their reporting segment, data centres (derived) with their location, infrastructure CCs
allocated to apps by compute used, and a reciprocal IT <-> HR service exchange on the default allocation type.
Also: the advertiser's market on d6, mapped to the default Region (ad revenue by region); engineers assigned across
product teams by share; capitalised software projects that an app's asset depends on."""

EXT = {
    # shipped by the vendor as a release (decision 51): installed on the default, extended by a tenant, upgraded by version
    'vendor_pack': {'code': 'tech_saas', 'version': 1, 'industry': 'Consumer internet and SaaS'},
    'units': [{'code': 'CU', 'kind': 'count', 'scale': 2}],
    'dims': [{'code': 'App', 'role': 'custom', 'slot': 5}, {'code': 'DataCenter', 'role': 'derived'},
             {'code': 'AdMarket', 'role': 'custom', 'slot': 6}, {'code': 'ProductTeam', 'role': 'derived'}],
    'members': {
        'Account': [
            {'code': 'Ad_Revenue', 'class': 'revenue', 'cf': 'operating'},
            {'code': 'Hardware_Revenue', 'class': 'revenue', 'cf': 'operating'},
            {'code': 'Infrastructure_Cost', 'class': 'expense', 'cf': 'operating'},
            {'code': 'Content_Review', 'class': 'expense', 'cf': 'operating'},
            {'code': 'Compute_Units', 'class': 'statistical', 'measure': 'quantity', 'unit': 'CU', 'time': 'flow'},
        ],
    },
    'link_types': [
        {'code': 'app_rollup', 'semantic': 'hierarchy', 'from': 'App', 'to': 'App'},
        {'code': 'app_segment', 'semantic': 'mapping', 'from': 'App', 'to': 'Segment', 'min_per_from': 1, 'effects': ['claims', 'checks']},
        {'code': 'dc_location', 'semantic': 'mapping', 'from': 'DataCenter', 'to': 'Location', 'min_per_from': 1},
        {'code': 'cc_datacenter', 'semantic': 'mapping', 'from': 'CostCentre', 'to': 'DataCenter'},
        {'code': 'infra_app', 'driver_account': 'Compute_Units', 'semantic': 'allocation', 'from': 'CostCentre', 'to': 'App', 'weights': 'driver', 'effects': ['allocations']},
        # ad revenue by region: the advertiser's market maps to one of the default regions
        {'code': 'admarket_region', 'semantic': 'mapping', 'from': 'AdMarket', 'to': 'Region', 'min_per_from': 1},
        # an engineer's position is spread over product teams by share
        {'code': 'position_team', 'semantic': 'assignment', 'from': 'Position', 'to': 'ProductTeam'},
        # an app's capitalised software depends on the projects that build it
        {'code': 'capitalised_from', 'semantic': 'dependency', 'from': 'App', 'to': 'Project'},
    ],
    'trees': [{'type': 'account_rollup', 'tree': {'Net_Revenue': ['Ad_Revenue', 'Hardware_Revenue'],
                                                    'Operating_Expense': ['Infrastructure_Cost', 'Content_Review'], 'STAT': ['Compute_Units']}}],
    'definitions': [
        {'kind': 'allocation', 'code': 'infra_to_apps', 'link_type': 'infra_app', 'sender_col': 'd1', 'receiver_col': 'd5',
         'statement_class': ['expense'], 'exclude_accounts': ['Allocated_In', 'Allocated_Out']},
    ],
}
