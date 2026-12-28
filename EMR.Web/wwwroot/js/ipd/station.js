/* IPD > Nursing Station (Phase 3, SQLScripts/2564; 2659: room-wise access): the patients of a station (ward), highest NEWS2 first, with what is due.
   A card opens the patient's Nursing tab. Layout (2026-12-12): coloured KPI cards that filter, most urgent patient first, cards with
   NEWS2 score, bed, day, allergy and icon tags; live stamp; '/' search, R refresh. Config window.IpdStation = { base, canPatient, stationId }.
   Ward alerts (SQLScripts/2627): what doctors prescribed at a visit, for the station's ward, until a nurse marks it seen; a bell
   notification of category IPD_WARD refreshes them at once; stationId (from the bell link) opens the page on that station.
   View (SQLScripts/2629) opens a popup with the visit, the advice and every item with its live status; unseen alerts blink yellow. */
(function () {
    'use strict';
    const C = window.IpdStation, U = window.IpdClinUi;
    if (!C || !U) return;
    const { E, $ } = U;
    const KEY = 'ipd.nursingStation';
    let D = null, first = true, alerts = [], crit = [];   // crit: critical LAB values (SQLScripts/2660)
    // what a doctor can prescribe at a visit (as js/ipd/visit-rx.js) and the live status of an item
    const KIND = {
        MED: ['Medicine', 'bi-capsule-pill', '#2563eb'], LAB: ['LAB test', 'bi-droplet-half', '#dc2626'], RAD: ['Radiology', 'bi-radioactive', '#7c3aed'],
        SERVICE: ['Procedure / service', 'bi-scissors', '#0891b2'], DIET: ['Diet', 'bi-egg-fried', '#16a34a'], NURSING: ['Nursing instruction', 'bi-chat-square-text', '#d97706'],
        CONSULT: ['Cross-consultation', 'bi-people', '#db2777'], TRANSFER: ['Bed / ward transfer', 'bi-arrow-left-right', '#475569']
    };
    const STATUS = {
        ACTIVE: ['active', 'text-bg-primary'], COMPLETED: ['completed', 'text-bg-success'], STOPPED: ['stopped', 'text-bg-secondary'], CANCELLED: ['cancelled', 'text-bg-light border'],
        ORDERED: ['ordered', 'text-bg-primary'], IN_PROCESS: ['in process', 'text-bg-info'], REPORTED: ['reported', 'text-bg-success'],
        REQUESTED: ['requested', 'text-bg-warning'], SEEN: ['seen', 'text-bg-success'], DONE: ['done', 'text-bg-success']
    };

    // ── what a patient needs (a tag: css class, icon, text) and how urgent the patient is ───────────────────────────
    const RISK_RANK = { HIGH: 4, MEDIUM: 3, LOW_MEDIUM: 2, LOW: 1 };
    const vitalsLate = p => p.VitalsDueAt && new Date(p.VitalsDueAt) < new Date();
    const openRx = p => alerts.filter(a => a.row.AdmissionId === p.AdmissionId && !a.row.AckAt);
    const openCrit = p => crit.filter(c => c.row.AdmissionId === p.AdmissionId && !c.row.AckAt);
    const redNews = p => p.News2Risk === 'HIGH' || p.News2Risk === 'MEDIUM';
    function needs(p) {
        const t = [], add = (cls, icon, text, extra) => t.push({ cls, icon, text, extra: extra || '' });
        const cv = openCrit(p);
        if (cv.length) add('bad crit', 'bi-exclamation-triangle-fill', `${cv.length} critical LAB value${cv.length > 1 ? 's' : ''}${cv.some(c => c.row.Severity === 'PANIC') ? ' · PANIC' : ''}`);
        if (p.Overdue) add('bad', 'bi-capsule-pill', `${p.Overdue} dose${p.Overdue > 1 ? 's' : ''} overdue`);
        if (p.DueNext) add('warn', 'bi-alarm', `${p.DueNext} dose${p.DueNext > 1 ? 's' : ''} due in 2 h`);
        if (vitalsLate(p)) add(redNews(p) ? 'bad' : 'warn', 'bi-heart-pulse', 'vitals ' + U.dueText(p.VitalsDueAt));
        const pa = openRx(p).filter(a => a.row.Kind !== 'PH_SUBST'), ps = openRx(p).filter(a => a.row.Kind === 'PH_SUBST');
        if (pa.length) add(`ns-blink ${pa.some(a => a.row.Severity === 'WARNING') ? 'bad' : 'warn'}`, 'bi-prescription2', `${pa.length} doctor's prescription${pa.length > 1 ? 's' : ''} to see`);
        if (ps.length) add('ns-blink bad', 'bi-arrow-left-right', `medicine changed by pharmacy${ps.length > 1 ? ' (' + ps.length + ')' : ''}`);
        if (p.NewOrders) add('info', 'bi-clipboard-plus', `${p.NewOrders} new order${p.NewOrders > 1 ? 's' : ''}`);
        if (p.CountersignOverdue) add('bad', 'bi-pen', `${p.CountersignOverdue} countersign overdue`);
        else if (p.ToCountersign) add('violet', 'bi-pen', `${p.ToCountersign} to countersign`);
        if (p.PendingSamples) add('teal', 'bi-droplet-half', `${p.PendingSamples} sample${p.PendingSamples > 1 ? 's' : ''} to collect`);
        if (p.NursingAssessOverdue) add('bad', 'bi-clipboard2-check', 'nursing assessment overdue');
        if (p.DoctorAssessOverdue) add('bad', 'bi-person-badge', 'doctor assessment overdue');
        if (p.FallRisk === 'HIGH') add('bad', 'bi-person-wheelchair', 'high fall risk');
        if (p.PressureRisk === 'HIGH' || p.PressureRisk === 'VERY_HIGH') add('bad', 'bi-bandaid', 'pressure-ulcer risk');
        if (p.ConsultsWaiting) add('violet', 'bi-people', `${p.ConsultsWaiting} consult${p.ConsultsWaiting > 1 ? 's' : ''} waiting`);
        if (p.OpenIncidents) add('warn', 'bi-exclamation-diamond', `${p.OpenIncidents} open incident${p.OpenIncidents > 1 ? 's' : ''}`);
        if (p.Status === 'DISCHARGE_ADVISED' || p.Status === 'BILL_FINAL') add('green', 'bi-house-door', p.Status === 'BILL_FINAL' ? 'bill final · going home' : 'discharge advised');
        return t;
    }
    function urgency(p) {
        return openCrit(p).length * 5000 + (RISK_RANK[p.News2Risk] || 0) * 1000 + (Number(p.Overdue) || 0) * 50 + openRx(p).length * 40 + (vitalsLate(p) ? 30 : 0)
            + (Number(p.CountersignOverdue) || 0) * 20 + (p.NursingAssessOverdue ? 15 : 0) + (p.DoctorAssessOverdue ? 15 : 0)
            + (p.FallRisk === 'HIGH' ? 10 : 0) + (Number(p.DueNext) || 0) * 5 + (Number(p.NewOrders) || 0) * 5 + (Number(p.PendingSamples) || 0) * 5;
    }
    // KPI cards: each one is also a filter of the patient cards
    const KPIS = [
        { key: '', label: 'Patients', icon: 'bi-people-fill', tone: 'indigo', test: () => true },
        { key: 'crit', label: 'Critical LAB values', icon: 'bi-exclamation-triangle-fill', tone: 'crit', test: p => openCrit(p).length,
          value: () => crit.filter(c => !c.row.AckAt).length },
        { key: 'news2', label: 'NEWS2 medium / high', icon: 'bi-activity', tone: 'red', test: redNews },
        { key: 'vitals', label: 'Vitals due', icon: 'bi-heart-pulse-fill', tone: 'amber', test: vitalsLate },
        { key: 'doses', label: 'Doses overdue · due 2 h', icon: 'bi-capsule-pill', tone: 'rose', test: p => p.Overdue || p.DueNext,
          value: ps => `${sumOf(ps, 'Overdue')}<small> · ${sumOf(ps, 'DueNext')}</small>` },
        { key: 'rx', label: "Prescriptions · medicine changes", icon: 'bi-prescription2', tone: 'blue', test: p => openRx(p).length,
          value: () => alerts.filter(a => !a.row.AckAt).length },
        { key: 'orders', label: 'New orders · countersign', icon: 'bi-clipboard-plus', tone: 'violet', test: p => p.NewOrders || p.ToCountersign,
          value: ps => `${sumOf(ps, 'NewOrders')}<small> · ${sumOf(ps, 'ToCountersign')}</small>` },
        { key: 'samples', label: 'Samples to collect', icon: 'bi-droplet-half', tone: 'teal', test: p => p.PendingSamples, value: ps => sumOf(ps, 'PendingSamples') }
    ];
    const sumOf = (ps, f) => ps.reduce((a, p) => a + (Number(p[f]) || 0), 0);
    let filter = '', seq = 0, busy = false, loadedAt = 0, failed = '', autoSec = 60;
    const clock = d => d.toLocaleTimeString('en-US', { hour: '2-digit', minute: '2-digit' });
    function stamp() {
        const s = $('nsStamp');
        if (busy && !D) { s.innerHTML = '<i class="bi bi-arrow-repeat bb-spin"></i>Loading…'; return; }
        if (failed) { s.innerHTML = '<i class="bi bi-exclamation-triangle-fill"></i>Not updated'; s.title = failed; s.classList.add('bad'); return; }
        s.title = ''; s.classList.remove('bad');
        // auto refresh on: "Live · 11:02 PM · next in 45s"; off: "Updated 11:02 PM · auto refresh off"
        const left = autoSec > 0 && loadedAt ? Math.max(0, Math.ceil((loadedAt + autoSec * 1000 - Date.now()) / 1000)) : 0;
        const next = left >= 60 ? Math.ceil(left / 60) + ' min' : left + 's';
        s.classList.toggle('off', autoSec === 0);
        s.innerHTML = busy ? '<i class="bi bi-arrow-repeat bb-spin"></i>Updating…'
            : autoSec > 0 ? `<span class="bb-dot"></span>Live · ${clock(new Date(loadedAt))}<span class="nst-next">· next in ${next}</span>`
            : `<i class="bi bi-pause-circle"></i>Updated ${clock(new Date(loadedAt))} · auto refresh off`;
    }
    function showError(msg) { const b = $('nsError'); b.textContent = msg || ''; b.classList.toggle('d-none', !msg); }

    async function load() {
        const sid = $('nsStation').value, my = ++seq;
        busy = true; stamp();
        try {
            const d = await Ipd.get(`${C.base}StationData${sid ? '?stationId=' + sid : ''}`);
            if (my !== seq) return;
            D = d || {}; failed = ''; loadedAt = Date.now(); showError(''); render();
        } catch (e) {
            if (my !== seq) return;
            failed = e.message;
            if (!D) { $('nsKpi').innerHTML = ''; $('nsBody').innerHTML = ''; showError(e.message); }
            else showError('Could not refresh: ' + e.message + ' · showing the last data.');
        } finally { if (my === seq) { busy = false; stamp(); } }
    }

    function initials(name) {
        const w = String(name || '?').replace(/^(mr|mrs|ms|miss|dr|master|baby)\.?\s+/i, '').trim().split(/\s+/);
        return ((w[0] || '?').charAt(0) + (w.length > 1 ? w[w.length - 1].charAt(0) : '')).toUpperCase();
    }
    function news(p) {
        const r = p.News2 == null ? 'NA' : (p.News2Risk || 'LOW');
        const t = { HIGH: 'High risk', MEDIUM: 'Medium risk', LOW_MEDIUM: 'Single red score', LOW: 'Low risk', NA: 'Not all 7 readings' }[r];
        return `<div class="nst-news r-${r}" title="NEWS2 · ${t}"><small>NEWS2</small><b>${p.News2 == null ? '—' : E(p.News2)}</b></div>`;
    }
    function card(p, links) {
        const url = C.canPatient ? links[p.AdmissionId] : null, tags = needs(p);
        const risk = p.News2 == null ? 'NA' : (p.News2Risk || 'LOW'), hot = tags.some(t => /\bbad\b/.test(t.cls));
        const day = p.AdmissionAt ? Math.max(1, Math.floor((new Date(p.ServerNow || Date.now()) - new Date(new Date(p.AdmissionAt).toDateString())) / 86400000) + 1) : null;
        // compact card: who (name, IP no, day, NEWS2), where / who looks after (fact grid), what is due (chips)
        const nka = /^\s*(no known|nka\b|nkda\b|nil\b|none\b)/i.test(p.KnownAllergies || '');
        const fact = (icon, label, val, cls = '') => val ? `<div class="nst-fact ${cls}" title="${E(label)}: ${E(val)}"><i class="bi ${icon}"></i><span class="lbl">${E(label)}</span><span class="val">${E(val)}</span></div>` : '';
        const sex = p.Gender === 'Male' ? 'M' : p.Gender === 'Female' ? 'F' : p.Gender ? String(p.Gender).charAt(0) : '';
        return `<div class="col-12 col-md-6 col-xl-4 col-xxl-3"><article class="nst-card r-${risk}${hot ? ' hot' : ''}${url ? ' link' : ''}" ${url ? `data-url="${E(url)}" role="link" tabindex="0" aria-label="Open ${E(p.PatientName)} on the Nursing tab"` : ''}>
            <div class="nst-head">
                <span class="nst-avatar ${p.Gender === 'Female' ? 'f' : p.Gender === 'Male' ? 'm' : ''}" aria-hidden="true">${E(initials(p.PatientName))}</span>
                <div class="min-w-0 flex-grow-1">
                    <div class="nst-name" title="${E(p.PatientName)}">${E(p.PatientName)}${sex ? ` <span class="nst-sex" title="${E(p.Gender)}">${E(sex)}</span>` : ''}</div>
                    <div class="nst-sub">${E(p.IpNo)}${day ? ` · <span class="nst-day">Day ${day}</span>` : ''}</div>
                </div>
                ${news(p)}
            </div>
            <div class="nst-facts">
                ${fact('bi-door-open', 'Bed', p.BedNumber || 'No bed', 'bed')}${fact('bi-door-closed', 'Room', p.RoomNumber)}
                ${fact('bi-hospital', 'Ward', p.WardName)}${fact('bi-person-badge', 'Doctor', p.ConsultantName ? 'Dr ' + p.ConsultantName : '')}
                ${fact('bi-person-heart', 'In-charge', p.InChargeNurse || 'Not allotted', p.InChargeNurse ? '' : 'muted')}${fact('bi-heart-pulse', 'Vitals', p.LastVitalsAt ? U.ago(p.LastVitalsAt) : 'none yet', p.LastVitalsAt ? '' : 'muted')}
                ${p.Diet ? fact('bi-egg-fried', 'Diet', p.Diet) : ''}
            </div>
            ${p.KnownAllergies && !nka ? `<div class="nst-allergy" title="Allergy: ${E(p.KnownAllergies)}"><i class="bi bi-exclamation-octagon-fill"></i>Allergy: ${E(p.KnownAllergies)}</div>` : ''}
            <div class="nst-tags">${nka ? '<span class="ok" title="No known allergies"><i class="bi bi-shield-check"></i>NKA</span>' : ''}${tags.map(t => `<span class="${t.cls}"><i class="bi ${t.icon}"></i>${E(t.text)}</span>`).join('') || '<span class="ok"><i class="bi bi-check2-circle"></i>nothing due</span>'}</div>
            <div class="nst-card-foot">
                ${hot ? '<span class="nst-hot"><i class="bi bi-lightning-charge-fill"></i>needs attention</span>' : `<span class="nst-calm">${tags.length ? tags.length + ' item(s) due' : 'all on time'}</span>`}
                ${url ? '<span class="nst-open">Open<i class="bi bi-arrow-right-short"></i></span>' : ''}
            </div></article></div>`;
    }

    // 2659: a user who is not super admin / Administrator sees only the rooms allotted to them (Master > Nursing Stations)
    function scopeNote() {
        let el = $('nsScope');
        if (!el) { el = document.createElement('div'); el.id = 'nsScope'; el.className = 'nst-scope'; $('nsKpi').before(el); }
        const sc = D.scope;
        el.classList.toggle('d-none', !sc || !!sc.SeesAll);
        if (!sc || sc.SeesAll) { el.innerHTML = ''; return; }
        el.innerHTML = sc.MyRooms
            ? `<i class="bi bi-person-heart"></i>Showing the <b>${sc.MyRooms}</b> room(s) allotted to you: <b>${E(sc.MyRoomList || '')}</b>`
            : '<i class="bi bi-info-circle"></i>No IPD room is allotted to you on any nursing station, so no patient is shown.';
    }

    function render() {
        if (first) {
            first = false;
            const saved = (C.stationId ? String(C.stationId) : '') || localStorage.getItem(KEY) || '';
            $('nsStation').innerHTML = `<option value="">${D.scope && !D.scope.SeesAll ? 'All my rooms' : 'All wards'}</option>` + (D.stations || []).map(s => `<option value="${s.NursingStationId}">${E(s.StationName)} · ${E(s.WardName || '')} (${s.Patients})</option>`).join('');
            if (saved && (D.stations || []).some(s => String(s.NursingStationId) === saved)) { $('nsStation').value = saved; load(); loadAlerts(); loadCrit(); return; }
        }
        const all = D.patients || [], links = Object.fromEntries((D.links || []).map(l => [l.id, l.url]));
        scopeNote();
        $('nsKpi').innerHTML = KPIS.map(k => {
            const n = all.filter(k.test).length, v = k.value ? k.value(all) : n, on = filter === k.key;
            const quiet = k.key && !n && !(k.key === 'rx' && alerts.some(a => !a.row.AckAt));
            return `<button type="button" class="nst-kpi t-${k.tone}${on ? ' active' : ''}${quiet ? ' quiet' : ''}" data-kpi="${k.key}" aria-pressed="${on}">
                <span class="nst-kpi-ico"><i class="bi ${k.icon}"></i></span><span class="nst-kpi-txt"><small>${E(k.label)}</small><b>${v}</b></span></button>`;
        }).join('');
        const kp = KPIS.find(k => k.key === filter) || KPIS[0];
        const q = $('nsSearch').value.trim().toLowerCase();
        const sortKey = $('nsSort').value;
        const ps = all.filter(p => kp.test(p) && (!q || [p.PatientName, p.BedNumber, p.IpNo, p.PatientCode, p.ConsultantName, p.WardName, p.RoomNumber, p.InChargeNurse].join(' ').toLowerCase().includes(q)))
            .sort(sortKey === 'bed' ? (a, b) => String(a.BedNumber || '').localeCompare(String(b.BedNumber || ''), undefined, { numeric: true })
                : sortKey === 'name' ? (a, b) => String(a.PatientName || '').localeCompare(String(b.PatientName || ''))
                : sortKey === 'news2' ? (a, b) => (b.News2 ?? -1) - (a.News2 ?? -1) || urgency(b) - urgency(a)
                : (a, b) => urgency(b) - urgency(a));
        const note = $('nsFilterNote');
        note.classList.toggle('d-none', !filter && !q);
        note.innerHTML = filter || q ? `Showing <b>${ps.length}</b> of ${all.length} patients${filter ? ` · <b>${E(kp.label)}</b>` : ''}${q ? ` · “${E(q)}”` : ''} <button type="button" class="btn btn-link btn-sm p-0 ms-1" id="nsClear">Show all</button>` : '';
        if (!ps.length) {
            $('nsBody').innerHTML = `<div class="col-12"><div class="nst-empty"><i class="bi ${all.length ? 'bi-funnel' : 'bi-hospital'}"></i><div>${all.length ? 'No patient matches the filter.' : D.scope && !D.scope.SeesAll ? (D.scope.MyRooms ? 'No admitted patients in your rooms.' : 'No IPD room is allotted to you. Ask the administrator to allot your rooms in Master › Nursing Stations.') : 'No admitted patients at this station.'}</div></div></div>`;
            return;
        }
        $('nsBody').innerHTML = ps.map(p => card(p, links)).join('');
    }

    $('nsStation').addEventListener('change', () => { localStorage.setItem(KEY, $('nsStation').value); filter = ''; load(); loadAlerts(); loadCrit(); });
    $('nsSearch').addEventListener('input', () => D && render());
    $('nsSort').addEventListener('change', () => D && render());
    $('nsRefresh').addEventListener('click', () => { load(); loadEsc(); loadAlerts(); });
    $('nsKpi').addEventListener('click', e => { const b = e.target.closest('[data-kpi]'); if (!b || !D) return; filter = filter === b.dataset.kpi ? '' : b.dataset.kpi; render(); });
    document.addEventListener('click', e => { if (e.target.id === 'nsClear') { filter = ''; $('nsSearch').value = ''; render(); } });
    $('nsBody').addEventListener('click', e => { const c = e.target.closest('[data-url]'); if (c) location.href = c.dataset.url; });
    $('nsBody').addEventListener('keydown', e => { const c = e.target.closest('[data-url]'); if (c && (e.key === 'Enter' || e.key === ' ')) { e.preventDefault(); location.href = c.dataset.url; } });
    document.addEventListener('keydown', e => {
        const typing = /^(INPUT|TEXTAREA|SELECT)$/.test(e.target.tagName) || e.target.isContentEditable;
        if (document.querySelector('.modal.show, .swal2-container')) return;
        if (e.key === '/' && !typing) { e.preventDefault(); $('nsSearch').focus(); }
        else if (e.key === 'Escape' && e.target === $('nsSearch')) { $('nsSearch').value = ''; render(); }
        else if ((e.key === 'r' || e.key === 'R') && !typing && !e.ctrlKey && !e.metaKey && !e.altKey) $('nsRefresh').click();
    });
    // escalations waiting for / answered by the doctor (SQLScripts/2573); the patient link comes from the server, encrypted
    async function loadEsc() {
        const box = $('nsEsc'); if (!box || !C.gapsBase) return;
        try {
            const list = await Ipd.get(`${C.gapsBase}OpenEscalations`) || [];
            box.innerHTML = !list.length ? '' : `<section class="nst-panel nst-esc"><div class="nst-panel-h"><span class="nst-panel-ico red"><i class="bi bi-telephone-outbound"></i></span>
                <div class="fw-bold">Escalations to the doctor <span class="badge rounded-pill text-bg-danger">${list.length}</span></div></div>
                ${list.map(({ row: r, open }) => `<div class="nst-esc-row ${r.Status === 'OPEN' ? 'open' : ''}"><div class="min-w-0"><a href="${E(open)}" class="fw-semibold">${E(r.BedNumber || '')} · ${E(r.PatientName)}</a>
                    <span class="small text-muted">· ${E(r.Source)}${r.Score != null ? ' ' + E(r.Score) : ''} · ${E(r.Details || '')}</span></div>
                    <span class="nst-esc-st">${r.Status === 'OPEN' ? `<i class="bi bi-hourglass-split"></i>waiting ${E(r.MinutesToAck)} min` : '<i class="bi bi-check2-circle"></i>acknowledged: ' + E(r.Response || '')}</span></div>`).join('')}</section>`;
        } catch { box.innerHTML = ''; }
    }
    // ward alerts: doctors' prescriptions from visits, medicines changed by the pharmacy (2716; open first, urgent first; today's seen ones below)
    async function loadAlerts() {
        const box = $('nsAlerts'); if (!box) return;
        const sid = $('nsStation').value;
        try { alerts = await Ipd.get(`${C.base}StationAlerts${sid ? '?stationId=' + sid : ''}`) || []; } catch { alerts = []; }
        const open = alerts.filter(a => !a.row.AckAt), seen = alerts.filter(a => a.row.AckAt);
        box.innerHTML = !alerts.length ? '' : `<div class="ns-alerts nst-panel">
            <div class="d-flex justify-content-between align-items-center mb-1"><div class="fw-bold d-flex align-items-center gap-2"><span class="nst-panel-ico blue"><i class="bi bi-prescription2"></i></span>${alerts.some(a => a.row.Kind === 'PH_SUBST') ? (alerts.some(a => a.row.Kind !== 'PH_SUBST') ? "Doctors' prescriptions · medicine changes" : 'Medicines changed by the pharmacy') : "Doctors' prescriptions"}
                ${open.length ? `<span class="badge text-bg-danger ms-1 ns-blink-badge">${open.length} to see</span>` : '<span class="badge text-bg-success ms-1">all seen</span>'}</div>
                ${seen.length ? `<button type="button" class="btn btn-sm btn-link p-0" id="nsSeenToggle">${seen.length} seen today</button>` : ''}</div>
            ${open.map(a => alertRow(a, true)).join('')}
            <div id="nsSeen" class="d-none">${seen.map(a => alertRow(a, false)).join('')}</div></div>`;
        $('nsSeenToggle')?.addEventListener('click', () => $('nsSeen').classList.toggle('d-none'));
        if (D) render();
    }
    function alertRow({ row: r, open: url }, isOpen) {
        const sub = r.Kind === 'PH_SUBST';   // 2716: no View popup; the patient's Medicines tab has the issued items
        return `<div class="ns-alert ${isOpen ? (r.Severity === 'WARNING' ? 'urgent ns-blink' : 'open ns-blink') : 'seen'}">
            <div class="flex-grow-1"><div><b>${E(r.BedNumber || '')}</b> · ${C.canPatient ? `<a href="${E(url)}" class="fw-semibold">${E(r.PatientName)}</a>` : E(r.PatientName)}
                <span class="small text-muted">· ${E(r.WardName || '')} · ${U.ago(r.CreatedAt)} · ${E(r.CreatedByName || '')}</span>${sub ? ' <span class="badge text-bg-warning"><i class="bi bi-arrow-left-right me-1"></i>medicine changed by pharmacy</span>' : r.Severity === 'WARNING' ? ' <span class="badge text-bg-danger">urgent</span>' : ''}</div>
                <div class="small">${E(r.Message)}</div>
                ${isOpen ? '' : `<div class="small text-muted">seen by ${E(r.AckByName || '')} · ${U.ago(r.AckAt)}</div>`}</div>
            <div class="d-flex gap-1 flex-shrink-0">
                ${sub ? (C.canPatient ? `<a class="btn btn-sm btn-outline-primary" href="${E(url)}" title="Open the patient's Medicines tab"><i class="bi bi-capsule me-1"></i>Medicines</a>` : '')
                      : `<button type="button" class="btn btn-sm btn-outline-primary ns-view" data-id="${r.AlertId}" title="View the prescription"><i class="bi bi-eye me-1"></i>View</button>`}
                ${isOpen ? `<button type="button" class="btn btn-sm btn-success ns-ack" data-id="${r.AlertId}"><i class="bi bi-check2 me-1"></i>Seen</button>` : ''}</div></div>`;
    }
    async function ack(id, b) {
        if (b) b.disabled = true;
        const r = await Ipd.post(`${C.base}AckStationAlert`, { alertId: Number(id) });
        if (!r.success) { if (b) b.disabled = false; Ipd.error(r.error); return false; }
        Ipd.toast('Marked seen'); loadAlerts(); return true;
    }
    $('nsAlerts').addEventListener('click', e => {
        const v = e.target.closest('.ns-view'); if (v) return view(Number(v.dataset.id));
        const b = e.target.closest('.ns-ack'); if (b) ack(b.dataset.id, b);
    });

    // View: the alert in a popup - patient, the doctor's visit, who sent it, the advice and every item with its live status
    async function view(id) {
        let d;
        try { d = await Ipd.get(`${C.base}StationAlert?alertId=${id}`); } catch (e) { return Ipd.error(e.message); }
        const a = d && d.alert;
        if (!a) { Ipd.error('The alert was not found.'); return loadAlerts(); }
        const items = d.items || [], now = items.filter(i => i.InAlert), before = items.filter(i => !i.InAlert), isOpen = !a.AckAt;
        const row = i => {
            const k = KIND[i.Kind] || [i.Kind, 'bi-dot', '#64748b'], st = STATUS[i.Status] || [String(i.Status || '').toLowerCase(), 'text-bg-light border'];
            return `<tr><td style="width:34px"><span class="rx-k" style="--k:${k[2]}"><i class="bi ${k[1]}"></i></span></td>
                <td><div class="small text-muted">${E(k[0])}</div><div class="fw-semibold">${E(i.Summary || '')}</div></td>
                <td class="small"><span class="badge ${st[1]}">${E(st[0])}</span>${i.StatusNote ? `<div class="text-muted">${E(i.StatusNote)}</div>` : ''}</td>
                <td class="small text-muted text-nowrap">${Ipd.dt(i.CreatedAt)}<div>${E(i.CreatedByName || '')}</div></td></tr>`;
        };
        const table = list => `<div class="table-responsive"><table class="table table-sm align-middle mb-0"><tbody>${list.map(row).join('')}</tbody></table></div>`;
        const allergy = a.Allergies ? `<span class="text-danger"><i class="bi bi-exclamation-octagon me-1"></i>Allergies: ${E(a.Allergies)}</span>`
            : a.NoKnownAllergy ? '<span class="text-success">No known allergies</span>' : '<span class="text-muted">Allergies not recorded</span>';
        const body = `
            <div class="rx-head"><div><div class="fw-bold"><i class="bi bi-person-vcard me-1"></i>${E(a.BedNumber || '')} · ${E(a.PatientName)}
                ${a.Severity === 'WARNING' ? '<span class="badge text-bg-danger ms-1">urgent</span>' : ''}</div>
                <div class="small text-muted">${E(a.IpNo || '')} · ${E(a.WardName || '')}</div></div>
                <div class="small text-end">${allergy}</div></div>
            <div class="row g-2 small mb-2">
                <div class="col-md-6"><div class="text-muted">Doctor's visit</div><div class="fw-semibold">Dr ${E(a.DoctorName || '')}</div>
                    <div>${E(a.VisitName || a.VisitType || '')}${a.VisitAt ? ' · ' + Ipd.dt(a.VisitAt) : ''}</div></div>
                <div class="col-md-6"><div class="text-muted">Sent</div><div class="fw-semibold">${E(a.CreatedByName || '')}</div><div>${Ipd.dt(a.CreatedAt)} · ${U.ago(a.CreatedAt)}</div></div>
            </div>
            <div class="fw-semibold small text-uppercase text-muted mt-3 mb-1">Sent with this alert (${now.length})</div>
            ${now.length ? table(now) : '<div class="small text-muted">No new items: the doctor changed the advice.</div>'}
            ${a.Advice ? `<div class="fw-semibold small text-uppercase text-muted mt-3 mb-1">Doctor's advice / notes</div><div class="rx-advice" style="white-space:pre-wrap">${E(a.Advice)}</div>` : ''}
            ${before.length ? `<div class="fw-semibold small text-uppercase text-muted mt-3 mb-1">Prescribed earlier at this visit (${before.length})</div>${table(before)}` : ''}
            <div class="small text-muted mt-3">${isOpen ? 'Not seen yet.' : `Seen by ${E(a.AckByName || '')} · ${Ipd.dt(a.AckAt)}`}
                Medicines and orders are followed on the patient's Clinical / Medicines tabs, tests on LAB / Radiology, transfers on Bed &amp; Transfers.</div>`;
        const footer = (C.canPatient && d.open ? `<a class="btn btn-outline-primary" href="${E(d.open)}"><i class="bi bi-box-arrow-up-right me-1"></i>Open patient</a>` : '')
            + (isOpen ? `<button type="button" class="btn btn-success" id="nsViewAck"><i class="bi bi-check2 me-1"></i>Mark seen</button>` : '');
        U.modal('nsAlertView', `<i class="bi bi-prescription2 me-1 text-primary"></i>${E(a.Title || "Doctor's prescription")}`, body, footer);
        $('nsViewAck')?.addEventListener('click', async e => { if (await ack(a.AlertId, e.currentTarget)) U.hide('nsAlertView'); });
    }
    // ── critical LAB values (SQLScripts/2660): the LAB rule of Report Entry (Critical / Panic), from the result's submission;
    //    the nurse acknowledges each one (optional note, e.g. "Dr informed"); a changed value alerts again ──
    const DIR = { H: ['bi-arrow-up', 'above'], L: ['bi-arrow-down', 'below'] };
    const baseTitle = document.title;
    async function loadCrit() {
        const box = $('nsCrit'); if (!box) return;
        const sid = $('nsStation').value;
        try { crit = await Ipd.get(`${C.base}StationLabCritical${sid ? '?stationId=' + sid : ''}`) || []; }
        catch (e) { crit = []; console.warn('[Nursing Station] critical LAB values could not be loaded:', e && e.message); }
        const open = crit.filter(c => !c.row.AckAt), seen = crit.filter(c => c.row.AckAt);
        document.title = open.length ? `(${open.length}) Critical LAB · ${baseTitle}` : baseTitle;
        box.innerHTML = !crit.length ? '' : `<section class="nst-panel nst-crit${open.length ? ' live' : ''}">
            <div class="d-flex justify-content-between align-items-center mb-1"><div class="fw-bold d-flex align-items-center gap-2">
                <span class="nst-panel-ico crit"><i class="bi bi-exclamation-triangle-fill"></i></span>Critical LAB values
                ${open.length ? `<span class="badge text-bg-danger ns-blink-badge">${open.length} to acknowledge</span>` : '<span class="badge text-bg-success">all acknowledged</span>'}</div>
                ${seen.length ? `<button type="button" class="btn btn-sm btn-link p-0" id="nsCritSeenToggle">${seen.length} acknowledged today</button>` : ''}</div>
            ${open.map(c => critRow(c, true)).join('')}
            <div id="nsCritSeen" class="d-none">${seen.map(c => critRow(c, false)).join('')}</div></section>`;
        $('nsCritSeenToggle')?.addEventListener('click', () => $('nsCritSeen').classList.toggle('d-none'));
        if (D) render();
    }
    function critRow({ row: r, open: url }, isOpen) {
        const d = DIR[r.ThresholdDir], panic = r.Severity === 'PANIC';
        const lab = r.LabInformedName ? `<span class="text-muted">· lab ${r.LabInformedOutcome === 'ATTEMPTED' ? 'tried to inform' : 'informed'} ${E(r.LabInformedName)}${r.LabInformedMode ? ' by ' + E(String(r.LabInformedMode).toLowerCase()) : ''}${r.LabInformedOn ? ' · ' + U.ago(r.LabInformedOn) : ''}</span>` : '';
        return `<div class="nst-crit-row ${isOpen ? (panic ? 'panic' : 'open') : 'seen'}">
            <span class="nst-crit-sev ${panic ? 'panic' : ''}">${panic ? 'PANIC' : 'CRITICAL'}</span>
            <div class="flex-grow-1 min-w-0">
                <div class="text-truncate"><b>${E(r.BedNumber || '')}</b> · ${C.canPatient && url ? `<a href="${E(url)}" class="fw-semibold">${E(r.PatientName)}</a>` : `<span class="fw-semibold">${E(r.PatientName)}</span>`}
                    <span class="small text-muted">· ${E(r.IpNo || '')}${r.RoomNumber ? ' · Room ' + E(r.RoomNumber) : ''}</span></div>
                <div class="nst-crit-val"><span class="test">${E(r.TestName)}${r.ProfileName ? ` <span class="text-muted fw-normal">(${E(r.ProfileName)})</span>` : ''}</span>
                    <span class="val">${d ? `<i class="bi ${d[0]}"></i>` : ''}${E(r.TestValue)}${r.Unit ? ' ' + E(r.Unit) : ''}</span>
                    ${r.Threshold ? `<span class="lim">critical limit ${E(r.Threshold)}</span>` : ''}</div>
                <div class="small text-muted">${E(r.LabStage)} · ${U.ago(r.EnteredOn)}${r.BillNo ? ' · ' + E(r.BillNo) : ''} ${lab}</div>
                ${isOpen ? '' : `<div class="small text-success"><i class="bi bi-check2-circle me-1"></i>acknowledged by ${E(r.AckByName || '')} · ${U.ago(r.AckAt)}${r.AckNote ? ' · ' + E(r.AckNote) : ''}</div>`}
            </div>
            <div class="d-flex gap-1 flex-shrink-0">
                ${C.canPatient && url ? `<a class="btn btn-sm btn-outline-primary" href="${E(url)}" title="Open the patient's LAB tab"><i class="bi bi-droplet-half me-1"></i>LAB</a>` : ''}
                ${isOpen ? `<button type="button" class="btn btn-sm btn-danger ns-crit-ack" data-id="${r.LabEntryDetailId}"><i class="bi bi-check2 me-1"></i>Acknowledge</button>` : ''}</div></div>`;
    }
    function ackCrit(id) {
        const c = crit.find(x => String(x.row.LabEntryDetailId) === String(id)); if (!c) return;
        const r = c.row, d = DIR[r.ThresholdDir];
        const quick = ['Doctor informed', 'Doctor informed, orders awaited', 'Repeat sample sent', 'Patient assessed, vitals taken'];
        U.modal('nsCritAck', '<i class="bi bi-exclamation-triangle-fill text-danger me-1"></i>Acknowledge critical LAB value', `
            <div class="nst-crit-row ${r.Severity === 'PANIC' ? 'panic' : 'open'} mb-3"><span class="nst-crit-sev ${r.Severity === 'PANIC' ? 'panic' : ''}">${E(r.Severity)}</span>
                <div class="flex-grow-1"><div><b>${E(r.BedNumber || '')}</b> · <span class="fw-semibold">${E(r.PatientName)}</span> <span class="small text-muted">· ${E(r.IpNo || '')}</span></div>
                <div class="nst-crit-val"><span class="test">${E(r.TestName)}</span><span class="val">${d ? `<i class="bi ${d[0]}"></i>` : ''}${E(r.TestValue)}${r.Unit ? ' ' + E(r.Unit) : ''}</span>${r.Threshold ? `<span class="lim">critical limit ${E(r.Threshold)}</span>` : ''}</div></div></div>
            <label class="form-label fw-semibold" for="nsCritNote">What was done <span class="text-muted fw-normal">(optional)</span></label>
            <div class="d-flex flex-wrap gap-1 mb-2">${quick.map(q => `<button type="button" class="btn btn-sm btn-outline-secondary ns-crit-quick">${E(q)}</button>`).join('')}</div>
            <textarea id="nsCritNote" class="form-control" rows="2" maxlength="300" placeholder="e.g. Dr informed at 11:40, repeat sample sent"></textarea>
            <div class="invalid-feedback" id="nsCritNoteErr"></div>
            <div class="small text-muted mt-2">Inform the treating doctor at once. The acknowledgement records your name and the time.</div>`,
            '<button type="button" class="btn btn-danger" id="nsCritAckGo"><i class="bi bi-check2 me-1"></i>Acknowledge</button>', '');
        const note = $('nsCritNote');
        document.querySelectorAll('#nsCritAck .ns-crit-quick').forEach(b => b.addEventListener('click', () => { note.value = note.value ? note.value + '; ' + b.textContent : b.textContent; note.focus(); }));
        $('nsCritAckGo').addEventListener('click', async e => {
            const b = e.currentTarget;
            if (note.value.length > 300) { note.classList.add('is-invalid'); $('nsCritNoteErr').textContent = 'Keep the note within 300 characters.'; note.focus(); return; }
            b.disabled = true;
            const res = await Ipd.post(`${C.base}AckLabCritical`, { entryId: Number(id), note: note.value.trim() || null });
            if (!res.success) { b.disabled = false; note.classList.add('is-invalid'); $('nsCritNoteErr').textContent = res.error || 'Could not acknowledge.'; return; }
            U.hide('nsCritAck'); Ipd.toast('Critical value acknowledged'); loadCrit();
        });
    }
    $('nsCrit')?.addEventListener('click', e => { const b = e.target.closest('.ns-crit-ack'); if (b) ackCrit(b.dataset.id); });

    // a ward alert in the bell (pushed live) refreshes the list at once
    if (window.EmrNotify) window.EmrNotify.on((kind, n) => { if (kind === 'new' && n && n.category === 'IPD_WARD') { loadAlerts(); load(); } });

    load(); loadEsc(); loadAlerts(); loadCrit();
    // for voice search (js/ipd/station-voice.js): the loaded patients / stations, the KPI filters, set a filter
    window.IpdStationApi = {
        data: () => D,
        kpis: () => KPIS.map(k => ({ key: k.key, label: k.label })),
        setFilter: key => { if (!D) return; filter = KPIS.some(k => k.key === key) ? key : ''; render(); }
    };
    // Auto refresh: Off / 30 s / 1 / 2 / 5 min, kept per browser (default 1 min). Never while a popup is open or the tab is hidden;
    // back on the tab, a board older than the interval reloads at once. Alerts still reload the board as they arrive.
    const AUTO_KEY = 'ipd.station.autoRefresh';
    const autoEl = $('nsAuto');
    autoSec = (() => { const v = localStorage.getItem(AUTO_KEY); return v !== null && [...autoEl.options].some(o => o.value === v) ? Number(v) : 60; })();
    autoEl.value = String(autoSec);
    autoEl.addEventListener('change', () => { autoSec = Number(autoEl.value) || 0; localStorage.setItem(AUTO_KEY, String(autoSec)); stamp(); });
    let triedAt = 0;   // a failed reload waits a full interval too, not every second
    const refreshAll = () => { triedAt = Date.now(); load(); loadEsc(); loadAlerts(); loadCrit(); };
    setInterval(() => {
        if (autoSec > 0 && !busy && loadedAt && Date.now() - Math.max(loadedAt, triedAt) >= autoSec * 1000
            && !document.hidden && !document.querySelector('.modal.show, .swal2-container')) refreshAll();
        else stamp();   // the countdown
    }, 1000);
    document.addEventListener('visibilitychange', () => { if (!document.hidden && autoSec > 0 && loadedAt && Date.now() - loadedAt > autoSec * 1000) refreshAll(); });
})();
