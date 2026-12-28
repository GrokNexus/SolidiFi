"""Builds every artboard of the Platform UI/UX design canvas from one shell, so the menu, context line, phone bars
and styles are identical on every screen. Edit src/<name>.body.html and src/<name>.js, then run this."""
import os, json, re
SRC = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'src'); OUT = os.environ.get('OUT', os.path.join(os.path.dirname(os.path.abspath(__file__)), 'project'))

LOGO = '<svg aria-hidden="true" width="{s}" height="{s}" viewBox="0 0 26 26"><rect x="1.5" y="1.5" width="23" height="23" fill="none" stroke="#16130F" stroke-width="1.5"/><path d="M7 7v12h12" fill="none" stroke="#B83A16" stroke-width="2"/></svg>'

# the one menu (section 19.2 plus Applications, Reports, AI). Since 2026-12-20 the UX review: icons and labels, no 00-11 numbers.
DESC = {'Home': 'What needs you today', 'Inbox': 'Approvals, breaks, findings', 'Applications': 'Models and the contracts between them',
        'Planning': 'Workforce, revenue, opex, capex, cash', 'Close': 'Tasks, intercompany, consolidation', 'Reports': 'Statements against plan',
        'Publish': 'Snapshots, packs, certified exports', 'AI': 'Agents and what they propose', 'Structure': 'Dimensions, hierarchies, change sets',
        'Studio': 'Formula editor: rules, checks, access', 'Data in': 'Loads, mapping, control totals', 'Admin': 'Environments, health, audit',
        'Overview': 'Models, contracts, scenarios', 'Models': 'Accounts, dimensions, contracts', 'Rules': 'Formula editor: rules, checks, access',
        'Screens': 'Grid, form, report and board designer', 'Releases': 'Bundle, compare, promote', 'Access': 'People, roles, clearance, view as',
        'Boards': 'Tiles over grids and charts'}
_I = {'Home': 'M4 11l8-7 8 7v9h-5v-6h-6v6H4z', 'Inbox': 'M4 13l3-8h10l3 8v6H4z M4 13h5l1 2h4l1-2h5',
      'Applications': 'M4 4h7v7H4z M13 4h7v7h-7z M4 13h7v7H4z M13 13h7v7h-7z', 'Planning': 'M3.5 4.5h17v15h-17z M3.5 9.5h17 M9.5 4.5v15 M15 4.5v15',
      'Close': 'M12 3.5a8.5 8.5 0 1 0 0 17a8.5 8.5 0 1 0 0-17z M8 12l3 3 5-6', 'Reports': 'M5 20V11 M10 20V6 M15 20v-6 M20 20V9 M3 20.5h18',
      'Publish': 'M7 3.5h7l4 4v13H7z M14 3.5v4h4 M10 13h5 M10 16.5h5', 'AI': 'M12 3v4 M12 17v4 M3 12h4 M17 12h4 M6.5 6.5l2.5 2.5 M15 15l2.5 2.5 M6.5 17.5L9 15 M15 9l2.5-2.5',
      'Structure': 'M9 3h6v4H9z M3 17h6v4H3z M15 17h6v4h-6z M12 7v5 M6 17v-5h12v5', 'Studio': 'M8 8l-4 4 4 4 M16 8l4 4-4 4 M13.5 6l-3 12',
      'Data in': 'M12 4v10 M8 10l4 4 4-4 M4 16v4h16v-4', 'Admin': 'M12 3l7 3v6c0 4.5-3 7.5-7 9-4-1.5-7-4.5-7-9V6z',
      'More': 'M5 12h.01 M12 12h.01 M19 12h.01', 'Search': 'M11 4a7 7 0 1 0 0 14a7 7 0 1 0 0-14z M20 20l-4-4',
      'Clock': 'M12 3.5a8.5 8.5 0 1 0 0 17a8.5 8.5 0 1 0 0-17z M12 7.5V12l3 2',
      'Overview': 'M4 4h7v7H4z M13 4h7v7h-7z M4 13h7v7H4z M13 13h7v7h-7z', 'Models': 'M4 6l8-3 8 3-8 3z M4 12l8 3 8-3 M4 18l8 3 8-3',
      'Rules': 'M5 5h14 M5 10h9 M5 15h12 M5 20h6 M17 17l3 3 M14.5 18.5a2.5 2.5 0 1 0 0.01 0', 'Screens': 'M3.5 4.5h17v15h-17z M3.5 9h17 M9 9v10.5',
      'Releases': 'M6 4v16 M6 8h8l3 3-3 3H6 M18 18h-6', 'Access': 'M12 3l7 3v6c0 4.5-3 7.5-7 9-4-1.5-7-4.5-7-9V6z M9.5 12l2 2 3.5-4',
      'Boards': 'M4 4h9v7H4z M15 4h5v4h-5z M15 10h5v10h-5z M4 13h9v7H4z', 'Bell': 'M6 17V11a6 6 0 0 1 12 0v6l2 2H4z M10 21h4',
      'Plus': 'M12 5v14 M5 12h14', 'Ask': 'M4 5h16v11H9l-5 4z M8.5 10.5h.01 M12 10.5h.01 M15.5 10.5h.01'}
def icon(name, s=18, w=1.6):
    return f'<svg class="ico" aria-hidden="true" width="{s}" height="{s}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="{w}" stroke-linecap="round" stroke-linejoin="round"><path d="{_I[name]}"/></svg>'
# Two modes in one shell (2026-12-24 platform design): Use for planners, approvers and close teams; Build for model
# builders and admins. Same shell, same top bar, the rail shows the mode's groups. Nothing is a second app.
USE = [
  ('Work', [('Home', 'Home.dc.html', None, []),
            ('Inbox', 'Approvals.dc.html', '9', [])]),
  ('Plan', [('Planning', 'Grid.dc.html', None, [('Workforce', 'Workforce.dc.html'), ('Revenue', 'Revenue.dc.html'), ('Operating expenses', 'Grid.dc.html'), ('Capital spending', 'Capex.dc.html'), ('Cash flow', 'CashFlow.dc.html'), ('Allocations', 'Allocations.dc.html'), ('Forecast roll', 'Roll.dc.html')])]),
  ('Close', [('Close', 'Close.dc.html', None, [('Close tasks', 'Close.dc.html'), ('Loads', 'DataIn.dc.html'), ('Journals', 'Journals.dc.html'), ('Intercompany', 'Intercompany.dc.html'), ('FX rates', 'FxRates.dc.html'), ('Consolidation', 'Consolidation.dc.html')])]),
  ('Report', [('Reports', 'Reports.dc.html', None, []),
              ('Boards', 'Boards.dc.html', None, []),
              ('Publish', 'Publish.dc.html', None, [])]),
  ('Intelligence', [('AI', 'AI.dc.html', '2', [])]),
]
BUILD = [
  ('Application', [('Overview', 'Apps.dc.html', None, []),
                   ('Models', 'Models.dc.html', None, []),
                   ('Structure', 'MasterData.dc.html', None, []),
                   ('Rules', 'Studio.dc.html', None, []),
                   ('Screens', 'Designer.dc.html', None, []),
                   ('Releases', 'Releases.dc.html', None, [])]),
  ('Administration', [('Access', 'Access.dc.html', None, []),
                      ('Admin', 'Admin.dc.html', None, [])]),
]
MENU = USE + BUILD
TABS = [('Home', 'Home.dc.html'), ('Inbox', 'Approvals.dc.html'), ('Plan', 'Grid.dc.html'), ('Close', 'Close.dc.html')]

CSS = r'''
:root{--blue:#2F5D8A;--bluebg:#E4ECF4;--paper:#F6F2EA;--paper2:#EFE9DD;--sheet:#FBF9F4;--ink:#16130F;--ink2:#4A443B;--mute:#6B6458;--rule:#DCD3C3;--rule2:#CFC6B5;--red:#B83A16;--redbg:#F8E4D8;--green:#2B6446;--greenbg:#E3EEE6}
body{margin:0;background:var(--paper)}
a{color:var(--ink)}a:hover{color:var(--red)}
.pg{font-family:Geist,system-ui,sans-serif;color:var(--ink);min-height:100vh;display:flex;align-items:flex-start;background-color:var(--paper);background-image:radial-gradient(rgba(22,19,15,.10) 1px,transparent 1.2px);background-size:22px 22px}
.mono{font-family:"Geist Mono",ui-monospace,monospace}
.lab{font-family:"Geist Mono",ui-monospace,monospace;font-size:11px;letter-spacing:.12em;text-transform:uppercase;color:var(--ink2)}
.ctx{display:flex;align-items:center;gap:8px;flex-wrap:wrap;padding:18px 48px 0}
.cx{display:flex;flex-wrap:wrap;border:1px solid var(--rule2);background:var(--sheet)}
.cxb{min-height:36px;padding:0 12px;border:0;border-left:1px solid var(--rule);background:transparent;font:inherit;font-size:12.5px;color:var(--ink);cursor:pointer;display:inline-flex;align-items:center;gap:7px;white-space:nowrap}
.cxb:first-child{border-left:0}
.cxb .k{color:var(--mute);font-size:11.5px}
.cxb:hover{background:var(--paper2)}
.cxb svg{color:var(--mute)}
.cxn{margin-left:auto;font-size:12.5px;color:var(--red);text-decoration:none;border-bottom:1px solid currentColor}
.mctx .cxb{min-height:44px;border:1px solid var(--rule2);background:var(--sheet)}
.past{position:absolute;opacity:0;width:1px;height:1px;pointer-events:none}
.pg .ro{display:none}
.pg:has(.past:checked) .ro{display:flex}
.ifpast{display:none}
.pg:has(.past:checked) .ifpast{display:inline}
.pg:has(.past:checked) .iflive{display:none}
.asof{display:grid;grid-template-columns:24px 1fr;column-gap:12px;align-items:center;min-height:44px;margin:14px 0 0;padding:7px 18px 7px 22px;cursor:pointer;font-size:14px;color:var(--ink)}
.asof:hover{background:var(--paper2);color:var(--red)}
.asof .d{grid-column:2;font-size:12px;color:var(--mute)}
.pg:has(.past:checked) .asof .ic,.pg:has(.past:checked) .mclk{color:var(--red)}
.pg:has(.past:focus-visible) .asof{outline:2px solid var(--red);outline-offset:-2px}
.ro{display:flex;align-items:center;gap:14px;flex-wrap:wrap;margin:14px 32px 0;padding:12px 16px;border:1px solid var(--ink);background-color:var(--sheet);background-image:repeating-linear-gradient(135deg,rgba(22,19,15,.06) 0 2px,transparent 2px 8px);font-size:14px;line-height:1.4;position:sticky;top:60px;z-index:4}
.ro .lk{display:inline-flex;align-items:center;gap:6px;font-family:"Geist Mono",monospace;font-size:10.5px;letter-spacing:.1em;text-transform:uppercase;background:var(--ink);color:var(--paper);padding:3px 8px;white-space:nowrap}
.ro .go{margin-left:auto}
.hd{padding:36px 48px 0;display:flex;flex-wrap:wrap;gap:20px 40px;align-items:flex-end;justify-content:space-between}
.h1{margin:0;font-size:clamp(38px,5.4vw,76px);line-height:.95;letter-spacing:-.045em;font-weight:600}
.h1 .dot{color:var(--red)}
.crumb{margin:0 0 14px}
.crumb a{color:var(--ink2);text-decoration:none;border-bottom:1px solid var(--rule2)}
.crumb a:hover{color:var(--red)}
.sec{padding:48px 48px 0}
.sec-h{display:flex;align-items:baseline;gap:18px;flex-wrap:wrap;margin:0 0 18px}
.sec-h h2{margin:0;font-size:clamp(24px,2.6vw,34px);line-height:1.05;letter-spacing:-.03em;font-weight:600}
.sec-h .lab{color:var(--mute)}
.lede{margin:16px 0 0;max-width:720px;font-size:clamp(17px,1.5vw,20px);line-height:1.45;letter-spacing:-.01em}
.sheet{border:1px solid var(--ink);background-color:var(--sheet);background-image:linear-gradient(rgba(22,19,15,.035) 1px,transparent 1px),linear-gradient(90deg,rgba(22,19,15,.035) 1px,transparent 1px);background-size:18px 18px}
.card{border:1px solid var(--rule2);background-color:var(--sheet);background-image:linear-gradient(rgba(22,19,15,.04) 1px,transparent 1px),linear-gradient(90deg,rgba(22,19,15,.04) 1px,transparent 1px);background-size:18px 18px;padding:20px 22px;box-sizing:border-box;color:var(--ink);text-decoration:none}
a.card:hover{border-color:var(--ink)}
.kpi{font-size:clamp(30px,3.6vw,52px);line-height:.95;letter-spacing:-.045em;font-weight:600;font-variant-numeric:tabular-nums}
.chip{min-height:36px;padding:0 13px;border:1px solid var(--rule2);background:transparent;font:inherit;font-family:"Geist Mono",monospace;font-size:11px;letter-spacing:.08em;text-transform:uppercase;color:var(--ink2);cursor:pointer;margin-left:-1px;display:inline-flex;align-items:center;gap:7px;text-decoration:none;white-space:nowrap}
.chip:hover{color:var(--ink);border-color:var(--ink)}
.chip[aria-pressed="true"],.chip[aria-current="true"]{background:var(--ink);border-color:var(--ink);color:var(--paper)}
.chip .c{color:var(--red)}
.chip[aria-pressed="true"] .c{color:#F3B79D}
.btn{min-height:44px;padding:0 20px;border:1px solid var(--ink);background:var(--red);color:#FFFFFF;font:inherit;font-size:14.5px;font-weight:500;cursor:pointer;box-shadow:4px 4px 0 var(--ink);display:inline-flex;align-items:center;gap:8px;text-decoration:none}
.btn:hover{color:#FFFFFF;transform:translate(1px,1px);box-shadow:3px 3px 0 var(--ink)}
.btn2{min-height:44px;padding:0 18px;border:1px solid var(--ink);background:transparent;color:var(--ink);font:inherit;font-size:14.5px;cursor:pointer;display:inline-flex;align-items:center;text-decoration:none}
.btn2:hover{background:var(--ink);color:var(--paper)}
.txt{min-height:44px;padding:0 6px;border:0;background:none;font:inherit;font-size:14.5px;color:var(--ink);cursor:pointer;text-decoration:underline;text-underline-offset:4px;text-decoration-color:var(--rule2);display:inline-flex;align-items:center}
.txt:disabled{color:#9C9384;cursor:default;text-decoration:none}
.tag{display:inline-flex;align-items:center;gap:6px;font-family:"Geist Mono",monospace;font-size:10.5px;letter-spacing:.1em;text-transform:uppercase;color:var(--ink2);border:1px solid var(--rule2);padding:2px 7px;white-space:nowrap;line-height:1.5}
.tag.ok{color:var(--green);border-color:var(--green)}
.tag.bad{color:var(--red);border-color:var(--red)}
.tag.ink{color:var(--paper);background:var(--ink);border-color:var(--ink)}
.dt{width:7px;height:7px;border-radius:50%;flex:none;display:inline-block}
.t{border-collapse:separate;border-spacing:0;width:100%;overflow:clip;font-size:14px}
.t th,.t td{border-bottom:1px solid var(--rule);padding:0 12px;height:44px;text-align:left;vertical-align:middle}
.t thead th{border-bottom:1px solid var(--ink);height:40px;font-family:"Geist Mono",monospace;font-size:10.5px;letter-spacing:.1em;text-transform:uppercase;color:var(--ink2);font-weight:400;white-space:nowrap}
.t tbody th{font-weight:500}
.t .num{text-align:right;font-family:"Geist Mono",monospace;font-variant-numeric:tabular-nums;white-space:nowrap}
.t tfoot td,.t tfoot th{border-top:1px solid var(--ink);border-bottom:0;font-weight:600}
.t tr.sel td,.t tr.sel th{background:var(--paper2)}
.rowbtn{all:unset;cursor:pointer;display:block;width:100%;box-sizing:border-box}
.rowbtn:focus-visible{outline:2px solid var(--red);outline-offset:2px}
.rl{display:grid;align-items:center;gap:14px;min-height:58px;padding:9px 0;border-top:1px solid var(--rule);color:var(--ink);text-decoration:none;width:100%;box-sizing:border-box;background:none;border-left:0;border-right:0;border-bottom:0;font:inherit;text-align:left;cursor:pointer}
.rl:hover .tt{color:var(--red)}
.rl[aria-current="true"]{background:var(--paper2);box-shadow:-10px 0 0 var(--paper2),10px 0 0 var(--paper2)}
.kv{display:grid;grid-template-columns:auto 1fr;margin:0;font-size:14px}
.kv dt{color:var(--ink2);padding:9px 0;border-bottom:1px solid var(--rule)}
.kv dd{margin:0;text-align:right;padding:9px 0;border-bottom:1px solid var(--rule);font-family:"Geist Mono",monospace;font-size:13px}
.steps{display:flex;flex-wrap:wrap;gap:0}
.st{display:flex;flex-direction:column;gap:4px;padding:10px 16px 12px;border:1px solid var(--rule2);margin-left:-1px;min-width:110px;background:var(--sheet);font:inherit;color:var(--ink);text-align:left;cursor:default;box-sizing:border-box}
.st .lab{font-size:10px}
.st.done{border-color:var(--ink)}
.st.now{background:var(--ink);color:var(--paper);border-color:var(--ink)}
.st.now .lab{color:#D9D1C2}
button.st{cursor:pointer}
button.st:hover{border-color:var(--ink)}
.note{border:1px solid var(--red);background:#F9EEE6;padding:12px 14px;display:flex;gap:12px;align-items:flex-start;font-size:14px;line-height:1.45}
.code{font-family:"Geist Mono",monospace;font-size:13px;line-height:1.7;background:#FFFFFF;border:1px solid var(--ink);padding:14px 16px;margin:0;white-space:pre;overflow:auto;color:var(--ink)}
.ln{color:#9C9384;user-select:none;display:inline-block;width:26px}
.cols{display:grid;gap:28px;align-items:start}
.mtop,.tabs,.mctx{display:none}

.tbar{position:sticky;top:0;z-index:8;display:flex;align-items:center;gap:10px;min-height:52px;padding:0 20px 0 24px;background:rgba(246,242,234,.96);border-bottom:1px solid var(--rule)}
.pop{position:relative}
.pop>summary{list-style:none;cursor:pointer}
.pop>summary::-webkit-details-marker{display:none}
.popb{position:absolute;top:calc(100% + 6px);left:0;z-index:30;min-width:340px;background:var(--sheet);border:1px solid var(--ink);box-shadow:6px 6px 0 rgba(22,19,15,.08);padding:14px}
.sbox{display:flex;align-items:center;gap:10px;min-height:36px;min-width:250px;padding:0 12px;border:1px solid var(--rule2);background:var(--sheet);color:var(--mute);font-size:13.5px}
.sbox kbd,.kbd{font-family:"Geist Mono",monospace;font-size:11px;border:1px solid var(--rule2);padding:1px 5px;color:var(--ink2);margin-left:auto}
.srin{width:100%;box-sizing:border-box;min-height:40px;border:1px solid var(--ink);background:#FFFFFF;padding:0 12px;font:inherit;font-size:15px}
.sres{margin:10px 0 0;padding:0;list-style:none;font-size:14px}
.sres .gh{font-size:12px;color:var(--mute);padding:10px 0 4px}
.sres a{display:flex;justify-content:space-between;gap:12px;min-height:36px;align-items:center;padding:0 8px;color:var(--ink);text-decoration:none}
.sres a:hover,.sres a:focus-visible{background:var(--paper2);color:var(--red)}
.sres .k{font-size:12px;color:var(--mute)}
.povs{display:flex;align-items:center;gap:0;min-height:36px;border:1px solid var(--rule2);background:var(--sheet);font-size:13px;color:var(--ink)}
.povs>span{padding:0 11px;border-left:1px solid var(--rule);white-space:nowrap;display:inline-flex;align-items:center;gap:6px;min-height:34px}
.povs>span:first-child{border-left:0}
.povs .k{color:var(--mute);font-size:11.5px}
.pv{display:grid;grid-template-columns:110px 1fr;gap:8px 12px;align-items:center;font-size:13.5px}
.pv select{min-height:36px;border:1px solid var(--rule2);background:#FFFFFF;font:inherit;font-size:13.5px;padding:0 8px;color:var(--ink)}
.pv label{color:var(--ink2)}
.aso{display:flex;flex-direction:column;gap:4px;margin-top:12px;padding-top:12px;border-top:1px solid var(--rule)}
.aso label{display:flex;align-items:center;gap:10px;min-height:38px;padding:0 10px;border:1px solid var(--rule2);cursor:pointer;font-size:13.5px}
.aso label:hover{border-color:var(--ink)}
.pg:has(.live:checked) .aso label[for="asof-live"],.pg:has(.past:checked) .aso label[for="past-view"]{border-color:var(--ink);background:var(--paper2);font-weight:500}
.new{font-size:12.5px;color:var(--blue);text-decoration:none;border-bottom:1px solid currentColor;white-space:nowrap}
.live{position:absolute;opacity:0;width:1px;height:1px;pointer-events:none}
.pg:has(.past:checked) .povs .asx{background:var(--ink);color:var(--paper)}
.pg:has(.past:checked) [data-write]{opacity:.42;pointer-events:none;cursor:not-allowed;box-shadow:none !important}
.appsw>summary{display:flex;align-items:center;gap:4px;min-height:44px;cursor:pointer}
.appb{display:flex;align-items:center;gap:8px;min-height:36px;padding:0 4px 0 0}
.tbtn{display:inline-flex;align-items:center;gap:6px;min-height:36px;min-width:36px;justify-content:center;padding:0 8px;border:1px solid transparent;color:var(--ink);font-size:13.5px;text-decoration:none;cursor:pointer;box-sizing:border-box}
.tbtn:hover{border-color:var(--rule2);color:var(--red)}
.tbtn.av span{width:30px;height:30px;border-radius:50%;background:var(--ink);color:var(--paper);display:flex;align-items:center;justify-content:center;font-size:12px;font-weight:600}
.bdot{position:absolute;top:6px;right:6px;width:7px;height:7px;border-radius:50%;background:var(--red)}
.pop.rgt .popb{left:auto;right:0}
.modesw{display:inline-flex;border:1px solid var(--rule2)}
.modesw a{min-height:34px;padding:0 12px;display:inline-flex;align-items:center;font-size:13px;color:var(--ink);text-decoration:none;border:1px solid transparent}
.modesw a+a{border-left-color:var(--rule2)}
.mlist .kbd{margin-left:auto}
@media (max-width:1320px){.hide-m{display:none !important}.sbox{min-width:200px}.sbox span:not(.kbd){display:none}}
@media (prefers-reduced-motion:reduce){*{transition:none !important}.btn:hover{transform:none}}
:focus-visible{outline:2px solid var(--red);outline-offset:2px}
/* instrument register: every work surface (UX review 4.4) */
.reg-in{background-image:none}
.reg-in .sheet,.reg-in .card{background-image:none}
.reg-in .hd{padding:22px 32px 0;align-items:center}
.reg-in .h1{font-size:24px;line-height:1.2;letter-spacing:-.02em}
.reg-in .h1 .dot{display:none}
.reg-in .h1 br{display:none}
.reg-in .lede{font-size:14.5px;line-height:1.5;margin-top:6px;color:var(--ink2);max-width:820px}
.reg-in .crumb{margin:0 0 4px}
.reg-in .lab{font-family:Geist,system-ui,sans-serif;text-transform:none;letter-spacing:0;font-size:12px;color:var(--mute)}
.reg-in .sec{padding:28px 32px 0}
.reg-in .sec-h{margin:0 0 10px;gap:12px}
.reg-in .sec-h h2{font-size:16px;letter-spacing:-.01em}
.reg-in .sec-h>.lab:first-child{display:none}
.reg-in .bar,.reg-in .wrap{padding-left:32px !important;padding-right:32px !important}
.reg-in .kpi{font-size:26px;letter-spacing:-.02em}
.reg-in .t{font-size:13.5px}
.reg-in .t th,.reg-in .t td{height:34px;padding:0 10px}
.reg-in .t thead th{font-family:Geist,system-ui,sans-serif;text-transform:none;letter-spacing:0;font-size:12px;color:var(--mute);height:32px}
.reg-in .t .num{font-size:13px}
.reg-in .btn{background:var(--ink);box-shadow:none;min-height:38px;font-size:14px}
.reg-in .btn:hover{transform:none;background:#2E2A24;box-shadow:none}
.reg-in .btn2,.reg-in .txt{min-height:38px;font-size:14px}
.reg-in .chip{min-height:32px;font-family:Geist,system-ui,sans-serif;text-transform:none;letter-spacing:0;font-size:12.5px}
.reg-in .tag{font-family:Geist,system-ui,sans-serif;text-transform:none;letter-spacing:0;font-size:12px}
.reg-in .rl{min-height:44px}
.tag.wip{color:var(--ink);border-color:var(--ink)}
.tag.pend{color:var(--blue);border-color:var(--blue)}
.mpop .popb{left:auto;right:4px;min-width:min(340px,92vw)}
.tabs .pop .popb{top:auto;bottom:calc(100% + 8px);right:0;left:auto;min-width:220px}
.mlist a{display:flex;align-items:center;gap:12px;min-height:44px;padding:0 8px;color:var(--ink);text-decoration:none;font-size:14.5px}
.mlist a:hover{background:var(--paper2)}
.dec{border:1px solid var(--ink);padding:12px 14px 14px;margin:0;display:flex;flex-direction:column;gap:8px}
.dec legend{font-weight:600;font-size:14px;padding:0 6px}
.decb{display:flex;flex-direction:column;align-items:flex-start;gap:2px;text-align:left;min-height:44px;padding:8px 12px;border:1px solid var(--rule2);background:#FFFFFF;font:inherit;font-size:13.5px;color:var(--ink);cursor:pointer}
.decb span{font-size:12.5px;color:var(--ink2)}
.decb:hover{border-color:var(--ink)}
.decb.on{border-color:var(--ink);box-shadow:inset 3px 0 0 var(--ink);background:var(--paper2)}
.decb:disabled{cursor:not-allowed;background:transparent;color:#7A7366}
.decb:disabled span{color:#7A7366}
.decf{display:flex;flex-direction:column;gap:6px}
.decf input,.decf select{min-height:38px;border:1px solid var(--rule2);background:#FFFFFF;font:inherit;font-size:14px;padding:0 10px}
@media (max-width:860px){
 .railw,.ctx,.tbar{display:none}
 .reg-in .hd{padding:16px 16px 0}
 .reg-in .sec{padding:24px 16px 0}
 .mtop,.tabs,.mctx{display:flex}
 .hd{padding:20px 16px 0}
 .ro{margin:12px 16px 0;top:56px}
 .sec{padding:36px 16px 0}
 .wrap,.bar{padding-left:16px !important;padding-right:16px !important}
 .cols{grid-template-columns:1fr !important}
 .kpis{grid-template-columns:1fr 1fr !important}
 .kpi{font-size:30px}
 .gwrap{max-height:none !important}
 .hide-s{display:none !important}
 .foot{padding-bottom:110px !important}
 .tscroll{overflow-x:auto}
}
'''

SHELL_CSS = r'''
.railw{position:sticky;top:0;height:100vh;flex:0 0 88px;z-index:20}
.rail{height:100%;width:88px;overflow-y:auto;box-sizing:border-box;border-right:1px solid var(--rule);display:flex;flex-direction:column;background:var(--paper)}
.rbr{flex:none;display:flex;align-items:center;justify-content:center;min-height:52px;border-bottom:1px solid var(--rule);font-size:16px;font-weight:600;letter-spacing:-.02em;color:var(--ink);text-decoration:none;margin-bottom:8px}
.nv{flex:none;position:relative;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:5px;min-height:62px;color:var(--ink2);text-decoration:none;font-size:12.5px;line-height:1.2}
.nv:hover{color:var(--ink);background:var(--paper2)}
.nv[aria-current]{color:var(--ink);font-weight:600;background:var(--paper2)}
.nv[aria-current]::before{content:"";position:absolute;left:0;top:0;bottom:0;width:3px;background:var(--red)}
.nv .cnt{position:absolute;top:7px;left:50px;min-width:17px;box-sizing:border-box;padding:0 5px;border-radius:9px;background:var(--red);color:#FFFFFF;font-family:Geist,system-ui,sans-serif;font-size:11px;font-weight:600;line-height:17px;text-align:center}
.nv:focus-visible,.rbr:focus-visible,.atabs a:focus-visible{outline-offset:-3px}
.atabs{display:flex;padding:0 18px;border-bottom:1px solid var(--rule);background:var(--paper);overflow-x:auto;scrollbar-width:none}
.atabs a{flex:none;display:inline-flex;align-items:center;min-height:44px;padding:0 14px;font-size:14px;color:var(--ink2);text-decoration:none;white-space:nowrap;box-shadow:inset 0 0 0 transparent}
.atabs a:hover{color:var(--ink);background:var(--paper2)}
.atabs a[aria-current]{color:var(--ink);font-weight:600;box-shadow:inset 0 -3px 0 var(--red);scroll-initial-target:nearest}
.tbar{gap:8px;padding-right:12px}
.appb>span:first-child{white-space:nowrap}
.g{min-width:0}.g td{min-width:66px}.g th.hl{min-width:210px}
@media (max-width:1720px){.povs .k{display:none}.sbox{min-width:0}}
.sbox span{white-space:nowrap}
@media (max-width:1200px){.povs>span:nth-child(2),.povs>span:nth-child(3){display:none}}
@media (max-width:1360px){.sbox{min-width:0}.sbox span{display:none}}
@media (max-width:860px){.atabs{padding:0 2px}.hd>*,.sec>*,.cols>*{min-width:0}.wrap,.bar{overflow-x:auto}}
select{max-width:100%;min-width:0}.pv>*{min-width:0}
@media (max-width:1100px){.sec,.wrap{overflow-x:auto}}
'''

# Since 2026-12-27 (front door redesign): an always-open 88 px rail of areas with their names under the icons, and the
# area's pages as tabs across the top. Use areas: Home, Inbox, Plan, Close, Report, AI. Build areas: one per item.
AREA = {'Planning': 'Plan', 'Reports': 'Report', 'Boards': 'Report', 'Publish': 'Report'}
RAIL_USE = [('Home', 'Home.dc.html', None, 'Home'), ('Inbox', 'Approvals.dc.html', '9', 'Inbox'), ('Plan', 'Grid.dc.html', None, 'Planning'),
            ('Close', 'Close.dc.html', None, 'Close'), ('Report', 'Reports.dc.html', None, 'Reports'), ('AI', 'AI.dc.html', '2', 'AI')]
RAIL_BUILD = [(l, h, c, l) for _, items in BUILD for l, h, c, _s in items]
ATABS = {'Plan': [('Operating expenses', 'Grid.dc.html'), ('Workforce', 'Workforce.dc.html'), ('Revenue', 'Revenue.dc.html'), ('Capital spending', 'Capex.dc.html'),
                  ('Cash flow', 'CashFlow.dc.html'), ('Allocations', 'Allocations.dc.html'), ('Forecast roll', 'Roll.dc.html')],
         'Close': [s for _, items in USE for l, h, c, subs in items if l == 'Close' for s in subs],
         'Report': [('Reports', 'Reports.dc.html'), ('Boards', 'Boards.dc.html'), ('Publish', 'Publish.dc.html')]}

def rail(active, sub, mode='use', f=''):
    """The menu as an always-open 88 px rail: each area's icon with its name under it, and a count where work waits."""
    area = AREA.get(active, active)
    out = ['<div class="railw"><nav class="rail" aria-label="Main">',
           '<a class="rbr" href="Home.dc.html" aria-label="SolidiFi, home">SolidiFi</a>']
    for label, href, cnt, ic in (RAIL_BUILD if mode == 'build' else RAIL_USE):
        cur = (' aria-current="page"' if href == f else ' aria-current="true"') if label == area else ''
        aria = f' aria-label="{label}, {cnt} waiting"' if cnt else ''
        c = f'<span class="cnt" aria-hidden="true">{cnt}</span>' if cnt else ''
        out.append(f'<a class="nv" href="{href}"{cur}{aria}>{icon(ic, 20)}<span>{label}</span>{c}</a>')
    out.append('</nav></div>')
    return '\n'.join(out)

def atabs(active, sub, f):
    """The area's pages as tabs under the top bar. aria-current is "page" on the page itself, "true" on a view inside it."""
    area = AREA.get(active, active)
    if area not in ATABS:
        return ''
    cur = sub or active
    links = ''.join(f'<a href="{h}"{(" aria-current=\"page\"" if h == f or f == "NoAccess.dc.html" else " aria-current=\"true\"") if l == cur else ""}>{l}</a>' for l, h in ATABS[area])
    return f'<nav class="atabs" aria-label="{area} pages">{links}</nav>\n'

SEARCH_RESULTS = (
    '<ul class="sres">'
    '<li class="gh">Accounts and members</li>'
    '<li><a href="Grid.dc.html"><span>Travel and entertainment</span><span class="k">Account · Opex</span></a></li>'
    '<li><a href="MasterData.dc.html"><span>CC-410 Platform Engineering</span><span class="k">Cost centre</span></a></li>'
    '<li class="gh">Screens and reports</li>'
    '<li><a href="Grid.dc.html"><span>Opex plan, Platform Engineering</span><span class="k">Grid</span></a></li>'
    '<li><a href="Reports.dc.html"><span>Q1 income statement</span><span class="k">Report</span></a></li>'
    '<li class="gh">Work and actions</li>'
    '<li><a href="Approvals.dc.html"><span>Price per unit proposal</span><span class="k">Inbox · due Wed</span></a></li>'
    '<li><a href="Close.dc.html"><span>Go to March close</span><span class="k">Action</span></a></li>'
    '</ul>')

def search_box(mobile=False):
    head = ('<summary aria-label="Search" style="width:44px;height:44px;display:flex;align-items:center;justify-content:center;color:var(--ink)">' + icon('Search', 20, 1.7) + '</summary>') if mobile else \
           ('<summary class="sbox">' + icon('Search', 16) + '<span>Search</span><span class="kbd">Ctrl K</span></summary>')
    return (f'<details class="pop{" mpop" if mobile else ""}">{head}<div class="popb" style="min-width:{"min(360px,92vw)" if mobile else "420px"}">'
            '<label class="lab" for="q" style="display:block;margin-bottom:6px">Search everything</label>'
            '<input id="q" class="srin" type="search" placeholder="Type a name, code or action" value="travel">'
            + SEARCH_RESULTS + '</div></details>')

def pov(p, mobile=False):
    """One compact context control (UX review 6.1, squared with "Remove it everywhere"): a single line that opens to selectors and the as-of choice."""
    c = p['ctx']
    fields = c.get('pov', [['Scenario', [c['what'][2], 'Budget FY27', 'Actual']], ['Period', [c['what'][3], 'FY2027', 'Q1 2027']],
                           ['Entity', [c.get('entity', 'Meridian Group'), 'US Parent Inc', 'Europe', 'Japan KK']], ['Currency', ['USD, units', 'USD, thousands', 'Local']]])
    summ = ''.join(f'<span><span class="k">{k}</span>{v[0]}</span>' for k, v in fields[:3]) if not mobile else ''
    asx = '<span class="asx">' + icon('Clock', 14) + '<span class="iflive">Live · tx 48,217 · 4 new</span><span class="ifpast">2 Apr 09:14 · read-only</span></span>'
    head = (f'<summary class="povs" aria-label="Context and as-of">{summ}{asx}{CARET}</summary>' if not mobile else
            f'<summary aria-label="Context and as-of" style="width:44px;height:44px;display:flex;align-items:center;justify-content:center;color:var(--ink)">{icon("Clock", 20, 1.7)}</summary>')
    sel = ''.join(f'<label for="pv-{k.lower()}{"-m" if mobile else ""}">{k}</label><select id="pv-{k.lower()}{"-m" if mobile else ""}">' + ''.join(f'<option>{o}</option>' for o in v) + '</select>' for k, v in fields)
    body = (f'<div class="popb"{" style=\"min-width:min(340px,92vw)\"" if mobile else ""}><div class="pv">{sel}</div>'
            '<div class="aso"><span class="lab">As of</span>'
            '<label for="asof-live">' + icon('Clock', 14) + 'Live · latest commit 48,217</label>'
            '<label for="past-view">' + icon('Publish', 14) + '2 Apr 2027, 09:14 · commit 48,190</label>'
            '<span style="font-size:12px;color:var(--mute)">Publications and sealed points are listed here too. Choices are kept in the link, so a shared link opens the same view.</span></div></div>')
    return f'<details class="pop{" mpop" if mobile else ""}">{head}{body}</details>'

CARET = '<svg aria-hidden="true" width="10" height="10" viewBox="0 0 10 10" style="margin:0 10px 0 2px;color:var(--mute)"><path d="M2 3.5l3 3 3-3" fill="none" stroke="currentColor" stroke-width="1.3"/></svg>'

NEW_USE = [('Journal', 'Journals.dc.html', 'J'), ('What-if workspace', 'Apps.dc.html', 'W'), ('Allocation', 'Allocations.dc.html', 'A'), ('Upload a file', 'DataIn.dc.html', 'U'), ('Comment on this screen', '#', 'C')]
NEW_BUILD = [('Grid or form', 'Designer.dc.html', 'G'), ('Board', 'Boards.dc.html', 'B'), ('Rule, check or access rule', 'Studio.dc.html', 'R'), ('Account or model', 'Models.dc.html', 'M'), ('Change set', 'MasterData.dc.html', 'S'), ('Release', 'Releases.dc.html', 'L')]

def modesw(mode):
    on = 'style="background:var(--ink);color:var(--paper);border-color:var(--ink)"'
    return (f'<div class="modesw" role="group" aria-label="Mode"><a href="Home.dc.html" {on if mode != "build" else ""} aria-current="{"true" if mode != "build" else "false"}">Use</a>'
            f'<a href="Apps.dc.html" {on if mode == "build" else ""} aria-current="{"true" if mode == "build" else "false"}">Build</a></div>')

def newmenu(mode):
    items = NEW_BUILD if mode == 'build' else NEW_USE
    rows = ''.join(f'<a href="{h}">{icon("Plus", 16)}{l}<span class="kbd">N {k}</span></a>' for l, h, k in items)
    return ('<details class="pop rgt"><summary class="tbtn" aria-label="Create">' + icon('Plus', 16, 1.8) + '<span class="hide-m">New</span></summary>'
            f'<div class="popb mlist" style="min-width:280px"><span class="lab" style="display:block;padding:4px 8px">Create · {"build" if mode == "build" else "use"} mode</span>{rows}'
            '<span style="display:block;font-size:12px;color:var(--mute);padding:6px 8px 2px">Only what you may create here is listed. The server decides, not the screen.</span></div></details>')

BELL = ('<details class="pop rgt"><summary class="tbtn" aria-label="Notifications, 3 unread" style="position:relative">' + icon('Bell', 18) + '<span class="bdot" aria-hidden="true"></span></summary>'
        '<div class="popb" style="min-width:360px"><div style="display:flex;justify-content:space-between;align-items:center"><span class="lab">Notifications</span><a class="new" href="#">Mark all read</a></div>'
        '<ul class="sres"><li class="gh">Today</li>'
        '<li><a href="Approvals.dc.html"><span><b>Ana Ruiz</b> sent Opex, Platform Engineering for review</span><span class="k">10:42</span></a></li>'
        '<li><a href="DataIn.dc.html"><span>Load LB-0335 finished, 2 lines held for mapping</span><span class="k">09:58</span></a></li>'
        '<li><a href="Studio.dc.html"><span>Rule opex_benefits v4 waits for you to activate</span><span class="k">09:10</span></a></li>'
        '<li class="gh">Earlier</li><li><a href="Close.dc.html"><span>FX rates for March were approved</span><span class="k">Mon</span></a></li></ul>'
        '<a class="new" href="#">Notification settings</a></div></details>')

def avatar():
    rows = [('Profile and clearance', 'Access.dc.html'), ('Preferences: numbers, dates, density', '#'), ('Delegate my approvals', 'Access.dc.html'), ('Keyboard shortcuts  ?', '#'), ('Help and what is new', '#'), ('Sign out', 'SignIn.dc.html')]
    return ('<details class="pop rgt"><summary class="tbtn av" aria-label="Pentatope, account menu"><span>PT</span></summary>'
            '<div class="popb mlist" style="min-width:300px"><div style="padding:6px 8px 10px;border-bottom:1px solid var(--rule);margin-bottom:6px"><b>Pentatope</b><br><span style="font-size:12.5px;color:var(--mute)">FP&amp;A lead · Internal clearance · Model builder</span></div>'
            + ''.join(f'<a href="{h}">{l}</a>' for l, h in rows) + '</div></details>')

APPSW = ('<details class="pop appsw"><summary class="appb" aria-label="Application and environment">'
         '<span style="font-weight:600;font-size:14px;letter-spacing:-.01em">Meridian EPM</span><span class="tag ok" style="font-size:11px">Prod</span>' + CARET + '</summary>'
         '<div class="popb mlist" style="min-width:320px"><span class="lab" style="display:block;padding:4px 8px">Application</span>'
         '<a href="Home.dc.html">Meridian EPM<span class="tag ok" style="margin-left:auto">Production</span></a>'
         '<a href="Home.dc.html">Meridian EPM<span class="tag" style="margin-left:auto">Test</span></a>'
         '<a href="Home.dc.html">Meridian EPM<span class="tag" style="margin-left:auto">Development</span></a>'
         '<a href="Home.dc.html">Training copy<span class="tag" style="margin-left:auto">Test</span></a>'
         '<span style="display:block;font-size:12px;color:var(--mute);padding:6px 8px 2px">Switching environment keeps this screen and its context. Test and Development show a coloured band on every screen, so nobody types a real plan into a copy.</span></div></details>')

def tbar(p):
    mode = p.get('mode', 'use')
    ask = '<a class="tbtn" href="AI.dc.html" aria-label="Ask AI about this screen" title="Ask AI about this screen">' + icon('Ask', 17) + '</a>'
    return (f'<div class="tbar">{APPSW}{search_box()}{pov(p) if not p["ctx"].get("nopov") else ""}<span style="margin-left:auto"></span>'
            f'{modesw(mode)}{newmenu(mode)}{ask}{BELL}{avatar()}</div>')

def mtop(p):
    title, back = p['mtitle'], p.get('back')
    if back:
        left = (f'<a href="{back}" aria-label="Back" style="width:44px;height:44px;display:flex;align-items:center;justify-content:center;color:var(--ink)">'
                '<svg aria-hidden="true" width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7"><path d="M15 5l-7 7 7 7"/></svg></a>'
                f'<span style="font-weight:600;font-size:15.5px;letter-spacing:-.02em;white-space:nowrap;overflow:hidden;text-overflow:ellipsis">{title}</span>')
    else:
        left = '<span style="display:flex;align-items:center;gap:9px;padding-left:12px">' + LOGO.format(s=22) + '<span style="font-weight:600;font-size:15.5px;letter-spacing:-.02em">SolidiFi</span></span>'
    return ('<div class="mtop" style="position:sticky;top:0;z-index:7;min-height:56px;padding:0 4px;align-items:center;gap:2px;background:rgba(246,242,234,.97);border-bottom:1px solid var(--rule)">'
            + left + '<span style="margin-left:auto"></span>' + pov(p, True) + search_box(True) + '</div>')


def tabs(active):
    out = ['<nav class="tabs" aria-label="Main" style="position:fixed;left:0;right:0;bottom:0;z-index:6;background:rgba(246,242,234,.97);border-top:1px solid var(--ink);padding:6px 6px calc(6px + env(safe-area-inset-bottom))">']
    for l, h in TABS:
        cur = l == active
        badge = '<span style="position:absolute;top:4px;margin-left:22px;font-size:10.5px;color:#FFFFFF;background:var(--red);border-radius:8px;padding:0 5px;line-height:15px">9</span>' if l == 'Inbox' else ''
        out.append(f'<a href="{h}"{" aria-current=\"page\"" if cur else ""} style="flex:1;position:relative;min-height:50px;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:3px;text-decoration:none;color:{"var(--ink)" if cur else "var(--ink2)"};font-size:12px;{"font-weight:600" if cur else ""}">{icon("Planning" if l == "Plan" else l, 20)}{badge}{l}</a>')
    more = ''.join(f'<a href="{h}">{icon(l)}{l}</a>' for _, items in USE for l, h, _c, _s in items if l not in ('Home', 'Inbox', 'Planning', 'Close')) + \
           '<span class="lab" style="display:block;padding:8px 8px 2px">Build (view on phone)</span>' + \
           ''.join(f'<a href="{h}">{icon(l)}{l}</a>' for _, items in BUILD for l, h, _c, _s in items) + \
           '<span class="lab" style="display:block;padding:8px 8px 2px">Pentatope</span><a href="SignIn.dc.html">Sign out</a>'
    out.append('<details class="pop" style="flex:1;display:flex"><summary style="flex:1;min-height:50px;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:3px;font-size:12px;color:var(--ink2)">'
               + icon('More', 20, 2.4) + 'More</summary><div class="popb mlist">' + more + '</div></details>')
    out.append('</nav>')
    return '\n'.join(out)

RO = ('<div class="ro" role="status"><span class="lk"><svg aria-hidden="true" width="11" height="11" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2"><rect x="5" y="11" width="14" height="10"/><path d="M8 11V7a4 4 0 0 1 8 0v4"/></svg>Read-only</span>'
      '<span>You are looking at the ledger <b>as of 2 Apr 2027, 09:14</b> (commit 48,190), not live. Actions that change data are switched off; 27 commits have landed since.</span>'
      '<label class="txt go" for="asof-live" style="cursor:pointer">Back to live</label></div>')

PAGES = json.load(open(os.path.join(SRC, 'pages.json')))
for f, p in PAGES.items():
    if p.get('standalone'):
        # front door pages (2026-12-27): no shell, so each is kept whole in src/<name>.page.html and copied as is
        html = open(os.path.join(SRC, p['standalone'] + '.page.html')).read()
        open(os.path.join(OUT, f), 'w').write(html)
        print(f, len(html))
        continue
    body = open(os.path.join(SRC, p['src'] + '.body.html')).read()
    js = open(os.path.join(SRC, p['src'] + '.js')).read() if os.path.exists(os.path.join(SRC, p['src'] + '.js')) else 'class Component extends DCLogic {\n  renderVals() { return {}; }\n}\n'
    if p.get('grid'):
        js = js.replace('/*GRIDDEF*/', 'const GRID = ' + open(os.path.join(SRC, 'grids', p['grid'] + '.json')).read() + ';')
    body = body.replace('<!--MCTX-->', '')
    body = re.sub(r'(class="lab crumb">)\d\d ', r'\1', body)
    cf = p.get('css_file') or []
    cf = [cf] if isinstance(cf, str) else cf
    css = CSS + ''.join(open(os.path.join(SRC, c + '.css')).read() for c in cf)
    css = (css if css.endswith('\n') else css + '\n') + SHELL_CSS.lstrip('\n')
    html = f'''<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{p['title']}</title>
<script src="./support.js"></script>
</head>
<body>
<x-dc>
<helmet>
<link href="https://fonts.googleapis.com/css2?family=Geist:wght@400;500;600;700&family=Geist+Mono:wght@400;500&display=swap" rel="stylesheet">
<style>{css}</style>
</helmet>
<div class="pg reg-{p.get('reg', 'in')}">
<input class="live" type="radio" name="asof" id="asof-live" checked aria-label="Read live data">
<input class="past" type="radio" name="asof" id="past-view" aria-label="Read the ledger as of 2 April 2027, 09:14">
{rail(p['menu'], p.get('sub'), p.get('mode', 'use'), f)}
<div style="flex:1 1 auto;min-width:0">
{tbar(p)}
{mtop(p)}
{atabs(p['menu'], p.get('sub'), f)}{RO}
{body}
{tabs(p.get('tab'))}
</div>
</div>
</x-dc>
<script type="text/x-dc" data-dc-script data-props='{{"$preview":{{"width":1440,"height":{p['h']}}}}}'>
{js}</script>
</body>
</html>
'''
    open(os.path.join(OUT, f), 'w').write(html)
    print(f, len(html))
