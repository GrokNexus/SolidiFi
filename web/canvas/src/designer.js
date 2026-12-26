class Component extends DCLogic {
  renderVals() {
    const s = Object.assign({ sel: 'Account' }, this.state || {});
    const P = {
      Entity: { zone: 'Pages', members: 'descendants(US_Parent)', hier: 'Legal entities', follow: 'Context: Entity' },
      Account: { zone: 'Rows', members: 'descendants(Opex_Total)', hier: 'Income statement', follow: 'Fixed' },
      CostCentre: { zone: 'Rows', members: 'set(eng_ccs)', hier: 'Functional', follow: 'Fixed' },
      Period: { zone: 'Columns', members: 'segments', hier: 'Fiscal calendar', follow: 'Context: Period' },
      Scenario: { zone: 'Columns', members: 'by segment', hier: 'Scenarios', follow: 'Context: Scenario' }
    };
    const pill = (k) => ({ label: k, members: P[k].members, on: s.sel === k, pick: () => this.setState({ sel: k }) });
    const zones = ['Pages', 'Rows', 'Columns'].map((z) => ({ label: z, pills: Object.keys(P).filter((k) => P[k].zone === z).map(pill) }));
    const x = P[s.sel] || P.Account;
    return {
      zones,
      avail: ['Entity', 'Account', 'CostCentre', 'Period', 'Scenario'].map((k) => ({ label: k, on: s.sel === k, pick: () => this.setState({ sel: k }) })),
      sel: { label: s.sel, members: x.members, hier: x.hier, follow: x.follow }
    };
  }
}
