/* IPD > Nursing Station (Phase 3, SQLScripts/2564): the patients of a station (ward), highest NEWS2 first, with what is due.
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
    let D = null, first = true, alerts = [];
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
    const redNews = p => p.News2Risk === 'HIGH' || p.News2Risk === 'MEDIUM';
    function needs(p) {
        const t = [], add = (cls, icon, text, extra) => t.push({ cls, icon, text, extra: extra || '' });
        if (p.Overdue) add('bad', 'bi-capsule-pill', `${p.Overdue} dose${p.Overdue > 1 ? 's' : ''} overdue`);
        if (p.DueNext) add('warn', 'bi-alarm', `${p.DueNext} dose${p.DueNext > 1 ? 's' : ''} due in 2 h`);
        if (vitalsLate(p)) add(redNews(p) ? 'bad' : 'warn', 'bi-heart-pulse', 'vitals ' + U.dueText(p.VitalsDueAt));
        const pa = openRx(p);
        if (pa.length) add(`ns-blink ${pa.some(a => a.row.Severity === 'WARNING') ? 'bad' : 'warn'}`, 'bi-prescription2', `${pa.length} doctor's prescription${pa.length > 1 ? 's' : ''} to see`);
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
        return (RISK_RANK[p.News2Risk] || 0) * 1000 + (Number(p.Overdue) || 0) * 50 + openRx(p).length * 40 + (vitalsLate(p) ? 30 : 0)
            + (Number(p.CountersignOverdue) || 0) * 20 + (p.NursingAssessOverdue ? 15 : 0) + (p.DoctorAssessOverdue ? 15 : 0)
            + (p.FallRisk === 'HIGH' ? 10 : 0) + (Number(p.DueNext) || 0) * 5 + (Number(p.NewOrders) || 0) * 5 + (Number(p.PendingSamples) || 0) * 5;
    }
    // KPI cards: each one is also a filter of the patient cards
    const KPIS = [
        { key: '', label: 'Patients', icon: 'bi-people-fill', tone: 'indigo', test: () => true },
        { key: 'news2', label: 'NEWS2 medium / high', icon: 'bi-activity', tone: 'red', test: redNews },
        { key: 'vitals', label: 'Vitals due', icon: 'bi-heart-pulse-fill', tone: 'amber', test: vitalsLate },
        { key: 'doses', label: 'Doses overdue · due 2 h', icon: 'bi-capsule-pill', tone: 'rose', test: p => p.Overdue || p.DueNext,
          value: ps => `${sumOf(ps, 'Overdue')}<small> · ${sumOf(ps, 'DueNext')}</small>` },
        { key: 'rx', label: "Doctors' prescriptions", icon: 'bi-prescription2', tone: 'blue', test: p => openRx(p).length,
          value: () => alerts.filter(a => !a.row.AckAt).length },
        { key: 'orders', label: 'New orders · countersign', icon: 'bi-clipboard-plus', tone: 'violet', test: p => p.NewOrders || p.ToCountersign,
          value: ps => `${sumOf(ps, 'NewOrders')}<small> · ${sumOf(ps, 'ToCountersign')}</small>` },
        { key: 'samples', label: 'Samples to collect', icon: 'bi-droplet-half', tone: 'teal', test: p => p.PendingSamples, value: ps => sumOf(ps, 'PendingSamples') }
    ];
    const sumOf = (ps, f) => ps.reduce((a, p) => a + (Number(p[f]) || 0), 0);
    let filter = '', seq = 0, busy = false, loadedAt = 0, failed = '';
    const clock = d => d.toLocaleTimeString('en-US', { hour: '2-digit', minute: '2-digit' });
    function stamp() {
        const s = $('nsStamp');
        if (busy && !D) { s.innerHTML = '<i class="bi bi-arrow-repeat bb-spin"></i>Loading…'; return; }
        if (failed) { s.innerHTML = '<i class="bi bi-exclamation-triangle-fill"></i>Not updated'; s.title = failed; s.classList.add('bad'); return; }
        s.title = ''; s.classList.remove('bad');
        s.innerHTML = busy ? '<i class="bi bi-arrow-repeat bb-spin"></i>Updating…' : `<span class="bb-dot"></span>Live · ${clock(new Date(loadedAt))}`;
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
        return `<div class="nst-news r-${r}" title="NEWS2 · ${t}"><b>${p.News2 == null ? '—' : E(p.News2)}</b><small>NEWS2</small></div>`;
    }
    function card(p, links) {
        const url = C.canPatient ? links[p.AdmissionId] : null, tags = needs(p);
        const risk = p.News2 == null ? 'NA' : (p.News2Risk || 'LOW'), hot = tags.some(t => /\bbad\b/.test(t.cls));
        const day = p.AdmissionAt ? Math.max(1, Math.floor((new Date(p.ServerNow || Date.now()) - new Date(new Date(p.AdmissionAt).toDateString())) / 86400000) + 1) : null;
        return `<div class="col-12 col-md-6 col-xxl-4"><article class="nst-card r-${risk}${hot ? ' hot' : ''}${url ? ' link' : ''}" ${url ? `data-url="${E(url)}" role="link" tabindex="0" aria-label="Open ${E(p.PatientName)} on the Nursing tab"` : ''}>
            <div class="nst-card-top">
                <div class="d-flex align-items-center gap-2 flex-wrap min-w-0"><span class="nst-bed"><i class="bi bi-door-open"></i>${E(p.BedNumber || 'No bed')}</span>
                    ${day ? `<span class="nst-day">Day ${day}</span>` : ''}${hot ? '<span class="nst-hot"><i class="bi bi-lightning-charge-fill"></i>needs attention</span>' : ''}</div>
                ${news(p)}
            </div>
            <div class="nst-pt">
                <span class="nst-avatar ${p.Gender === 'Female' ? 'f' : p.Gender === 'Male' ? 'm' : ''}" aria-hidden="true">${E(initials(p.PatientName))}</span>
                <div class="min-w-0"><div class="nst-name">${E(p.PatientName)}</div>
                    <div class="nst-meta">${E(p.IpNo)}${p.Gender ? ' · ' + E(p.Gender) : ''}</div>
                    <div class="nst-meta"><i class="bi bi-hospital"></i>${E(p.WardName || '')}${p.ConsultantName ? ` · <i class="bi bi-person-badge"></i>Dr ${E(p.ConsultantName)}` : ''}</div></div>
            </div>
            ${p.KnownAllergies ? `<div class="nst-allergy"><i class="bi bi-exclamation-octagon-fill"></i>Allergy: ${E(p.KnownAllergies)}</div>` : ''}
            <div class="nst-tags">${tags.map(t => `<span class="${t.cls}"><i class="bi ${t.icon}"></i>${E(t.text)}</span>`).join('') || '<span class="ok"><i class="bi bi-check2-circle"></i>nothing due</span>'}</div>
            <div class="nst-card-foot">
                <span><i class="bi bi-heart-pulse"></i>${p.LastVitalsAt ? 'vitals ' + E(U.ago(p.LastVitalsAt)) : 'no vitals yet'}</span>
                ${p.Diet ? `<span><i class="bi bi-egg-fried"></i>${E(p.Diet)}</span>` : ''}
                ${url ? '<span class="nst-open">Open<i class="bi bi-arrow-right-short"></i></span>' : ''}
            </div></article></div>`;
    }

    function render() {
        if (first) {
            first = false;
            const saved = (C.stationId ? String(C.stationId) : '') || localStorage.getItem(KEY) || '';
            $('nsStation').innerHTML = '<option value="">All wards</option>' + (D.stations || []).map(s => `<option value="${s.NursingStationId}">${E(s.StationName)} · ${E(s.WardName || '')} (${s.Patients})</option>`).join('');
            if (saved && (D.stations || []).some(s => String(s.NursingStationId) === saved)) { $('nsStation').value = saved; load(); loadAlerts(); return; }
        }
        const all = D.patients || [], links = Object.fromEntries((D.links || []).map(l => [l.id, l.url]));
        $('nsKpi').innerHTML = KPIS.map(k => {
            const n = all.filter(k.test).length, v = k.value ? k.value(all) : n, on = filter === k.key;
            const quiet = k.key && !n && !(k.key === 'rx' && alerts.some(a => !a.row.AckAt));
            return `<button type="button" class="nst-kpi t-${k.tone}${on ? ' active' : ''}${quiet ? ' quiet' : ''}" data-kpi="${k.key}" aria-pressed="${on}">
                <span class="nst-kpi-ico"><i class="bi ${k.icon}"></i></span><span class="nst-kpi-txt"><small>${E(k.label)}</small><b>${v}</b></span></button>`;
        }).join('');
        const kp = KPIS.find(k => k.key === filter) || KPIS[0];
        const q = $('nsSearch').value.trim().toLowerCase();
        const sortKey = $('nsSort').value;
        const ps = all.filter(p => kp.test(p) && (!q || [p.PatientName, p.BedNumber, p.IpNo, p.PatientCode, p.ConsultantName, p.WardName].join(' ').toLowerCase().includes(q)))
            .sort(sortKey === 'bed' ? (a, b) => String(a.BedNumber || '').localeCompare(String(b.BedNumber || ''), undefined, { numeric: true })
                : sortKey === 'name' ? (a, b) => String(a.PatientName || '').localeCompare(String(b.PatientName || ''))
                : sortKey === 'news2' ? (a, b) => (b.News2 ?? -1) - (a.News2 ?? -1) || urgency(b) - urgency(a)
                : (a, b) => urgency(b) - urgency(a));
        const note = $('nsFilterNote');
        note.classList.toggle('d-none', !filter && !q);
        note.innerHTML = filter || q ? `Showing <b>${ps.length}</b> of ${all.length} patients${filter ? ` · <b>${E(kp.label)}</b>` : ''}${q ? ` · “${E(q)}”` : ''} <button type="button" class="btn btn-link btn-sm p-0 ms-1" id="nsClear">Show all</button>` : '';
        if (!ps.length) {
            $('nsBody').innerHTML = `<div class="col-12"><div class="nst-empty"><i class="bi ${all.length ? 'bi-funnel' : 'bi-hospital'}"></i><div>${all.length ? 'No patient matches the filter.' : 'No admitted patients at this station.'}</div></div></div>`;
            return;
        }
        $('nsBody').innerHTML = ps.map(p => card(p, links)).join('');
    }

    $('nsStation').addEventListener('change', () => { localStorage.setItem(KEY, $('nsStation').value); filter = ''; load(); loadAlerts(); });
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
    // ward alerts: doctors' prescriptions from visits (open first, urgent first; today's seen ones below)
    async function loadAlerts() {
        const box = $('nsAlerts'); if (!box) return;
        const sid = $('nsStation').value;
        try { alerts = await Ipd.get(`${C.base}StationAlerts${sid ? '?stationId=' + sid : ''}`) || []; } catch { alerts = []; }
        const open = alerts.filter(a => !a.row.AckAt), seen = alerts.filter(a => a.row.AckAt);
        box.innerHTML = !alerts.length ? '' : `<div class="ns-alerts nst-panel">
            <div class="d-flex justify-content-between align-items-center mb-1"><div class="fw-bold d-flex align-items-center gap-2"><span class="nst-panel-ico blue"><i class="bi bi-prescription2"></i></span>Doctors' prescriptions
                ${open.length ? `<span class="badge text-bg-danger ms-1 ns-blink-badge">${open.length} to see</span>` : '<span class="badge text-bg-success ms-1">all seen</span>'}</div>
                ${seen.length ? `<button type="button" class="btn btn-sm btn-link p-0" id="nsSeenToggle">${seen.length} seen today</button>` : ''}</div>
            ${open.map(a => alertRow(a, true)).join('')}
            <div id="nsSeen" class="d-none">${seen.map(a => alertRow(a, false)).join('')}</div></div>`;
        $('nsSeenToggle')?.addEventListener('click', () => $('nsSeen').classList.toggle('d-none'));
        if (D) render();
    }
    function alertRow({ row: r, open: url }, isOpen) {
        return `<div class="ns-alert ${isOpen ? (r.Severity === 'WARNING' ? 'urgent ns-blink' : 'open ns-blink') : 'seen'}">
            <div class="flex-grow-1"><div><b>${E(r.BedNumber || '')}</b> · ${C.canPatient ? `<a href="${E(url)}" class="fw-semibold">${E(r.PatientName)}</a>` : E(r.PatientName)}
                <span class="small text-muted">· ${E(r.WardName || '')} · ${U.ago(r.CreatedAt)} · ${E(r.CreatedByName || '')}</span>${r.Severity === 'WARNING' ? ' <span class="badge text-bg-danger">urgent</span>' : ''}</div>
                <div class="small">${E(r.Message)}</div>
                ${isOpen ? '' : `<div class="small text-muted">seen by ${E(r.AckByName || '')} · ${U.ago(r.AckAt)}</div>`}</div>
            <div class="d-flex gap-1 flex-shrink-0">
                <button type="button" class="btn btn-sm btn-outline-primary ns-view" data-id="${r.AlertId}" title="View the prescription"><i class="bi bi-eye me-1"></i>View</button>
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
    // a ward alert in the bell (pushed live) refreshes the list at once
    if (window.EmrNotify) window.EmrNotify.on((kind, n) => { if (kind === 'new' && n && n.category === 'IPD_WARD') { loadAlerts(); load(); } });

    load(); loadEsc(); loadAlerts();
    setInterval(() => { if (!document.hidden && !document.querySelector('.modal.show, .swal2-container')) { load(); loadEsc(); loadAlerts(); } }, 60000);
    document.addEventListener('visibilitychange', () => { if (!document.hidden && loadedAt && Date.now() - loadedAt > 60000) { load(); loadEsc(); loadAlerts(); } });
})();
