class Component extends DCLogic {
  renderVals() {
    const s = Object.assign({ step: 1, c: null }, this.state || {});
    const S = [['00', 'Cell', 'Travel · Apr'], ['01', 'Claims', '3 + hidden'], ['02', 'Request', 'r-5a1e'], ['03', 'Staging', '3 steps'], ['04', 'Source file', 'row 41']];
    const steps = S.map((x, i) => ({ n: x[0], t: x[1], s: x[2], on: s.step === i, cls: 'st' + (s.step === i ? ' now' : i < s.step ? ' done' : ''), pick: () => this.setState({ step: i === 0 ? 1 : i }) }));
    const titles = ['', 'Claims behind the cell · as of live', 'The request that booked the first claim', 'Staging steps for that line, with control totals', 'The raw source rows and the file'];
    const cite = {}, on = {}, st = {}, row = {};
    ['L3', 'vol', 'T'].forEach((k) => {
      cite[k] = () => this.setState({ c: s.c === k ? null : k });
      on[k] = s.c === k;
      st[k] = s.c === k ? 'background:#16130F;color:#F6F2EA;border-color:#16130F' : '';
      row[k] = s.c === k ? 'background:#EFE9DD' : '';
    });
    return { steps, panelTitle: titles[s.step], showClaims: s.step === 1, showLoad: s.step === 2, showStaging: s.step === 3, showFile: s.step === 4, cite, on, st, row };
  }
}
