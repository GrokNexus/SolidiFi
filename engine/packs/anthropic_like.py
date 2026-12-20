"""An AI-model company, as an extension of the universal default. Declarations only.
New: models on d5 and compute clusters on d6, model families, clusters mapped to locations, models mapped to the
default products, training runs as default projects mapped to models, and a two-stage compute allocation:
infrastructure CCs to clusters by fixed shares, then clusters to models by GPU hours each model used on each cluster.
Also: API customers as counterparties mapped to a customer tier (API usage by tier), researchers' positions assigned
across training runs by share, who requests and who approves compute spend per cluster (kept apart by a
segregation-of-duties check), and training runs that need a cluster (dependency)."""

EXT = {
    # shipped by the vendor as a release (decision 51): installed on the default, extended by a tenant, upgraded by version
    'vendor_pack': {'code': 'ai_lab', 'version': 1, 'industry': 'AI lab'},
    'dims': [{'code': 'Model', 'role': 'custom', 'slot': 5}, {'code': 'Cluster', 'role': 'custom', 'slot': 6},
             {'code': 'CustomerTier', 'role': 'derived'}],
    'members': {
        'Account': [
            {'code': 'API_Revenue', 'class': 'revenue', 'cf': 'operating'},
            {'code': 'Subscription_Revenue', 'class': 'revenue', 'cf': 'operating'},
            {'code': 'Compute_Cost', 'class': 'expense', 'cf': 'operating'},
            {'code': 'Prepaid_Compute', 'class': 'asset', 'cf': 'operating'},
            {'code': 'GPU_Hours', 'class': 'statistical', 'measure': 'quantity', 'unit': 'HR', 'time': 'flow'},
            {'code': 'API_Tokens', 'class': 'statistical', 'measure': 'count', 'unit': 'EA', 'time': 'flow'},
        ],
        'CustomerTier': ['TIER_ENTERPRISE', 'TIER_SCALE', 'TIER_BUILD'],
    },
    'link_types': [
        {'code': 'model_family', 'semantic': 'hierarchy', 'from': 'Model', 'to': 'Model'},
        {'code': 'model_product', 'semantic': 'mapping', 'from': 'Model', 'to': 'Product', 'min_per_from': 1},
        {'code': 'project_model', 'semantic': 'mapping', 'from': 'Project', 'to': 'Model'},
        {'code': 'cluster_location', 'semantic': 'mapping', 'from': 'Cluster', 'to': 'Location', 'min_per_from': 1},
        {'code': 'cc_cluster', 'semantic': 'allocation', 'from': 'CostCentre', 'to': 'Cluster', 'weights': 'sum_to_one',
         'effects': ['allocations']},
        # which models may run on which cluster; GPU hours booked on an undeclared pair are a finding
        {'code': 'cluster_model', 'driver_account': 'GPU_Hours', 'semantic': 'allocation', 'from': 'Cluster', 'to': 'Model', 'weights': 'driver',
         'observed': {'from': 'd6', 'to': 'd5', 'statement_class': ['statistical']}, 'effects': ['allocations', 'checks']},
        # API usage by customer tier: each customer counterparty maps to one tier
        {'code': 'customer_tier', 'semantic': 'mapping', 'from': 'Counterparty', 'to': 'CustomerTier'},
        # a researcher's position is spread over training runs (default projects) by share
        {'code': 'researcher_run', 'semantic': 'assignment', 'from': 'Position', 'to': 'Project'},
        # compute spend on a cluster: who asks for it and who approves it, never the same person
        {'code': 'compute_requester', 'semantic': 'responsibility', 'from': 'Cluster', 'to_kind': 'principal', 'max_per_from': 1},
        {'code': 'compute_approver', 'semantic': 'responsibility', 'from': 'Cluster', 'to_kind': 'principal', 'max_per_from': 1},
        # a training run needs its cluster: taking a cluster down reaches every run that needs it
        {'code': 'run_needs_cluster', 'semantic': 'dependency', 'from': 'Project', 'to': 'Cluster'},
    ],
    'trees': [{'type': 'account_rollup', 'tree': {'Net_Revenue': ['API_Revenue', 'Subscription_Revenue'],
                                                    'Operating_Expense': ['Compute_Cost'], 'Assets': ['Prepaid_Compute'], 'STAT': ['GPU_Hours', 'API_Tokens']}}],
    'definitions': [
        {'kind': 'allocation', 'code': 'compute_to_clusters', 'link_type': 'cc_cluster', 'sender_col': 'd1', 'receiver_col': 'd6',
         'statement_class': ['expense'], 'exclude_accounts': ['Allocated_In', 'Allocated_Out', 'Salaries', 'Benefits']},
        {'kind': 'allocation', 'code': 'clusters_to_models', 'link_type': 'cluster_model', 'sender_col': 'd6', 'receiver_col': 'd5',
         'driver_by': 'pair', 'statement_class': ['expense'],
         'exclude_accounts': ['Allocated_In', 'Allocated_Out'], 'inputs': ['compute_to_clusters']},
        {'kind': 'check', 'code': 'compute_spend_sod', 'template': 'segregation_of_duties', 'roles': ['compute_requester', 'compute_approver']},
        # every customer has a tier (and only customers have one)
        {'kind': 'check', 'code': 'customers_have_tier', 'template': 'attr_requires_link', 'dim': 'Counterparty', 'attr': 'kind',
         'value': 'customer', 'link_type': 'customer_tier', 'exclusive': True},
    ],
}
