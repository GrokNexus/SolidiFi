src=[('Fact','F','A loaded actual from the ledger','background:repeating-linear-gradient(135deg,#EFE9DD 0 6px,#E7E0D2 6px 7px)'),
('Reported','R','An entity\u2019s reported figure',''),('Reconciling','\u2248','Booked to reconcile two sources',''),('Topside','T','A group journal, approved',''),
('Input','','Typed by a planner',''),('Spread','\u21e3','Split from a parent by ledger.spread',''),('Driver','\u0192','A driver value a rule reads',''),
('Override','!','Typed over a calculated value',''),('Bridge','\u21c4','Carries a balance between models',''),('Calculated','=','Made by a rule on read',''),
('Received','\u21b3','Brought in by a contract',''),('Missing','','No value: blank, never 0','')]
flags=[('Locked input','lock','Lock mark: input stopped for this period'),('Locked, all','hatch','Diagonal hatch: the period is closed'),('Read only','dots','Dotted ground: outside your write scope'),
('Not in model','cross','Cross-hatch: the model doesn\u2019t hold the account'),('Invalid combination','red','Red slash: the links refuse it'),
('Hidden detail','row','Its own row, with the amount and no drill'),('In workspace','dash','Dashed outline: a what-if, not the main line'),
('Proposed','dotline','Dotted outline: pending approval'),('Comment','tri','Corner: filled live, outlined stale'),('Finding','dia','\u25c6 an AI finding on the cell'),('Not submitted','dirty','Blue dot and blue figure until you submit')]
rows=[]
for n,g,w,bg in src:
    val = '' if n=='Missing' else '12,400'
    rows.append(f'<tr><th scope="row">{n}</th><td><span class="cell" style="{bg}"><span class="gl">{g}</span>{val}</span></td><td class="mono" style="font-size:13px">{g if g else "none"}</td><td>{w}</td></tr>')
pat={'lock':'','hatch':'background:repeating-linear-gradient(135deg,#EFE9DD 0 6px,#E7E0D2 6px 7px)','dots':'background:radial-gradient(#CFC6B5 1px,transparent 1.3px) 0 0/6px 6px',
'cross':'background:repeating-linear-gradient(45deg,transparent 0 5px,#DCD3C3 5px 6px),repeating-linear-gradient(135deg,transparent 0 5px,#DCD3C3 5px 6px)',
'red':'background:linear-gradient(135deg,transparent 47%,#B83A16 47% 53%,transparent 53%)','row':'','dash':'outline:1.5px dashed #16130F;outline-offset:-3px',
'dotline':'outline:1.5px dotted #16130F;outline-offset:-3px','tri':'','dia':'','dirty':'background:#FFFFFF;color:#2F5D8A;font-weight:600'}
frows=[]
for n,k,w in flags:
    mark=''
    if k=='lock': mark='<svg aria-hidden="true" width="10" height="10" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" style="position:absolute;top:4px;left:5px"><rect x="5" y="11" width="14" height="10"/><path d="M8 11V7a4 4 0 0 1 8 0v4"/></svg>'
    elif k=='tri': mark='<span style="position:absolute;top:0;right:0;border-top:8px solid #16130F;border-left:8px solid transparent"></span>'
    elif k=='dia': mark='<span class="gl" style="color:#B83A16">\u25c6</span>'
    elif k=='dirty': mark='<span style="position:absolute;left:4px;top:50%;width:6px;height:6px;margin-top:-3px;border-radius:50%;background:#2F5D8A"></span>'
    cell = '<span style="font-size:13px;color:var(--ink2)">Detail you\u2019re not cleared for</span>' if k=='row' else f'<span class="cell" style="{pat[k]}">{mark}12,400</span>'
    frows.append(f'<tr><th scope="row">{n}</th><td>{cell}</td><td>{w}</td></tr>')
t=open('src/ds.tmpl.html').read().replace('@@SRC@@','\n'.join(rows)).replace('@@FLAGS@@','\n'.join(frows))
open('src/ds.body.html','w').write(t)
