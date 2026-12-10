/* IPD > Nursing Station (Phase 3, SQLScripts/2564): the patients of a station (ward), highest NEWS2 first, with what is due.
   A card opens the patient's Nursing tab. Config window.IpdStation = { base, canPatient, stationId }.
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

    async function load() {
        const sid = $('nsStation').value;
        try { D = await Ipd.get(`${C.base}StationData${sid ? '?stationId=' + sid : ''}`); render(); }
        catch (e) { $('nsBody').innerHTML = `<div class="col-12"><div class="alert alert-danger">${E(e.message)}</div></div>`; }
    }

    function render() {
        if (first) {
            first = false;
            const saved = (C.stationId ? String(C.stationId) : '') || localStorage.getItem(KEY) || '';
            $('nsStation').innerHTML = '<option value="">All wards</option>' + (D.stations || []).map(s => `<option value="${s.NursingStationId}">${E(s.StationName)} · ${E(s.WardName || '')} (${s.Patients})</option>`).join('');
            if (saved && (D.stations || []).some(s => String(s.NursingStationId) === saved)) { $('nsStation').value = saved; load(); loadAlerts(); return; }
        }
        const q = $('nsSearch').value.trim().toLowerCase();
        const ps = (D.patients || []).filter(p => !q || [p.PatientName, p.BedNumber, p.IpNo, p.PatientCode].join(' ').toLowerCase().includes(q));
        const links = Object.fromEntries((D.links || []).map(l => [l.id, l.url]));
        const all = D.patients || [], now = new Date();
        const sum = f => all.reduce((a, p) => a + (Number(f(p)) || 0), 0);
        $('nsKpi').innerHTML = `<div><small>Patients</small><b>${all.length}</b></div>
            <div><small>NEWS2 medium / high</small><b class="${all.some(p => p.News2Risk === 'HIGH' || p.News2Risk === 'MEDIUM') ? 'text-danger' : ''}">${all.filter(p => p.News2Risk === 'HIGH' || p.News2Risk === 'MEDIUM').length}</b></div>
            <div><small>Vitals due</small><b>${all.filter(p => new Date(p.VitalsDueAt) < now).length}</b></div>
            <div><small>Doses overdue · due in 2 h</small><b><span class="${sum(p => p.Overdue) ? 'text-danger' : ''}">${sum(p => p.Overdue)}</span> · ${sum(p => p.DueNext)}</b></div>
            <div><small>New orders · to countersign</small><b>${sum(p => p.NewOrders)} · ${sum(p => p.ToCountersign)}</b></div>
            <div><small>Samples pending</small><b>${sum(p => p.PendingSamples)}</b></div>`;
        if (!ps.length) { $('nsBody').innerHTML = '<div class="col-12"><div class="ipd-soon py-4"><div class="small">No admitted patients here.</div></div></div>'; return; }
        $('nsBody').innerHTML = ps.map(p => {
            const tags = [];
            if (p.Overdue) tags.push(`<span class="bad">${p.Overdue} dose(s) overdue</span>`);
            if (p.DueNext) tags.push(`<span class="warn">${p.DueNext} dose(s) due</span>`);
            if (new Date(p.VitalsDueAt) < now) tags.push(`<span class="${p.News2Risk === 'HIGH' || p.News2Risk === 'MEDIUM' ? 'bad' : 'warn'}">vitals ${U.dueText(p.VitalsDueAt)}</span>`);
            const pa = alerts.filter(a => a.row.AdmissionId === p.AdmissionId && !a.row.AckAt);
            if (pa.length) tags.push(`<span class="ns-blink ${pa.some(a => a.row.Severity === 'WARNING') ? 'bad' : 'warn'}"><i class="bi bi-prescription2 me-1"></i>${pa.length} doctor's prescription${pa.length > 1 ? 's' : ''} to see</span>`);
            if (p.NewOrders) tags.push(`<span class="warn">${p.NewOrders} new order(s)</span>`);
            if (p.CountersignOverdue) tags.push(`<span class="bad">${p.CountersignOverdue} countersign overdue</span>`);
            else if (p.ToCountersign) tags.push(`<span>${p.ToCountersign} to countersign</span>`);
            if (p.PendingSamples) tags.push(`<span class="warn">${p.PendingSamples} sample(s) to collect</span>`);
            if (p.NursingAssessOverdue) tags.push('<span class="bad">nursing assessment overdue</span>');
            if (p.DoctorAssessOverdue) tags.push('<span class="bad">doctor assessment overdue</span>');
            if (p.FallRisk === 'HIGH') tags.push('<span class="bad">high fall risk</span>');
            if (p.PressureRisk === 'HIGH' || p.PressureRisk === 'VERY_HIGH') tags.push('<span class="bad">pressure-ulcer risk</span>');
            if (p.ConsultsWaiting) tags.push(`<span>${p.ConsultsWaiting} consult(s) waiting</span>`);
            if (p.OpenIncidents) tags.push(`<span class="warn">${p.OpenIncidents} open incident(s)</span>`);
            if (p.Status === 'DISCHARGE_ADVISED' || p.Status === 'BILL_FINAL') tags.push(`<span>${p.Status === 'BILL_FINAL' ? 'bill final' : 'discharge advised'}</span>`);
            const url = C.canPatient ? links[p.AdmissionId] : null;
            return `<div class="col-12 col-md-6 col-xl-4"><div class="ns-card risk-${E(p.News2Risk || '')}" ${url ? `data-url="${E(url)}" role="link" tabindex="0"` : ''}>
                <div class="d-flex justify-content-between gap-2"><div><b>${E(p.BedNumber)}</b> · ${E(p.PatientName)}<div class="small text-muted">${E(p.IpNo)} · ${E(p.WardName || '')} · ${E(p.ConsultantName || '')}</div></div>
                <div class="text-end">${U.news2Badge(p.News2, p.News2Risk)}<div class="small text-muted">${p.LastVitalsAt ? U.ago(p.LastVitalsAt) : 'no vitals'}</div></div></div>
                ${p.KnownAllergies ? `<div class="small text-danger mt-1"><i class="bi bi-exclamation-triangle me-1"></i>${E(p.KnownAllergies)}</div>` : ''}
                ${p.Diet ? `<div class="small text-muted">${E(p.Diet)}</div>` : ''}
                <div class="ns-tags">${tags.join('') || '<span>nothing due</span>'}</div></div></div>`;
        }).join('');
    }

    $('nsStation').addEventListener('change', () => { localStorage.setItem(KEY, $('nsStation').value); load(); loadAlerts(); });
    $('nsSearch').addEventListener('input', () => D && render());
    $('nsRefresh').addEventListener('click', load);
    $('nsBody').addEventListener('click', e => { const c = e.target.closest('[data-url]'); if (c) location.href = c.dataset.url; });
    $('nsBody').addEventListener('keydown', e => { const c = e.target.closest('[data-url]'); if (c && e.key === 'Enter') location.href = c.dataset.url; });
    // escalations waiting for / answered by the doctor (SQLScripts/2573); the patient link comes from the server, encrypted
    async function loadEsc() {
        const box = $('nsEsc'); if (!box || !C.gapsBase) return;
        try {
            const list = await Ipd.get(`${C.gapsBase}OpenEscalations`) || [];
            box.innerHTML = !list.length ? '' : `<div class="alert alert-danger py-2 mb-0"><div class="fw-semibold mb-1"><i class="bi bi-telephone-outbound me-1"></i>Escalations (${list.length})</div>
                ${list.map(({ row: r, open }) => `<div class="small"><a href="${E(open)}" class="fw-semibold">${E(r.BedNumber || '')} ${E(r.PatientName)}</a> · ${E(r.Source)}${r.Score != null ? ' ' + r.Score : ''} · ${E(r.Details || '')}
                    · <b>${r.Status === 'OPEN' ? `waiting ${r.MinutesToAck} min` : 'acknowledged: ' + E(r.Response || '')}</b></div>`).join('')}</div>`;
        } catch { box.innerHTML = ''; }
    }
    // ward alerts: doctors' prescriptions from visits (open first, urgent first; today's seen ones below)
    async function loadAlerts() {
        const box = $('nsAlerts'); if (!box) return;
        const sid = $('nsStation').value;
        try { alerts = await Ipd.get(`${C.base}StationAlerts${sid ? '?stationId=' + sid : ''}`) || []; } catch { alerts = []; }
        const open = alerts.filter(a => !a.row.AckAt), seen = alerts.filter(a => a.row.AckAt);
        box.innerHTML = !alerts.length ? '' : `<div class="ns-alerts">
            <div class="d-flex justify-content-between align-items-center mb-1"><div class="fw-semibold"><i class="bi bi-prescription2 me-1"></i>Doctors' prescriptions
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
    setInterval(() => { if (!document.hidden) { load(); loadEsc(); loadAlerts(); } }, 60000);
})();
