// LAB > Phlebotomist Visit Report (moved out of the view: EMR.Web string-literal limit, CS8103)
(() => {
    const LABEL = { ASSIGNED: 'Assigned', ACCEPTED: 'Accepted', ON_THE_WAY: 'On the Way', REACHED: 'Reached', IN_PROGRESS: 'In Progress',
                    COLLECTED: 'Sample Collected', HANDED_OVER: 'Handed Over', RECEIVED: 'Received at Lab', UNAVAILABLE: 'Patient Not Available',
                    SKIPPED: 'Skipped', NOT_VISITED: 'Not visited', RESCHEDULED: 'Reschedule asked', CANCELLED: 'Cancelled', CLOSED: 'Closed by office' };
    const BADGE = { COLLECTED: 'bg-success', HANDED_OVER: 'bg-success', RECEIVED: 'bg-success', SKIPPED: 'bg-warning text-dark', NOT_VISITED: 'bg-warning text-dark',
                    UNAVAILABLE: 'bg-danger', CANCELLED: 'bg-danger', RESCHEDULED: 'bg-secondary', CLOSED: 'bg-secondary' };
    const OPEN = ['ASSIGNED', 'ACCEPTED', 'ON_THE_WAY', 'REACHED', 'IN_PROGRESS', 'SKIPPED', 'UNAVAILABLE'];
    const DONE = ['COLLECTED', 'HANDED_OVER', 'RECEIVED'];
    const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
    const when = s => s ? new Date(s).toLocaleString('en-GB', { day: 'numeric', month: 'short', hour: 'numeric', minute: '2-digit' }) : '—';
    const time = s => s ? new Date(s).toLocaleTimeString('en-GB', { hour: 'numeric', minute: '2-digit' }) : '—';
    const n = v => v ? `<span class="fw-semibold">${v}</span>` : '<span class="pv-zero">0</span>';
    let visits = [];

    async function load() {
        const qs = new URLSearchParams({ fromDate: pvFrom.value, toDate: pvTo.value, phlebotomistId: pvWho.value });
        if (pvBranch.value !== '') qs.set('branchId', pvBranch.value);
        try {
            const res = await (await fetch(window.pvDataUrl + '?' + qs)).json();
            if (!res.success) { Swal.fire({ icon: 'warning', text: res.message }); return; }
            pvBranch.innerHTML = (res.branches.length > 1 ? '<option value="0">All my branches</option>' : '')
                + res.branches.map(b => `<option value="${b.id ?? b.Id}">${esc(b.name ?? b.Name)}</option>`).join('');
            pvBranch.value = String(res.branchId);
            const keep = pvWho.value;
            pvWho.innerHTML = '<option value="">All</option>' + res.phlebotomists.map(p => `<option value="${p.Id}">${esc(p.Name)}</option>`).join('');
            pvWho.value = keep;
            visits = res.visits;
            renderSummary(res.summary);
            renderVisits();
        } catch { pvSummary.innerHTML = '<tr><td colspan="12" class="text-center text-danger py-4">Could not load. Try again.</td></tr>'; }
    }

    function renderSummary(list) {
        const sum = k => list.reduce((t, r) => t + (r[k] || 0), 0);
        tVisits.textContent = sum('Visits'); tCollected.textContent = sum('Collected'); tSkipped.textContent = sum('Skipped');
        tNotVisited.textContent = sum('NotVisited'); tNotAvail.textContent = sum('NotAvailable'); tCancelled.textContent = sum('Cancelled');
        tOpen.textContent = sum('StillOpen');
        if (!list.length) { pvSummary.innerHTML = '<tr><td colspan="12" class="text-center text-muted py-4">No home visits in these dates.</td></tr>'; return; }
        pvSummary.innerHTML = list.map(r => `
            <tr>
                <td class="fw-semibold">${esc(r.PhlebotomistName || 'Not assigned')}</td>
                <td class="text-end">${n(r.Visits)}</td><td class="text-end">${n(r.Collected)}</td><td class="text-end">${n(r.Skipped)}</td>
                <td class="text-end">${n(r.NotVisited)}</td><td class="text-end">${n(r.NotAvailable)}</td><td class="text-end">${n(r.Cancelled)}</td>
                <td class="text-end">${n(r.Revisited)}</td><td class="text-end">${n(r.RescheduleAsked)}</td><td class="text-end">${n(r.StillOpen)}</td>
                <td class="text-end">${n(r.DaysOnDuty)}</td><td class="text-end">${Number(r.PayableKm || 0).toFixed(1)}</td>
            </tr>`).join('');
    }

    function shown() {
        const f = pvShow.value;
        return visits.filter(v => !f
            || (f === 'problem' && (v.Skips > 0 || v.NotAvailable > 0 || ['NOT_VISITED', 'CANCELLED', 'SKIPPED', 'UNAVAILABLE'].includes(v.Status)))
            || (f === 'open' && OPEN.includes(v.Status))
            || (f === 'collected' && DONE.includes(v.Status)));
    }

    function renderVisits() {
        const list = shown();
        if (!list.length) { pvVisits.innerHTML = '<tr><td colspan="10" class="text-center text-muted py-4">No visits to show.</td></tr>'; return; }
        pvVisits.innerHTML = list.map(v => `
            <tr>
                <td class="text-nowrap small">${when(v.SlotAt)}</td>
                <td class="small">${esc(v.BranchName || '—')}</td>
                <td class="small">${esc(v.PhlebotomistName || '—')}</td>
                <td>${esc(v.PatientName)}</td>
                <td class="small text-nowrap">${esc(v.BillNo)}${v.ParentVisitId ? '<div class="text-muted">re-collect</div>' : ''}</td>
                <td><span class="badge pv-st ${BADGE[v.Status] || 'bg-primary'}">${esc(LABEL[v.Status] || v.Status)}</span>${v.NeedsReview ? '<div class="small text-warning-emphasis">Needs review</div>' : ''}</td>
                <td class="small">${time(v.StartedAt)}</td><td class="small">${time(v.ReachedAt)}</td><td class="small">${time(v.CollectedAt)}</td>
                <td class="pv-reasons">${esc(v.Reasons) || (v.OutcomeReason ? esc(v.OutcomeReason) : '—')}${v.Revisits > 0 ? `<div class="text-muted">Revisited ${v.Revisits} time(s)</div>` : ''}</td>
            </tr>`).join('');
    }

    pvCsv.addEventListener('click', () => {
        const cell = s => `"${String(s ?? '').replace(/"/g, '""')}"`;
        const rows = [['Slot', 'Branch', 'Phlebotomist', 'Patient', 'Booking', 'Status', 'Started', 'Reached', 'Collected', 'Skips', 'Not available', 'Revisits', 'What happened']]
            .concat(shown().map(v => [when(v.SlotAt), v.BranchName, v.PhlebotomistName, v.PatientName, v.BillNo, LABEL[v.Status] || v.Status, time(v.StartedAt),
                                      time(v.ReachedAt), time(v.CollectedAt), v.Skips || 0, v.NotAvailable || 0, v.Revisits || 0, v.Reasons || v.OutcomeReason || '']));
        const blob = new Blob(['﻿' + rows.map(r => r.map(cell).join(',')).join('\r\n')], { type: 'text/csv;charset=utf-8' });
        const a = document.createElement('a');
        a.href = URL.createObjectURL(blob); a.download = `Phlebotomist_Visits_${pvFrom.value}_${pvTo.value}.csv`; a.click();
        URL.revokeObjectURL(a.href);
    });

    pvShow.addEventListener('change', renderVisits);
    pvBranch.addEventListener('change', () => { pvWho.value = ''; load(); });
    pvFilter.addEventListener('submit', e => { e.preventDefault(); load(); });
    load();
})();
