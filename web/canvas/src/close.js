class Component extends DCLogic {
  renderVals() {
    const v = (this.state && this.state.v) || 'tasks';
    const V = [['tasks', 'Tasks', '7'], ['req', 'Requirements', '2 missing'], ['breaks', 'Breaks', '2']];
    return {
      views: V.map((x) => ({ label: x[1], n: x[2], on: v === x[0], pick: () => this.setState({ v: x[0] }) })),
      showTasks: v === 'tasks', showReq: v === 'req', showBreaks: v === 'breaks'
    };
  }
}
