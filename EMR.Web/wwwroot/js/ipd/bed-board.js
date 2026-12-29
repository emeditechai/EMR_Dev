/* IPD > Bed Board (Phase 2, SQLScripts/2431; 2645 speed and layout): live beds, side panel actions, reservations, housekeeping, census.
   Loading: the page comes with grey placeholders; the beds come first (BoardData, ~0.15 s on a cold server), then bill / advance / balance
   of the occupied beds (BoardMoney) fill the tiles and the panel. Page links (patient, current bill, admit to the bed) come per bed from
   the server, encrypted (D.links). The board refreshes every minute while the tab is visible and is redrawn only when something changed.
   Filters: building / floor / ward / bed category / find (press "/"), status chips with counts (also the legend), KPI cards as filters.
   Tile size and folded wards are remembered on this computer (no patient data is stored). */
(function () {
    'use strict';
    const C = window.IpdPage || {}, base = C.base, can = C.can || {}, E = Ipd.esc, $id = id => document.getElementById(id);
    const REFRESH_MS = 60000, MONEY_MS = 180000;
    let D = { beds: [], staff: [], reservations: [], cleaning: [], links: {} }, money = new Map(), moneyAt = 0, moneyFailed = false;
    let current = null, sig = '', loadedAt = 0, busy = false, pending = null, first = true, status = '', timer, moneySeq = 0;
    const STATUS = {
        Available: { c: '#16a34a', i: 'bi-check-circle-fill', t: 'Available' }, Occupied: { c: '#dc2626', i: 'bi-person-fill', t: 'Occupied' },
        Reserved: { c: '#d97706', i: 'bi-calendar-check-fill', t: 'Reserved' }, Cleaning: { c: '#0891b2', i: 'bi-bucket-fill', t: 'Cleaning' },
        Blocked: { c: '#64748b', i: 'bi-slash-circle-fill', t: 'Blocked' }, Maintenance: { c: '#64748b', i: 'bi-tools', t: 'Maintenance' }
    };
    const st = s => STATUS[s] || { c: '#94a3b8', i: 'bi-question-circle', t: s || 'Unknown' };
    const group = s => s === 'Maintenance' ? 'Blocked' : s;                     // the Blocked chip covers maintenance too
    const leaving = b => b.Status === 'Occupied' && (b.AdmStatus === 'DISCHARGE_ADVISED' || b.AdmStatus === 'BILL_FINAL');
    const coll = new Intl.Collator(undefined, { numeric: true, sensitivity: 'base' });   // bed 2 before bed 10
    const mins = m => m >= 60 ? Math.floor(m / 60) + 'h ' + (m % 60) + 'm' : m + 'm';
    const clock = d => d.toLocaleTimeString('en-US', { hour: '2-digit', minute: '2-digit' });
    const val = id => ($id(id)?.value || '');
    const linkOf = b => (D.links || {})[String(b.BedId)] || {};
    const go = url => { if (url) location.href = url; };

    // ── preferences of this computer (no patient data) ──
    const PREF = 'ipd.bedboard.v1';
    const prefs = (() => { try { return Object.assign({ density: 'comfortable', folded: [] }, JSON.parse(localStorage.getItem(PREF) || '{}')); } catch { return { density: 'comfortable', folded: [] }; } })();
    const savePrefs = () => { try { localStorage.setItem(PREF, JSON.stringify(prefs)); } catch { /* private window */ } };

    // ── loading ──
    async function load(opts = {}) {
        // a reload asked for during a load (after an action) runs once that load ends, so the board never keeps the state from before the action
        if (busy) { if (opts.force || opts.money) pending = { force: true, money: !!(opts.money || pending?.money) }; return; }
        busy = true; setBusy(true);
        try {
            const d = await Ipd.get(base + 'BoardData') || {};
            ['beds', 'staff', 'reservations', 'cleaning'].forEach(k => { d[k] = d[k] || []; });
            const s = JSON.stringify([d.beds, d.reservations, d.cleaning]);
            loadedAt = Date.now();
            if (s !== sig || opts.force || first) { D = d; D.links = d.links || {}; sig = s; draw(); showGoJob(); }
            else { D.links = d.links || D.links; D.staff = d.staff; }   // nothing changed on the board: keep the screen as it is
            first = false; stamp();
            if (opts.money || !moneyAt || Date.now() - moneyAt > MONEY_MS) loadMoney();
        } catch (e) {
            if (first) {
                $id('board').setAttribute('aria-busy', 'false');
                $id('board').innerHTML = `<div class="ipdx-card p-4 text-center"><i class="bi bi-wifi-off fs-3 text-muted d-block mb-2"></i><div class="mb-2">${E(e.message)}</div>
                    <button type="button" class="btn btn-sm btn-primary" data-retry><i class="bi bi-arrow-clockwise me-1"></i>Try again</button></div>`;
                $id('kpis').innerHTML = '';
                $id('asOf').textContent = 'Not loaded';
            } else stamp(e.message);
        } finally { busy = false; setBusy(false); if (pending) { const p = pending; pending = null; load(p); } }
    }
    async function loadMoney() {
        const my = ++moneySeq;   // only the latest answer is painted
        if (!D.beds.some(b => b.AdmissionId)) { money = new Map(); moneyAt = Date.now(); return; }
        try {
            const rows = await Ipd.get(base + 'BoardMoney') || [];
            if (my !== moneySeq) return;
            money = new Map(rows.map(r => [r.AdmissionId, r])); moneyAt = Date.now(); moneyFailed = false;
        } catch { if (my !== moneySeq) return; moneyFailed = true; }   // the board works without it; the panel says so
        paintMoney();
        loadChips();
    }
    // 2698: TPA status chip (Hospital Settings > IPD > TPA); nothing when switched off
    let tpaChips = new Map();
    async function loadChips() {
        try { const rows = await Ipd.get(base + 'TpaChips') || []; tpaChips = new Map(rows.map(r => [r.AdmissionId, r])); } catch { return; }
        document.querySelectorAll('#board [data-tpa]').forEach(el => { el.innerHTML = chipHtml(tpaChips.get(Number(el.dataset.tpa))); });
    }
    const chipHtml = c => !c ? '' : (`<span class="badge ${c.Overdue ? 'text-bg-danger' : 'text-bg-info'}" title="TPA status">${E(String(c.Status).replace(/_/g, ' ').toLowerCase())}</span>`);
    function setBusy(on) {
        $id('refresh').querySelector('i').classList.toggle('bb-spin', on);
        $id('refresh').disabled = on;
    }
    function stamp(err) {
        const el = $id('asOf');
        el.classList.toggle('text-danger', !!err);
        el.innerHTML = err ? `<i class="bi bi-exclamation-triangle"></i>Not refreshed · showing ${clock(new Date(loadedAt || Date.now()))}`
            : `<span class="bb-dot"></span>Live · updated ${clock(new Date(loadedAt))}`;
        el.title = err ? err + ' The board tries again within a minute.' : 'The board refreshes every minute while this tab is open.';
    }

    // ── drawing ──
    function draw() { filters(); kpis(); chips(); render(); reservations(); housekeeping(); refreshPanel(); }

    function kpis() {
        const n = s => D.beds.filter(b => group(b.Status) === s).length, total = D.beds.length, occ = n('Occupied'), lv = D.beds.filter(leaving).length;
        const overdue = D.cleaning.filter(c => c.Status !== 'DONE' && c.Status !== 'CANCELLED' && c.Overdue).length;
        const k = (key, label, v, sub, cls) => key == null
            ? `<div class="bb-kpi ${cls || ''}"><small>${label}</small><b>${v}</b><span>${sub}</span></div>`
            : `<button type="button" class="bb-kpi ${cls || ''} ${key && status === key ? 'active' : ''}" data-kpi="${key}"${key ? ` aria-pressed="${status === key}"` : ''} title="${key ? 'Show only these beds (click again for all)' : 'Show every bed'}"><small>${label}</small><b>${v}</b><span>${sub}</span></button>`;
        $id('kpis').innerHTML = k('', 'Total beds', total, 'active beds')
            + k('Occupied', 'Occupied', occ, 'patients in a bed', occ ? 'bad' : '')
            + k('Available', 'Available', n('Available'), 'ready to admit', 'good')
            + k('Discharge', 'Going home', lv, 'advised / bill final', lv ? 'warn' : '')
            + k('Reserved', 'Reserved', n('Reserved'), 'planned admissions')
            + k('Cleaning', 'Cleaning', n('Cleaning'), overdue ? overdue + ' over SLA' : 'housekeeping', overdue ? 'bad' : '')
            + k('Blocked', 'Blocked', n('Blocked'), 'out of use')
            + k(null, 'Occupancy', total ? Math.round(100 * occ / total) + '%' : '—', 'occupied / total', 'accent');
        const ra = D.reservations.filter(r => r.Status === 'ACTIVE').length, ho = D.cleaning.filter(c => c.Status !== 'DONE' && c.Status !== 'CANCELLED').length;
        $id('resCount').textContent = ra || ''; $id('hkCount').textContent = ho || '';
    }

    function fillSelect(id, pairs) {
        const el = $id(id), keep = el.value;
        el.innerHTML = '<option value="">All</option>' + pairs.map(([v, t]) => `<option value="${E(v)}">${E(t)}</option>`).join('');
        el.value = pairs.some(([v]) => String(v) === keep) ? keep : '';
        // a filter with one choice narrows nothing: hide it (building / floor of a one-building hospital)
        const col = document.querySelector(`[data-col="${id}"]`);
        if (col) col.classList.toggle('d-none', pairs.length < 2 && !el.value);
    }
    function filters() {
        const uniq = (list, k, t) => [...new Map(list.filter(b => b[k] != null).map(b => [b[k], b[t] ?? ''])).entries()].sort((x, y) => coll.compare(String(x[1]), String(y[1])));
        fillSelect('fBuilding', uniq(D.beds, 'BuildingId', 'BuildingName'));
        const b1 = D.beds.filter(b => !val('fBuilding') || String(b.BuildingId) === val('fBuilding'));
        fillSelect('fFloor', uniq(b1, 'FloorId', 'FloorName'));
        const b2 = b1.filter(b => !val('fFloor') || String(b.FloorId) === val('fFloor'));
        fillSelect('fWard', uniq(b2, 'WardId', 'WardName'));
        const b3 = b2.filter(b => !val('fWard') || String(b.WardId) === val('fWard'));
        fillSelect('fCat', uniq(b3, 'BedCategoryId', 'BedCategoryName'));
    }
    /** Beds after the place filters and the search (the status chips count these). */
    function located() {
        const bl = val('fBuilding'), fl = val('fFloor'), w = val('fWard'), cat = val('fCat'), q = val('fSearch').trim().toLowerCase();
        return D.beds.filter(b => (!bl || String(b.BuildingId) === bl) && (!fl || String(b.FloorId) === fl) && (!w || String(b.WardId) === w) && (!cat || String(b.BedCategoryId) === cat)
            && (!q || [b.BedNumber, b.RoomNumber, b.PatientName, b.IpNo, b.PatientCode, b.ResPatientName, b.WardName, b.BedCategoryName, b.ConsultantName].join(' ').toLowerCase().includes(q)));
    }
    const byStatus = (b, key) => !key || (key === 'Discharge' ? leaving(b) : group(b.Status) === key);
    const anyFilter = () => !!(val('fBuilding') || val('fFloor') || val('fWard') || val('fCat') || val('fSearch').trim() || status);

    const CHIPS = [['', 'All'], ['Available', 'Available'], ['Occupied', 'Occupied'], ['Discharge', 'Going home'], ['Reserved', 'Reserved'], ['Cleaning', 'Cleaning'], ['Blocked', 'Blocked / maintenance']];
    function chips() {
        const list = located();
        $id('chips').innerHTML = CHIPS.map(([key, label]) => {
            const color = key === 'Discharge' ? '#7c3aed' : key ? st(key).c : null, on = status === key;
            return `<button type="button" class="bb-chip ${on ? 'active' : ''}" data-chip="${key}" aria-pressed="${on}">${color ? `<i style="background:${color}"></i>` : ''}${label}<b>${list.filter(b => byStatus(b, key)).length}</b></button>`;
        }).join('');
    }

    function render() {
        const list = located().filter(b => byStatus(b, status)), groups = new Map(), wardAll = new Map();
        D.beds.forEach(b => { if (!wardAll.has(b.WardId)) wardAll.set(b.WardId, []); wardAll.get(b.WardId).push(b); });
        list.forEach(b => { if (!groups.has(b.WardId)) groups.set(b.WardId, { w: b, beds: [] }); groups.get(b.WardId).beds.push(b); });
        const board = $id('board'), focused = board.contains(document.activeElement) ? document.activeElement.closest('[data-bed]')?.dataset.bed : null;
        board.classList.toggle('bb-compact', prefs.density === 'compact');
        board.setAttribute('aria-busy', 'false');
        board.innerHTML = [...groups.values()].map(g => wardCard(g, wardAll.get(g.w.WardId) || g.beds)).join('') || empty();
        if (focused) board.querySelector(`[data-bed="${focused}"]`)?.focus({ preventScroll: true });   // keyboard users keep their place after a refresh
        $id('clearAll').classList.toggle('d-none', !anyFilter());
        document.querySelectorAll('[data-density]').forEach(x => { const on = x.dataset.density === prefs.density; x.classList.toggle('active', on); x.setAttribute('aria-pressed', on); });
    }
    function empty() {
        return `<div class="ipdx-card ipdx-empty"><i class="bi bi-grid-3x3-gap"></i>${D.beds.length ? 'No bed matches the filters.' : 'This branch has no active bed (Master &gt; IPD &gt; Beds).'}
            ${anyFilter() ? '<div class="mt-2"><button type="button" class="btn btn-sm btn-outline-primary" data-clear-filters>Clear filters</button></div>' : ''}</div>`;
    }
    function wardCard(g, wardBeds) {
        const w = g.w, folded = prefs.folded.includes(w.WardId), t = wardBeds.length;
        const c = s => wardBeds.filter(b => group(b.Status) === s).length, o = c('Occupied'), pct = t ? Math.round(100 * o / t) : 0;
        const beds = g.beds.slice().sort((x, y) => coll.compare(String(x.RoomNumber ?? ''), String(y.RoomNumber ?? '')) || coll.compare(String(x.BedNumber ?? ''), String(y.BedNumber ?? '')));
        const mini = [['Occupied', 'occupied'], ['Available', 'free'], ['Reserved', 'reserved'], ['Cleaning', 'cleaning'], ['Blocked', 'blocked']]
            .filter(([s]) => c(s)).map(([s, l]) => `<span><i style="background:${st(s).c}"></i>${c(s)} ${l}</span>`).join('');
        const going = wardBeds.filter(leaving).length;
        return `<section class="ipdx-card bb-ward mb-3 ${folded ? 'folded' : ''}" data-ward="${w.WardId}">
            <div class="bb-ward-h">
                <button type="button" class="bb-fold" data-fold="${w.WardId}" aria-expanded="${!folded}" aria-controls="bbw${w.WardId}" title="${folded ? 'Open' : 'Fold'} the ward"><i class="bi bi-chevron-down"></i></button>
                <div class="flex-grow-1 min-w-0">
                    <div class="d-flex flex-wrap align-items-center gap-2"><span class="fw-bold">${E(w.WardName)}</span>${w.WardType ? `<span class="ipd-pill muted">${E(w.WardType)}</span>` : ''}${w.WardGender && !/unisex/i.test(w.WardGender) ? `<span class="ipd-pill info">${E(w.WardGender)}</span>` : ''}
                        <span class="small text-muted">${E([w.WardDepartment, w.FloorName, w.BuildingName].filter(Boolean).join(' · '))}</span></div>
                    <div class="bb-mini">${mini}${going ? `<span><i style="background:#7c3aed"></i>${going} going home</span>` : ''}</div>
                </div>
                <div class="bb-occ text-end"><b>${pct}%</b><span>${o} / ${t} occupied</span><div class="occ-bar"><span style="width:${pct}%"></span></div></div>
            </div>
            <div class="bb-grid" id="bbw${w.WardId}">${beds.map(tile).join('')}</div></section>`;
    }
    const moneyHtml = m => m && Number(m.BalanceDue) > 0 ? `<span class="money-due">${Ipd.money(m.BalanceDue)} due</span>` : '';
    function tile(b) {
        const s = st(b.Status);
        let body = '';
        if (b.Status === 'Occupied') {
            body = `<div class="bb-name" title="${E(b.PatientName)}">${E(b.PatientName)}</div>
                <div class="bb-sub">${E([b.AgeText, (b.Gender || '').charAt(0)].filter(Boolean).join(' / '))} · Day ${b.DayCount}${b.ConsultantName ? ' · ' + E(b.ConsultantName) : ''}</div>
                <div class="bb-row"><span class="font-monospace">${E(b.IpNo)}</span><span data-money="${b.AdmissionId}">${moneyHtml(money.get(b.AdmissionId))}</span></div>
                <div class="bb-row" data-tpa="${b.AdmissionId}">${chipHtml(tpaChips.get(b.AdmissionId))}</div>
                ${leaving(b) ? `<div class="bb-going" title="${b.AdmStatus === 'BILL_FINAL' ? 'Final bill made: the gate pass frees the bed' : 'Discharge advised'}"><i class="bi bi-box-arrow-right"></i><span>${b.AdmStatus === 'BILL_FINAL' ? 'Bill final · gate pass due' : 'Discharge advised'}${b.PlannedDischargeAt ? ' · ' + Ipd.dt(b.PlannedDischargeAt) : ''}</span></div>` : ''}`;
        } else if (b.Status === 'Reserved') {
            body = `<div class="bb-name">${E(b.ResPatientName || 'Reserved')}</div><div class="bb-sub">${b.ExpectedAdmitAt ? 'Expected ' + Ipd.dt(b.ExpectedAdmitAt) : E(b.StatusReason || '')}</div>
                ${b.ReservedUntil ? `<div class="bb-sub">Held until ${Ipd.dt(b.ReservedUntil)}</div>` : ''}`;
        } else if (b.Status === 'Cleaning') {
            const sla = Number(b.SlaMinutes) || 0, mn = Number(b.CleaningMinutes) || 0, over = sla > 0 && mn > sla, pct = sla ? Math.min(100, Math.round(100 * mn / sla)) : 0;
            body = `<div class="bb-sub">${b.CleaningStatus === 'IN_PROGRESS' ? 'Cleaning in progress' : 'Waiting for housekeeping'}${b.CleaningStaff ? ' · ' + E(b.CleaningStaff) : ''}</div>
                ${b.CleaningMinutes != null ? `<div class="bb-sla ${over ? 'over' : ''}"><span style="width:${pct}%"></span></div><div class="bb-sub ${over ? 'text-danger fw-semibold' : ''}">${mins(mn)}${sla ? ' of ' + sla + 'm SLA' : ''}</div>` : ''}`;
        } else if (b.Status === 'Available') body = '<div class="bb-ready"><i class="bi bi-check2"></i>Ready to admit</div>';
        else body = `<div class="bb-sub">${E(b.StatusReason || s.t)}</div>`;
        const pill = (cls, text, title) => `<span class="ipd-pill ${cls}"${title ? ` title="${E(title)}"` : ''}>${text}</span>`;
        const flags = (b.IsIcu ? pill('alert', 'ICU') : '') + (b.IsVentilator && b.Status !== 'Occupied' ? pill('info', 'VENT', 'Ventilator capable') : '')
            + (b.IsIsolation ? pill('warn', 'ISO', 'Isolation bed') : '') + (b.IsMlc ? pill('alert', 'MLC', 'Medico-legal case') : '')
            + (b.KnownAllergies ? pill('alert', 'ALG', 'Allergies: ' + b.KnownAllergies) : '')
            // SQLScripts/2575: isolation of the patient, code status, escalation waiting for the doctor
            + (b.IsolationType ? pill('warn', E(b.IsolationType.slice(0, 3)), b.IsolationType.toLowerCase() + ' isolation') : '')
            + (b.CodeStatus && b.CodeStatus !== 'FULL' ? pill('alert', E(b.CodeStatus.replace('_', '+')), 'Code status') : '')
            + (b.OpenEscalations > 0 ? pill('alert', '<i class="bi bi-telephone-outbound"></i>', 'Escalation waiting for the doctor') : '');
        const label = [b.BedNumber, s.t, b.PatientName || b.ResPatientName, leaving(b) ? 'going home' : ''].filter(Boolean).join(', ');
        return `<button type="button" class="bb-tile st-${E(b.Status)}${current === b.BedId ? ' sel' : ''}" data-bed="${b.BedId}" style="--bb:${s.c}" aria-label="${E(label)}">
            <div class="bb-top"><span class="bb-bn">${E(b.BedNumber)}</span><span class="bb-st"><i class="bi ${s.i}"></i><span class="bb-st-t">${E(s.t)}</span></span></div>
            <div class="bb-room">${E([b.RoomNumber, b.BedCategoryName].filter(Boolean).join(' · '))}</div>
            <div class="bb-body">${body}</div>${flags ? `<div class="bb-flags">${flags}</div>` : ''}</button>`;
    }
    function paintMoney() {
        document.querySelectorAll('#board [data-money]').forEach(el => { el.innerHTML = moneyHtml(money.get(Number(el.dataset.money))); });
        const x = $id('bpMoney'), b = current && D.beds.find(y => y.BedId === current);
        if (x && b) x.innerHTML = moneyRows(b);
    }
    function moneyRows(b) {
        const m = money.get(b.AdmissionId);
        if (!m) return `<dt>Bill / balance</dt><dd class="text-muted">${moneyFailed ? 'Not loaded (refresh to try again)' : 'Loading…'}</dd>`;
        const bal = Number(m.BalanceDue);
        return `<dt>Bill / advance</dt><dd>${Ipd.money(m.BillNow)} / ${Ipd.money(m.NetAdvance)}</dd>
            <dt>Balance</dt><dd><span class="${bal > 0 ? 'money-due' : 'money-ok'}">${Ipd.money(Math.abs(bal))}${bal < 0 ? ' refundable' : ''}</span></dd>`;
    }

    // ── side panel ──
    function act(label, cls, fn, icon) { return { label, cls, fn, icon }; }
    const panelOpen = () => $id('bedPanel').classList.contains('show');
    // the state of a bed that its history depends on: when it changes (an action, another user), the history is read again
    const bedSig = b => [b.Status, b.StatusSince, b.AdmissionId, b.AdmStatus, b.ReservationId, b.CleaningTaskId, b.CleaningStatus].join('|');
    let panelSig = '';
    function refreshPanel() {
        if (!current || !panelOpen()) return;
        const b = D.beds.find(x => x.BedId === current);
        if (b) panel(b, bedSig(b) === panelSig); else bootstrap.Offcanvas.getInstance($id('bedPanel'))?.hide();
    }
    function panel(b, keepHistory) {
        const sameBed = current === b.BedId, oldHist = keepHistory && sameBed ? $id('bpHist')?.innerHTML : null;
        current = b.BedId; panelSig = bedSig(b);
        document.querySelectorAll('#board .bb-tile.sel').forEach(t => t.classList.remove('sel'));
        document.querySelector(`#board .bb-tile[data-bed="${b.BedId}"]`)?.classList.add('sel');
        const s = st(b.Status), L = linkOf(b);
        $id('bpTitle').innerHTML = `${E(b.BedNumber)} <span class="ipd-pill" style="background:${s.c}22;color:${s.c}"><i class="bi ${s.i}"></i>${E(s.t)}</span>`;
        $id('bpSub').textContent = [b.WardName, b.RoomNumber ? 'Room ' + b.RoomNumber : '', b.BedCategoryName, b.FloorName].filter(Boolean).join(' · ');
        const kv = (k, v) => v ? `<dt>${k}</dt><dd>${v}</dd>` : '';
        let html = '<dl class="kv mb-3">', acts = [];
        if (b.Status === 'Occupied') {
            html += kv('Patient', `<b>${E(b.PatientName)}</b><div class="small text-muted">${E(b.PatientCode)} · ${E(b.AgeText)} / ${E(b.Gender || '')}</div>`) + kv('IP No.', `<span class="font-monospace">${E(b.IpNo)}</span>`)
                + kv('Admitted', Ipd.dt(b.AdmissionAt) + ` · Day ${b.DayCount}`) + kv('In this bed since', Ipd.dt(b.OccupiedSince)) + kv('Consultant', E(b.ConsultantName))
                + kv('Payer', E(Ipd.payer(b.PayerType))) + `<div id="bpMoney" style="display:contents">${moneyRows(b)}</div>`
                + kv('Discharge', leaving(b) ? `<span class="bb-going m-0"><i class="bi bi-box-arrow-right"></i><span>${b.AdmStatus === 'BILL_FINAL' ? 'Bill final · gate pass due' : 'Advised'}${b.DischargeType && b.DischargeType !== 'NORMAL' ? ' (' + E(b.DischargeType) + ')' : ''}</span></span>${b.PlannedDischargeAt ? `<div class="small text-muted">Planned ${Ipd.dt(b.PlannedDischargeAt)}</div>` : ''}` : '')
                + kv('Expected discharge', leaving(b) ? '' : Ipd.dt(b.ExpectedDischargeAt)) + kv('Allergies', b.KnownAllergies ? `<span class="text-danger">${E(b.KnownAllergies)}</span>` : '');
            if (L.patient) acts.push(act('Open patient', 'btn-primary', () => go(L.patient), 'bi-person-badge'));
            if (L.bill) acts.push(act('Current bill', 'btn-light border', () => go(L.bill), 'bi-calculator'));
            if (can.transfer) acts.push(act('Transfer / ICU shift', 'btn-warning', () => Ipd.transferDialog({ admissionId: b.AdmissionId, who: b.PatientName + ' (' + b.BedNumber + ')', transferUrl: base + 'Transfer', bedsUrl: base + 'TransferBeds', onDone: () => load({ force: true, money: true }) }), 'bi-arrow-left-right'));
            if (can.swap) acts.push(act('Swap with another patient', 'btn-light border', () => swap(b), 'bi-shuffle'));
        } else if (b.Status === 'Available') {
            html += kv('Status', 'Clean and ready') + kv('Since', Ipd.dt(b.StatusSince)) + kv('Note', E(b.StatusReason)) + kv('Bed', [b.IsIcu ? 'ICU' : '', b.IsVentilator ? 'ventilator capable' : '', b.IsIsolation ? 'isolation' : ''].filter(Boolean).join(', '));
            if (L.admit) acts.push(act('Admit to this bed', 'btn-success', () => go(L.admit), 'bi-person-plus'));
            if (can.reserve) acts.push(act('Reserve', 'btn-warning', () => reserve(b), 'bi-calendar-check'));
            if (can.block) { acts.push(act('Block', 'btn-light border', () => setStatus(b, 'Blocked'), 'bi-slash-circle')); acts.push(act('Under maintenance', 'btn-light border', () => setStatus(b, 'Maintenance'), 'bi-tools')); }
        } else if (b.Status === 'Reserved') {
            html += kv('Reserved for', `<b>${E(b.ResPatientName || '')}</b> ${E(b.ResPhone || '')}`) + kv('Expected', Ipd.dt(b.ExpectedAdmitAt)) + kv('Held until', Ipd.dt(b.ReservedUntil)) + kv('Note', E(b.StatusReason));
            if (L.admit) acts.push(act('Admit (reserved patient)', 'btn-success', () => go(L.admit), 'bi-person-plus'));
            if (can.release && b.ReservationId) acts.push(act('Release reservation', 'btn-light border', () => release(b.ReservationId), 'bi-x-circle'));
            else if (!b.ReservationId && can.block) acts.push(act('Make available (no reservation on record)', 'btn-light border', () => setStatus(b, 'Available'), 'bi-check2-circle'));
        } else if (b.Status === 'Cleaning') {
            html += kv('Cleaning', E(b.CleaningType || 'Bed cleaning')) + kv('Requested', Ipd.dt(b.CleaningRequestedAt)) + kv('Waiting', b.CleaningMinutes != null ? mins(b.CleaningMinutes) + ' (SLA ' + b.SlaMinutes + ' min)' : '')
                + kv('Staff', E(b.CleaningStaff)) + kv('Started', Ipd.dt(b.CleaningStartedAt));
            if (can.housekeeping && b.CleaningTaskId) {
                if (b.CleaningStatus !== 'IN_PROGRESS') acts.push(act('Start cleaning', 'btn-info', () => cleaning(b.CleaningTaskId, 'START'), 'bi-play'));
                acts.push(act('Cleaning done · bed ready', 'btn-success', () => cleaning(b.CleaningTaskId, 'DONE'), 'bi-check2-circle'));
            } else if (can.block) acts.push(act('Make available', 'btn-success', () => setStatus(b, 'Available'), 'bi-check2-circle'));
        } else {
            html += kv('Reason', E(b.StatusReason)) + kv('Since', Ipd.dt(b.StatusSince));
            if (can.block) acts.push(act('Make available', 'btn-success', () => setStatus(b, 'Available'), 'bi-check2-circle'));
        }
        html += '</dl><div class="d-grid gap-2 mb-3" id="bpActs"></div><div class="fw-semibold small text-uppercase text-muted mb-1">History</div><div id="bpHist" class="small text-muted">Loading…</div>';
        $id('bpBody').innerHTML = html;
        const box = $id('bpActs');
        acts.forEach(a => { const btn = document.createElement('button'); btn.type = 'button'; btn.className = 'btn btn-sm ' + a.cls; btn.innerHTML = `<i class="bi ${a.icon} me-1"></i>${E(a.label)}`; btn.addEventListener('click', a.fn); box.appendChild(btn); });
        if (!acts.length) box.innerHTML = '<div class="small text-muted">No action for your role.</div>';
        if (oldHist != null) $id('bpHist').innerHTML = oldHist; else bedHistory(b.BedId);
        if (!panelOpen()) bootstrap.Offcanvas.getOrCreateInstance($id('bedPanel')).show();
    }
    async function bedHistory(bedId) {
        try {
            const h = await Ipd.get(base + 'History?bedId=' + bedId);
            if (current !== bedId) return;
            const rows = (h.log || []).slice(0, 15).map(l => `<div class="d-flex gap-2 border-bottom py-1"><span class="text-nowrap">${Ipd.dt(l.CreatedDate)}</span><span><b>${E(l.ToStatus)}</b> ${E(l.Reason || '')}${l.IpNo ? ' · ' + E(l.IpNo) : ''}<div class="text-muted">${E(l.CreatedByName || '')}</div></span></div>`).join('');
            const pts = (h.patients || []).slice(0, 8).map(p => `<div class="py-1 border-bottom"><span class="font-monospace">${E(p.IpNo)}</span> ${E(p.PatientName)}<div class="text-muted">${Ipd.dt(p.FromAt)} → ${p.ToAt ? Ipd.dt(p.ToAt) : 'now'} · ${E(p.MoveType)}${p.EndType ? ' / ' + E(p.EndType) : ''}</div></div>`).join('');
            $id('bpHist').innerHTML = (rows || '<div>No status change recorded yet.</div>') + (pts ? '<div class="fw-semibold small text-uppercase text-muted mt-3 mb-1">Patients in this bed</div>' + pts : '');
        } catch (e) { if (current === bedId) $id('bpHist').textContent = e.message; }
    }
    $id('bedPanel').addEventListener('hidden.bs.offcanvas', () => { current = null; document.querySelectorAll('#board .bb-tile.sel').forEach(t => t.classList.remove('sel')); });

    // ── actions ──
    async function done(r, msg) { if (!r.success) { Ipd.error(r.error); return false; } Ipd.toast(msg); await load({ force: true, money: true }); return true; }
    async function setStatus(b, to) {
        let reason = null;
        if (to !== 'Available') { reason = await Ipd.reason(to === 'Blocked' ? 'Block bed ' + b.BedNumber : 'Bed ' + b.BedNumber + ' under maintenance', 'Reason'); if (!reason) return; }
        else if (!await Ipd.confirm('Make bed ' + b.BedNumber + ' available?', b.Status === 'Cleaning' ? 'The open cleaning job is closed.' : '', 'Make available')) return;
        await done(await Ipd.post(base + 'SetStatus', { BedId: b.BedId, Status: to, Reason: reason }), 'Bed ' + b.BedNumber + ' ' + to.toLowerCase());
    }
    async function release(id) {
        const reason = await Ipd.reason('Release the reservation', 'Reason'); if (!reason) return;
        await done(await Ipd.post(base + 'ReleaseReservation', { ReservationId: id, Reason: reason }), 'Reservation released');
    }
    async function cleaning(id, action) {
        let staff = null;
        if (D.staff.length) {
            const opts = {}; D.staff.forEach(s => { opts[s.UserId] = s.Name; });
            const r = await Swal.fire({ title: action === 'START' ? 'Start cleaning' : 'Cleaning done', input: 'select', inputOptions: opts, inputPlaceholder: 'Housekeeping staff (optional)', showCancelButton: true, confirmButtonText: action === 'START' ? 'Start' : 'Bed ready' });
            if (!r.isConfirmed) return; staff = Number(r.value) || null;
        } else if (!await Ipd.confirm(action === 'START' ? 'Start cleaning?' : 'Cleaning done?', '', 'Yes')) return;
        await done(await Ipd.post(base + 'Cleaning', { CleaningTaskId: id, Action: action, StaffUserId: staff }), action === 'START' ? 'Cleaning started' : 'Bed is ready');
    }
    async function swap(b) {
        const others = D.beds.filter(x => x.Status === 'Occupied' && x.AdmissionId && x.AdmissionId !== b.AdmissionId);
        if (!others.length) { Ipd.error('No other admitted patient to swap with.'); return; }
        const opts = {}; others.forEach(o => { opts[o.AdmissionId] = `${o.BedNumber} · ${o.PatientName} (${o.WardName})`; });
        const r = await Swal.fire({ title: 'Swap ' + b.BedNumber + ' with', input: 'select', inputOptions: opts, showCancelButton: true, confirmButtonText: 'Next' });
        if (!r.isConfirmed) return;
        const reason = await Ipd.reason('Reason for the swap', 'Reason'); if (!reason) return;
        await done(await Ipd.post(base + 'Swap', { AdmissionId: b.AdmissionId, OtherAdmissionId: Number(r.value), Reason: reason }), 'Beds swapped');
    }
    let resBed = null;
    function reserve(b) {
        resBed = b;
        $id('rvBed').textContent = b.BedNumber + ' · ' + b.WardName;
        ['rvSearch', 'rvName', 'rvPhone', 'rvHold', 'rvRemarks', 'rvPatientId'].forEach(id => $id(id).value = '');
        Ipd.form.clear($id('reserveModal'));
        const d = new Date(); d.setHours(d.getHours() + 2, 0, 0, 0); $id('rvAt').value = Ipd.local(d);
        bootstrap.Modal.getOrCreateInstance($id('reserveModal')).show();
    }
    let sugT;
    $id('rvSearch').addEventListener('input', () => {
        clearTimeout(sugT); const v = $id('rvSearch').value.trim(); const box = $id('rvSug'); $id('rvPatientId').value = '';
        if (v.length < 3) { box.style.display = 'none'; return; }
        sugT = setTimeout(async () => {
            const url = /^\d+$/.test(v) ? C.adm + 'SearchPatientByPhone?phone=' + encodeURIComponent(v) : C.adm + 'SearchPatientByName?name=' + encodeURIComponent(v);
            const list = await Ipd.getRaw(url) || [];
            box.innerHTML = list.map(p => `<button type="button" class="list-group-item list-group-item-action sug py-2 px-3" data-id="${p.patientId}" data-name="${E(p.fullName)}" data-phone="${E(p.phoneNumber || '')}"><b>${E(p.fullName)}</b> <span class="badge text-bg-info text-dark">${E(p.patientCode)}</span><div class="small text-muted">${E(p.phoneNumber || '')}</div></button>`).join('') || '<div class="list-group-item small text-muted">No patient: type the name and mobile.</div>';
            box.style.display = 'block';
        }, 260);
    });
    $id('rvSug').addEventListener('click', e => { const s = e.target.closest('[data-id]'); if (!s) return; $id('rvPatientId').value = s.dataset.id; $id('rvName').value = s.dataset.name; $id('rvPhone').value = s.dataset.phone; $id('rvSearch').value = s.dataset.name; $id('rvSug').style.display = 'none'; });
    $id('rvSave').addEventListener('click', async () => {
        if (!Ipd.form.check($id('reserveModal'))) return;   // the patient name (*) marked on the form
        const r = await Ipd.post(base + 'Reserve', { BedId: resBed.BedId, PatientId: Number($id('rvPatientId').value) || null, PatientName: $id('rvName').value.trim(), Phone: $id('rvPhone').value.trim(),
            ExpectedAdmitAt: $id('rvAt').value, HoldHours: Number($id('rvHold').value) || null, Remarks: $id('rvRemarks').value.trim() });
        if (await done(r, 'Bed ' + resBed.BedNumber + ' reserved')) bootstrap.Modal.getInstance($id('reserveModal')).hide();
    });

    // "Go" of the workflow step "Bed cleaned and ready" (js/ipd/workflow.js, SQLScripts/2719): the page opens on Housekeeping and
    // the cleaning job of that discharged patient blinks - through the board's refreshes - until it is done
    const goHk = window.emrQuery?.get('tab') === 'housekeeping', goAdm = goHk ? Number(window.emrQuery.get('admissionId')) || 0 : 0;
    const isOpenJob = c => c.Status === 'OPEN' || c.Status === 'IN_PROGRESS';
    const isGoJob = c => goAdm > 0 && Number(c.AdmissionId) === goAdm && c.Reason === 'DISCHARGE' && isOpenJob(c);
    let goShown = false;
    function showGoJob() {
        if (!goHk || goShown) return;
        goShown = true;
        const btn = document.querySelector('[data-bs-target="#v-hk"]'), job = D.cleaning.find(isGoJob);
        const land = () => document.querySelector('#hkRows .hk-go')?.scrollIntoView({ behavior: 'smooth', block: 'center' });
        btn.addEventListener('shown.bs.tab', land, { once: true });
        bootstrap.Tab.getOrCreateInstance(btn).show();
        if (job) Ipd.toast(`Bed ${job.BedNumber}: click Done on the blinking row when it is clean`, 'info');
        else if (goAdm) Ipd.toast('No cleaning is waiting for this patient\'s bed', 'info');
    }

    // ── reservations / housekeeping / census tabs ──
    function reservations() {
        const label = { ACTIVE: '<span class="ipd-pill warn">Active</span>', USED: '<span class="ipd-pill st-ADMITTED">Admitted</span>', RELEASED: '<span class="ipd-pill muted">Released</span>', EXPIRED: '<span class="ipd-pill alert">Expired</span>' };
        $id('resRows').innerHTML = D.reservations.map(r => `<tr><td class="fw-semibold">${E(r.BedNumber)}<div class="small text-muted">${E(r.WardName)}</div></td><td>${E(r.PatientName)}<div class="small text-muted">${E(r.Phone || '')}</div></td>
            <td>${Ipd.dt(r.ExpectedAdmitAt)}</td><td>${Ipd.dt(r.ReservedUntil)}</td><td>${E(r.DoctorName || '')}</td><td>${label[r.Status] || E(r.Status)}${r.IpNo ? ' <span class="font-monospace small">' + E(r.IpNo) + '</span>' : ''}${r.CloseReason ? '<div class="small text-muted">' + E(r.CloseReason) + '</div>' : ''}</td>
            <td class="small text-muted">${E(r.CreatedByName || '')}</td><td class="text-end">${r.Status === 'ACTIVE' && can.release ? `<button type="button" class="btn btn-sm btn-light border" data-release="${r.ReservationId}">Release</button>` : ''}</td></tr>`).join('')
            || '<tr><td colspan="8"><div class="ipdx-empty"><i class="bi bi-calendar-check"></i>No reservation. Reserve an available bed from the board.</div></td></tr>';
    }
    $id('resRows').addEventListener('click', e => { const b = e.target.closest('[data-release]'); if (b) release(Number(b.dataset.release)); });
    function housekeeping() {
        const label = { OPEN: '<span class="ipd-pill warn">Waiting</span>', IN_PROGRESS: '<span class="ipd-pill info">In progress</span>', DONE: '<span class="ipd-pill st-ADMITTED">Done</span>', CANCELLED: '<span class="ipd-pill muted">Cancelled</span>' };
        $id('hkRows').innerHTML = D.cleaning.map(c => `<tr class="${isGoJob(c) ? 'hk-go' : ''}"><td class="fw-semibold">${E(c.BedNumber)}<div class="small text-muted">${E(c.WardName)} · ${E(c.RoomNumber)}</div></td><td>${E((c.Reason || '').toLowerCase())}</td><td>${E(c.CleaningType || '')}</td>
            <td>${Ipd.dt(c.RequestedAt)}</td><td class="${c.Overdue ? 'text-danger fw-semibold' : ''}">${mins(c.Minutes)} / ${c.SlaMinutes}m</td><td>${E(c.StaffName || c.CompletedByName || '')}</td><td>${label[c.Status] || E(c.Status)}</td>
            <td class="text-end text-nowrap">${(c.Status === 'OPEN' || c.Status === 'IN_PROGRESS') && can.housekeeping ? `${c.Status === 'OPEN' ? `<button type="button" class="btn btn-sm btn-light border" data-clean="${c.CleaningTaskId}" data-act="START">Start</button>` : ''} <button type="button" class="btn btn-sm btn-success" data-clean="${c.CleaningTaskId}" data-act="DONE">Done</button>` : ''}</td></tr>`).join('')
            || '<tr><td colspan="8"><div class="ipdx-empty"><i class="bi bi-bucket"></i>No bed waiting for cleaning.</div></td></tr>';
    }
    $id('hkRows').addEventListener('click', e => { const b = e.target.closest('[data-clean]'); if (b) cleaning(Number(b.dataset.clean), b.dataset.act); });
    async function census() {
        try {
            const rows = await Ipd.get(base + 'CensusData?fromDate=' + $id('cFrom').value + '&toDate=' + $id('cTo').value) || [];
            const byDate = {}; rows.forEach(r => (byDate[r.CensusDate] = byDate[r.CensusDate] || []).push(r));
            $id('cRows').innerHTML = Object.entries(byDate).map(([d, list]) => {
                const t = k => list.reduce((s, r) => s + Number(r[k] || 0), 0), beds = t('Beds'), occ = t('Occupied');
                return list.map(r => `<tr><td>${Ipd.date(d)}</td><td>${E(r.WardName)}</td><td class="text-end">${r.Beds}</td><td class="text-end">${r.Occupied}</td><td class="text-end">${r.Beds ? Math.round(100 * r.Occupied / r.Beds) + '%' : '—'}</td>
                    <td class="text-end">${r.Admissions}</td><td class="text-end">${r.Discharges}</td><td class="text-end">${r.TransfersIn}</td><td class="text-end">${r.TransfersOut}</td></tr>`).join('')
                    + `<tr class="table-light fw-semibold"><td>${Ipd.date(d)}</td><td>All wards</td><td class="text-end">${beds}</td><td class="text-end">${occ}</td><td class="text-end">${beds ? Math.round(100 * occ / beds) + '%' : '—'}</td>
                    <td class="text-end">${t('Admissions')}</td><td class="text-end">${t('Discharges')}</td><td class="text-end">${t('TransfersIn')}</td><td class="text-end">${t('TransfersOut')}</td></tr>`;
            }).join('') || '<tr><td colspan="9" class="text-center text-muted py-4">No ward.</td></tr>';
        } catch (e) { $id('cRows').innerHTML = `<tr><td colspan="9" class="text-danger">${E(e.message)}</td></tr>`; }
    }
    const today = new Date(), wk = new Date(); wk.setDate(today.getDate() - 6);
    $id('cTo').value = Ipd.local(today).substring(0, 10); $id('cFrom').value = Ipd.local(wk).substring(0, 10);
    $id('cLoad').addEventListener('click', census); $id('tabCensus').addEventListener('shown.bs.tab', census);

    // ── filters, chips, tile size, folding ──
    const redraw = () => { chips(); render(); };
    function pickStatus(key) { status = status === key ? '' : key; kpis(); redraw(); }
    function clearFilters() {
        ['fBuilding', 'fFloor', 'fWard', 'fCat', 'fSearch'].forEach(id => { $id(id).value = ''; });
        $id('fSearchClear').classList.add('d-none'); status = '';
        filters(); kpis(); redraw();
    }
    ['fBuilding', 'fFloor', 'fWard'].forEach(id => $id(id).addEventListener('change', () => { filters(); redraw(); }));
    $id('fCat').addEventListener('change', redraw);
    $id('fSearch').addEventListener('input', () => { $id('fSearchClear').classList.toggle('d-none', !val('fSearch')); clearTimeout(timer); timer = setTimeout(redraw, 150); });
    $id('fSearch').addEventListener('keydown', e => { if (e.key === 'Escape' && val('fSearch')) { e.preventDefault(); $id('fSearch').value = ''; $id('fSearchClear').classList.add('d-none'); redraw(); } });
    $id('fSearchClear').addEventListener('click', () => { $id('fSearch').value = ''; $id('fSearchClear').classList.add('d-none'); redraw(); $id('fSearch').focus(); });
    $id('chips').addEventListener('click', e => { const c = e.target.closest('[data-chip]'); if (c) pickStatus(c.dataset.chip); });
    $id('kpis').addEventListener('click', e => { const k = e.target.closest('[data-kpi]'); if (k) pickStatus(k.dataset.kpi); });
    $id('clearAll').addEventListener('click', clearFilters);
    document.querySelectorAll('[data-density]').forEach(x => x.addEventListener('click', () => { prefs.density = x.dataset.density; savePrefs(); render(); }));
    const foldAll = fold => { prefs.folded = fold ? [...new Set(D.beds.map(b => b.WardId))] : []; savePrefs(); render(); };
    $id('expandAll').addEventListener('click', () => foldAll(false));
    $id('collapseAll').addEventListener('click', () => foldAll(true));
    $id('board').addEventListener('click', e => {
        const f = e.target.closest('[data-fold]');
        if (f) {
            const id = Number(f.dataset.fold), sec = f.closest('.bb-ward'), folded = !sec.classList.contains('folded');
            sec.classList.toggle('folded', folded); f.setAttribute('aria-expanded', String(!folded)); f.title = (folded ? 'Open' : 'Fold') + ' the ward';
            prefs.folded = folded ? [...new Set(prefs.folded.concat(id))] : prefs.folded.filter(x => x !== id); savePrefs();
            return;
        }
        if (e.target.closest('[data-clear-filters]')) { clearFilters(); return; }
        if (e.target.closest('[data-retry]')) { load({ force: true, money: true }); return; }
        const t = e.target.closest('.bb-tile[data-bed]'); if (!t) return;
        const b = D.beds.find(x => x.BedId === Number(t.dataset.bed)); if (b) panel(b);
    });
    // "/" jumps to the search (not while typing in a field or with a dialog open)
    document.addEventListener('keydown', e => {
        if (e.key !== '/' || e.ctrlKey || e.metaKey || e.altKey) return;
        const tag = (document.activeElement?.tagName || ''), typing = /^(INPUT|TEXTAREA|SELECT)$/.test(tag) || document.activeElement?.isContentEditable;
        if (typing || document.querySelector('.modal.show, .offcanvas.show, .swal2-container') || !$id('v-board').classList.contains('active')) return;
        e.preventDefault(); $id('fSearch').focus(); $id('fSearch').select();
    });

    // ── refresh: every minute while the tab is visible; at once when it comes back after a minute ──
    $id('refresh').addEventListener('click', () => load({ force: true, money: true }));
    // (waits while a dialog is open, so a reason being typed is not disturbed)
    setInterval(() => { if (document.visibilityState === 'visible' && Date.now() - loadedAt >= REFRESH_MS - 1000 && !document.querySelector('.modal.show, .swal2-container')) load(); }, 15000);
    document.addEventListener('visibilitychange', () => { if (document.visibilityState === 'visible' && loadedAt && Date.now() - loadedAt >= REFRESH_MS) load(); });
    load();
})();
