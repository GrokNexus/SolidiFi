class Component extends DCLogic {
  renderVals() { const s = !!(this.state && this.state.s); return { ask: !s, sent: s, send: () => this.setState({ s: true }), undo: () => this.setState({ s: false }) }; }
}
