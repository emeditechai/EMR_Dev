/* IPD/Index.cshtml - IPD Dashboard (SQLScripts/2423, 2648).
   Draws the census, the beds by ward, the patients and the OPD admission advice first (IPD/DashboardData, no money),
   then fetches bill / advance / balance (IPD/DashboardMoney) and fills them in. Page links come from the server, encrypted
   (data.links: admission id -> patient page, data.adviceLinks: advice id -> New Admission); this script never builds one.
   Refreshes every 2 minutes while the tab is visible, and on coming back to a tab left for longer. */
(function () {
    'use strict';
    const E = Ipd.esc, P = window.IpdPage || {}, $ = id => document.getElementById(id);
    const REFRESH_MS = 120000;
    let data = null, money = {}, moneyReady = false, loading = null, busy = false, again = false, seq = 0, loadedAt = 0, failed = '';
    let filter = '', ward = '', sort = { key: 'bed', dir: 1 };

    const clock = d => d.toLocaleTimeString('en-US', { hour: '2-digit', minute: '2-digit' });
    const pct = (a, b) => b ? Math.round(100 * a / b) : 0;
    const num = v => Number(v) || 0;

    // ── header stamp ────────────────────────────────────────────────────────────────────────────────────────
    function stamp() {
        const s = $('stamp');
        if (busy && !data) { s.innerHTML = '<i class="bi bi-arrow-repeat bb-spin"></i>Loading…'; return; }
        if (failed) { s.innerHTML = '<i class="bi bi-exclamation-triangle-fill text-danger"></i>Not updated'; s.title = failed; return; }
        s.title = '';
        s.innerHTML = busy ? '<i class="bi bi-arrow-repeat bb-spin"></i>Updating…' : `<span class="bb-dot"></span>Live · updated ${clock(new Date(loadedAt))}`;
    }

    // ── KPI cards ───────────────────────────────────────────────────────────────────────────────────────────
    function kpi(icon, label, value, sub, cls, extra) {
        return `<div class="bb-kpi dash-kpi ${cls || ''}"><div class="d-flex justify-content-between align-items-start gap-2"><small>${label}</small><i class="bi ${icon} dash-kpi-ico"></i></div>
            <b>${value}</b>${extra || ''}<span title="${E(String(sub).replace(/<[^>]*>/g, ''))}">${sub}</span></div>`;
    }
    function renderTiles() {
        const t = data.tiles || {}, pts = data.patients || [];
        const occ = pct(num(t.BedsOccupied), num(t.BedsTotal));
        const newToday = pts.filter(p => p.IsNewToday).length;
        const other = [num(t.BedsReserved) && t.BedsReserved + ' reserved', num(t.BedsCleaning) && t.BedsCleaning + ' cleaning', num(t.BedsBlocked) && t.BedsBlocked + ' blocked'].filter(Boolean).join(' · ') || 'none reserved or cleaning';
        let due = '<span class="bb-skel-line d-inline-block" style="width:5rem;height:1.1rem"></span>', dueSub = 'working out the bills…', dueCls = '';
        if (moneyReady) {
            const owing = pts.filter(p => num(money[p.AdmissionId]?.BalanceDue) > 0);
            due = Ipd.money(owing.reduce((s, p) => s + num(money[p.AdmissionId].BalanceDue), 0));
            dueSub = owing.length ? `${owing.length} patient${owing.length === 1 ? '' : 's'} owe` : 'nobody owes';
            dueCls = owing.length ? 'bad' : 'good';
        }
        $('tiles').innerHTML =
            kpi('bi-people-fill', 'In-patients', num(t.InPatients), newToday ? `${newToday} admitted today` : 'admitted now', 'accent')
            + kpi('bi-pie-chart-fill', 'Bed occupancy', occ + '%', `${num(t.BedsOccupied)} of ${num(t.BedsTotal)} beds`, occ >= 90 ? 'bad' : occ >= 75 ? 'warn' : '',
                `<div class="occ-bar dash-kpi-bar"><span style="width:${occ}%"></span></div>`)
            + kpi('bi-check2-circle', 'Beds free', num(t.BedsAvailable), other, num(t.BedsAvailable) ? 'good' : 'bad')
            + kpi('bi-box-arrow-in-right', 'Admitted today', num(t.AdmittedToday), 'new admissions', '')
            + kpi('bi-box-arrow-right', 'Discharged today', num(t.DischargedToday), `${num(t.DischargeAdvised)} advised · ${num(t.DueToday)} due today`, '')
            + kpi('bi-wallet2', 'Advance today', Ipd.money(t.AdvanceToday), 'refunds ' + Ipd.money(t.RefundToday), '')
            + kpi('bi-cash-coin', 'Outstanding', due, dueSub, dueCls);
    }

    // ── wards ───────────────────────────────────────────────────────────────────────────────────────────────
    function renderWards() {
        const ws = data.wards || [];
        $('wardSub').textContent = ward ? 'Showing the patients of ' + ward + ' · pick it again for all' : 'Pick a ward to see its patients';
        if (!ws.length) { $('wards').innerHTML = '<div class="dash-empty"><i class="bi bi-grid-3x3-gap"></i>No beds in Master &gt; IPD &gt; Bed Master for this branch.</div>'; return; }
        const seg = (n, total, cls, title) => n ? `<span class="${cls}" style="width:${100 * n / total}%" title="${n} ${title}"></span>` : '';
        $('wards').innerHTML = ws.map(w => {
            const total = num(w.Total), occ = pct(num(w.Occupied), total), on = ward === w.WardName;
            const parts = [num(w.Reserved) && w.Reserved + ' reserved', num(w.Cleaning) && w.Cleaning + ' cleaning', num(w.Blocked) && w.Blocked + ' blocked'].filter(Boolean).join(' · ');
            return `<button type="button" class="dash-ward${on ? ' active' : ''}" data-ward="${E(w.WardName)}" aria-pressed="${on}">
                <div class="d-flex justify-content-between align-items-baseline gap-2">
                    <div class="min-w-0"><div class="dash-ward-name">${E(w.WardName)}</div><div class="dash-ward-type">${E(w.WardType || '')}</div></div>
                    <div class="text-end flex-none"><b class="${occ >= 90 ? 'text-danger' : ''}">${occ}%</b><div class="dash-ward-type">${num(w.Occupied)}/${total} · <span class="text-success">${num(w.Available)} free</span></div></div>
                </div>
                <div class="dash-stack" role="img" aria-label="${num(w.Occupied)} occupied, ${num(w.Available)} free of ${total}">
                    ${seg(num(w.Occupied), total, 'occ', 'occupied')}${seg(num(w.Reserved), total, 'res', 'reserved')}${seg(num(w.Cleaning), total, 'cln', 'cleaning')}${seg(num(w.Blocked), total, 'blk', 'blocked')}
                </div>${parts ? `<div class="dash-ward-type mt-1">${parts}</div>` : ''}</button>`;
        }).join('');
    }

    // ── patients ────────────────────────────────────────────────────────────────────────────────────────────
    const going = p => !!(p.DischargeAdvisedAt || isToday(p.PlannedDischargeAt || p.ExpectedDischargeAt));
    function isToday(v) { if (!v) return false; const d = new Date(v), n = new Date(); return d.toDateString() === n.toDateString(); }
    const owes = p => moneyReady && num(money[p.AdmissionId]?.BalanceDue) > 0;
    const CHIPS = [
        ['', 'All', () => true],
        ['new', 'Admitted today', p => p.IsNewToday],
        ['going', 'Going home', going],
        ['dues', 'With dues', owes],
        ['insured', 'Insurance / TPA', p => p.PayerType === 'INSURANCE'],
        ['mlc', 'MLC', p => p.IsMlc]
    ];
    const chipTest = key => (CHIPS.find(c => c[0] === key) || CHIPS[0])[2];
    function inWard(p) { return !ward || p.WardName === ward; }
    function matches(p, f) {
        return !f || [p.PatientName, p.IpNo, p.BedNumber, p.RoomNumber, p.WardName, p.PatientCode, p.ConsultantDoctorName].join(' ').toLowerCase().includes(f);
    }
    function renderChips() {
        const base = (data.patients || []).filter(inWard);
        $('chips').innerHTML = CHIPS.filter(c => c[0] !== 'mlc' || base.some(c[2])).map(([key, label, test]) => {
            const n = key === 'dues' && !moneyReady ? '…' : base.filter(test).length;
            return `<button type="button" class="bb-chip${filter === key ? ' active' : ''}" data-chip="${key}" aria-pressed="${filter === key}">${label}<b>${n}</b></button>`;
        }).join('');
    }
    const SORTS = {
        patient: p => (p.PatientName || '').toLowerCase(), bed: p => `${p.WardName || '~'}|${p.RoomNumber || ''}|${p.BedNumber || ''}`.toLowerCase(),
        ip: p => p.AdmissionAt || '', doctor: p => (p.ConsultantDoctorName || '~').toLowerCase(), day: p => num(p.DayCount),
        bill: p => num(money[p.AdmissionId]?.BillNow), due: p => num(money[p.AdmissionId]?.BalanceDue)
    };
    function renderPts() {
        const f = $('q').value.trim().toLowerCase(), test = chipTest(filter), key = SORTS[sort.key] || SORTS.bed;
        const all = data.patients || [];
        const list = all.filter(p => inWard(p) && test(p) && matches(p, f))
            .sort((a, b) => { const x = key(a), y = key(b); return (x < y ? -1 : x > y ? 1 : 0) * sort.dir; });
        $('ptCount').textContent = list.length === all.length ? all.length : `${list.length} of ${all.length}`;
        document.querySelectorAll('th[data-sort]').forEach(th => {
            const on = th.dataset.sort === sort.key;
            th.setAttribute('aria-sort', on ? (sort.dir > 0 ? 'ascending' : 'descending') : 'none');
            th.classList.toggle('sorted', on); th.classList.toggle('desc', on && sort.dir < 0);
        });
        const links = data.links || {};
        const cell = (p, field) => {
            if (!moneyReady) return '<span class="bb-skel-line d-inline-block" style="width:4.5rem"></span>';
            const m = money[p.AdmissionId]; if (!m) return '<span class="text-muted">—</span>';
            if (field === 'bill') return Ipd.money(m.BillNow);
            const due = num(m.BalanceDue);
            return `<span class="${due > 0 ? 'money-due' : 'money-ok'}">${Ipd.money(Math.abs(due))}</span>${due < 0 ? '<div class="dash-ward-type">refundable</div>' : ''}`;
        };
        $('pts').innerHTML = list.map(p => {
            const url = links[p.AdmissionId];
            const tags = [p.IsNewToday && '<span class="ipd-pill info">New</span>', going(p) && `<span class="ipd-pill warn" title="${p.DischargeAdvisedAt ? 'Discharge advised ' + E(Ipd.dt(p.DischargeAdvisedAt)) : 'Discharge due today'}">Going home</span>`,
                p.IsMlc && '<span class="ipd-pill alert">MLC</span>', p.KnownAllergies && `<span class="ipd-pill alert" title="${E(p.KnownAllergies)}"><i class="bi bi-exclamation-triangle-fill"></i>Allergy</span>`].filter(Boolean).join('');
            return `<tr data-id="${p.AdmissionId}" class="${url ? 'dash-row' : ''}">
                <td><div class="d-flex align-items-center gap-2"><span class="dash-avatar ${p.Gender === 'Female' ? 'f' : ''}" aria-hidden="true">${E((p.PatientName || '?').replace(/^(mr|mrs|ms|miss|dr|master|baby)\.?\s+/i, '').charAt(0).toUpperCase())}</span>
                    <div class="min-w-0">${url ? `<a class="dash-pt-name" href="${E(url)}">${E(p.PatientName)}</a>` : `<span class="dash-pt-name">${E(p.PatientName)}</span>`}
                    <div class="dash-ward-type">${E(p.AgeText || '')}${p.Gender ? ' · ' + E(p.Gender) : ''} · ${E(Ipd.payer(p.PayerType))}</div>${tags ? `<div class="dash-tags">${tags}</div>` : ''}</div></div></td>
                <td><div class="fw-semibold">${E(p.BedNumber || 'No bed')}</div><div class="dash-ward-type">${p.RoomNumber ? 'Room ' + E(p.RoomNumber) + ' · ' : ''}${E(p.WardName || '')}</div></td>
                <td><div class="font-monospace small">${E(p.IpNo)}</div><div class="dash-ward-type">${E(Ipd.dt(p.AdmissionAt))}</div></td>
                <td class="small">${E(p.ConsultantDoctorName || '—')}</td>
                <td class="text-end num"><span class="dash-day">${num(p.DayCount)}</span></td>
                <td class="text-end num">${cell(p, 'bill')}</td><td class="text-end num">${cell(p, 'due')}</td></tr>`;
        }).join('') || `<tr><td colspan="7"><div class="dash-empty"><i class="bi bi-people"></i>${all.length ? 'No patient matches the filter.' : 'No patient admitted.'}</div></td></tr>`;
    }

    // ── admission advice from OPD ───────────────────────────────────────────────────────────────────────────
    const urgency = u => u === 'EMERGENCY' ? '<span class="ipd-pill alert">Emergency</span>' : u === 'URGENT' ? '<span class="ipd-pill warn">Urgent</span>' : '<span class="ipd-pill muted">Routine</span>';
    function renderAdvice() {
        const rows = data.advice || [], links = data.adviceLinks || {};
        $('adviceBox').classList.toggle('d-none', !rows.length);
        $('adviceCount').textContent = rows.length || '';
        $('adviceRows').innerHTML = rows.map(r => `<tr>
            <td>${urgency(r.Urgency)}</td>
            <td><div class="fw-semibold">${E(r.PatientName)}</div><div class="dash-ward-type">${E(r.PatientCode)} · ${E(r.AgeText || '')} ${E(r.Gender || '')}${r.PhoneNumber ? ' · ' + E(r.PhoneNumber) : ''}</div></td>
            <td class="small">${E(r.DoctorName || '')}<div class="text-muted">${E(Ipd.dt(r.CreatedDate))}${r.OpdBillNo ? ' · ' + E(r.OpdBillNo) : ''}</div></td>
            <td class="small"><div>${E(r.Reason)}</div><div class="text-muted">${E(r.Diagnosis || '')}${r.DiagnosisCode ? ' (' + E(r.DiagnosisCode) + ')' : ''}${r.Remarks ? ' · ' + E(r.Remarks) : ''}</div></td>
            <td class="small">${E(r.DepartmentName || '—')}</td>
            <td class="small">${r.ExpectedAt ? E(Ipd.dt(r.ExpectedAt)) : 'As soon as possible'}</td>
            <td class="text-nowrap text-end">${links[r.AdviceId] ? `<a class="btn btn-sm btn-success" href="${E(links[r.AdviceId])}"><i class="bi bi-person-plus-fill me-1"></i>Admit</a>` : ''}
                <button type="button" class="btn btn-sm btn-light border text-danger a-cancel" data-id="${r.AdviceId}" title="Cancel advice" aria-label="Cancel advice"><i class="bi bi-x-lg"></i></button></td></tr>`).join('');
    }

    function renderAll() { renderTiles(); renderWards(); renderChips(); renderPts(); renderAdvice(); }

    // ── loading ─────────────────────────────────────────────────────────────────────────────────────────────
    function showError(msg) { const b = $('dashError'); b.textContent = msg || ''; b.classList.toggle('d-none', !msg); }
    async function loadMoney(my) {
        try {
            const rows = await Ipd.get(P.moneyUrl) || [];
            if (my !== seq) return;
            money = {}; rows.forEach(r => { money[r.AdmissionId] = r; }); moneyReady = true;
        } catch (e) {
            if (my !== seq) return;
            money = {}; moneyReady = true; showError('The bills could not be worked out: ' + e.message);
        }
        renderTiles(); renderChips(); renderPts(); stamp();
    }
    /** One load at a time; a refresh asked for during a load runs once after it. */
    function load() {
        if (loading) { again = true; return loading; }
        const my = ++seq;
        busy = true;
        loading = (async () => {
            stamp();
            try {
                const d = await Ipd.get(P.dataUrl);
                if (my !== seq) return;
                data = d || {}; failed = ''; loadedAt = Date.now(); showError('');
                if (ward && !(data.wards || []).some(w => w.WardName === ward)) ward = '';
                renderAll();   // the last money stays on screen until the new one comes
                loadMoney(my);
            } catch (e) {
                failed = e.message;
                if (!data) { showError(e.message); $('tiles').innerHTML = ''; $('wards').innerHTML = ''; $('pts').innerHTML = ''; }
                else showError('Could not refresh: ' + e.message + ' · showing the last data.');
            } finally {
                loading = null; busy = false; stamp();
                if (again) { again = false; load(); }
            }
        })();
        return loading;
    }

    // ── events ──────────────────────────────────────────────────────────────────────────────────────────────
    $('refresh').addEventListener('click', () => load());
    $('q').addEventListener('input', () => data && renderPts());
    $('chips').addEventListener('click', e => {
        const b = e.target.closest('[data-chip]'); if (!b || !data) return;
        filter = filter === b.dataset.chip ? '' : b.dataset.chip; renderChips(); renderPts();
    });
    $('wards').addEventListener('click', e => {
        const b = e.target.closest('[data-ward]'); if (!b || !data) return;
        ward = ward === b.dataset.ward ? '' : b.dataset.ward; renderWards(); renderChips(); renderPts();
    });
    document.querySelector('#pts').closest('table').querySelector('thead').addEventListener('click', e => {
        const th = e.target.closest('th[data-sort]'); if (!th || !data) return;
        sort = sort.key === th.dataset.sort ? { key: sort.key, dir: -sort.dir } : { key: th.dataset.sort, dir: ['day', 'bill', 'due'].includes(th.dataset.sort) ? -1 : 1 };
        renderPts();
    });
    $('pts').addEventListener('click', e => {
        if (e.target.closest('a, button')) return;   // the name link opens it itself (also in a new tab)
        const tr = e.target.closest('tr[data-id]'), url = tr && (data?.links || {})[tr.dataset.id];
        if (url) location.href = url;
    });
    document.addEventListener('click', async e => {
        const b = e.target.closest('.a-cancel'); if (!b) return;
        const reason = await Ipd.reason('Cancel this admission advice?', 'Reason (e.g. patient refused, admitted elsewhere)'); if (!reason) return;
        const r = await Ipd.post(P.cancelUrl + '?id=' + encodeURIComponent(b.dataset.id), { reason });
        if (!r.success) return Ipd.error(r.error);
        Ipd.toast('Advice cancelled'); load();
    });
    document.addEventListener('keydown', e => {
        const typing = /^(INPUT|TEXTAREA|SELECT)$/.test(e.target.tagName) || e.target.isContentEditable;
        if (e.key === '/' && !typing) { e.preventDefault(); $('q').focus(); }
        else if (e.key === 'Escape' && e.target === $('q')) { $('q').value = ''; renderPts(); }
        else if ((e.key === 'r' || e.key === 'R') && !typing && !e.ctrlKey && !e.metaKey && !e.altKey && !document.querySelector('.modal.show, .swal2-container')) load();
    });
    // refresh only while the page is seen; coming back to a stale page refreshes it at once
    setInterval(() => { if (!document.hidden && !document.querySelector('.modal.show, .swal2-container')) load(); }, REFRESH_MS);
    document.addEventListener('visibilitychange', () => { if (!document.hidden && loadedAt && Date.now() - loadedAt > REFRESH_MS) load(); });

    load();
})();
