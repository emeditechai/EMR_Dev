/* IPD Patient > Visiting Card (SQLScripts/2630): the patient's visiting cards with the visiting hours of the current ward
   (Ward Master). Issue a card for an attendant (or anyone typed), print one or all, cancel a lost / returned card.
   Config window.IpdVCard = { id, base, open, can }. The print links come from the server, encrypted. */
(function () {
    'use strict';
    const C = window.IpdVCard, U = window.IpdClinUi;
    if (!C || !U) return;
    const { E, $ } = U;
    const DAYS = { MON: 'Mon', TUE: 'Tue', WED: 'Wed', THU: 'Thu', FRI: 'Fri', SAT: 'Sat', SUN: 'Sun' }, ORDER = Object.keys(DAYS);
    let D = null;

    const t12 = hhmm => { const [h, m] = String(hhmm || '').split(':').map(Number); if (isNaN(h)) return hhmm || ''; return `${((h + 11) % 12) + 1}:${String(m || 0).padStart(2, '0')} ${h < 12 ? 'AM' : 'PM'}`; };
    function daysText(d) {
        if (!d) return 'Every day';
        const idx = d.split(',').map(x => ORDER.indexOf(x)).filter(i => i >= 0).sort((a, b) => a - b);
        if (idx.length === 7) return 'Every day';
        if (idx.length >= 3 && idx[idx.length - 1] - idx[0] === idx.length - 1) return `${DAYS[ORDER[idx[0]]]} - ${DAYS[ORDER[idx[idx.length - 1]]]}`;
        return idx.map(i => DAYS[ORDER[i]]).join(', ');
    }

    async function open() {
        try { D = await Ipd.get(`${C.base}VisitorCards?id=${C.id}`); } catch (e) { return Ipd.error(e.message); }
        if (!D || !D.info) return Ipd.error('The admission was not found.');
        render();
    }

    function render() {
        const i = D.info, slots = D.slots || [], cards = D.cards || [], att = D.attendants || [];
        const active = cards.filter(c => c.row.Status === 'ACTIVE').length, limit = Number(i.CardsPerPatient ?? 2);
        const canIssue = C.can && C.open && i.IsOpen && active < limit;
        const hours = slots.length
            ? slots.map(s => `<div class="vc-slot"><span><b>${E(s.SlotName)}</b> <span class="text-muted">${E(daysText(s.Days))}</span></span><span class="fw-semibold">${t12(s.FromTime)} - ${t12(s.ToTime)}</span></div>`).join('')
            : '<div class="small text-muted">No visiting hours set for this ward (Master &rsaquo; Ward Master &rsaquo; Edit). The card says "ask the ward".</div>';
        const rows = cards.length ? cards.map(({ row: c, print }) => {
            const on = c.Status === 'ACTIVE';
            return `<tr class="${on ? '' : 'text-muted'}"><td class="font-monospace small fw-semibold">${E(c.CardNo)}</td>
                <td>${c.HolderName ? `<div class="fw-semibold">${E(c.HolderName)}</div>` : '<span class="text-muted small">not named</span>'}<div class="small text-muted">${E([c.Relation, c.Phone].filter(Boolean).join(' · '))}</div></td>
                <td class="small text-nowrap">${Ipd.dt(c.IssuedAt)}<div class="text-muted">${E(c.IssuedByName || '')}</div></td>
                <td class="small">${on ? '<span class="badge text-bg-success">active</span>' : `<span class="badge text-bg-light border">cancelled</span><div class="text-muted">${E(c.CancelReason || '')}</div>`}</td>
                <td class="text-end text-nowrap">${on && print ? `<a class="btn btn-sm btn-outline-primary" href="${E(print)}" target="_blank" title="Print this card"><i class="bi bi-printer"></i></a>` : ''}
                    ${on && C.can ? `<button type="button" class="btn btn-sm btn-outline-danger vc-cancel" data-id="${c.CardId}" data-no="${E(c.CardNo)}" title="Cancel (lost / returned)"><i class="bi bi-x-lg"></i></button>` : ''}</td></tr>`;
        }).join('') : '<tr><td colspan="5" class="text-muted small py-3 text-center">No visiting card issued yet.</td></tr>';
        const issue = canIssue ? `<div class="vc-issue mt-3"><div class="fw-semibold small mb-2"><i class="bi bi-plus-circle me-1"></i>Issue a card</div><div class="row g-2">
                ${att.length ? U.field('vcAtt', 'Attendant', U.sel('vcAtt', att.map((a, n) => [n, `${a.Name}${a.Relation ? ' (' + a.Relation + ')' : ''}`]), '', '— someone else —'), 'col-12 col-md-4') : ''}
                ${U.field('vcName', 'Name on the card', U.text('vcName', '', 'maxlength="150" placeholder="optional"'), att.length ? 'col-12 col-md-3' : 'col-12 col-md-5')}
                ${U.field('vcRel', 'Relation', U.text('vcRel', '', 'maxlength="50"'), 'col-6 col-md-2')}
                ${U.field('vcPhone', 'Phone', U.text('vcPhone', '', 'maxlength="20"'), 'col-6 col-md-3')}</div>
                <div class="text-end mt-2"><button type="button" class="btn btn-sm btn-primary" id="vcIssue"><i class="bi bi-person-badge me-1"></i>Issue card</button></div></div>`
            : (!C.can || !C.open || !i.IsOpen ? '' : `<div class="small text-muted mt-2"><i class="bi bi-info-circle me-1"></i>The ward allows ${limit} card(s) per patient and they are issued: cancel a lost or returned card to issue another.</div>`);
        const body = `
            <div class="rx-head"><div><div class="fw-bold"><i class="bi bi-person-vcard me-1"></i>${E(i.PatientName)} <span class="text-muted fw-normal">· ${E(i.IpNo)}</span></div>
                <div class="small text-muted">${E(i.WardName || 'no ward')}${i.BedNumber ? ' · Bed ' + E(i.BedNumber) : ''}</div></div>
                <div class="small text-end"><div><b>${active}</b> of ${limit} card(s) issued</div><div class="text-muted">Visitors at a time: <b>${i.VisitorsAtATime ?? 'no limit'}</b></div></div></div>
            <div class="fw-semibold small text-uppercase text-muted mb-1">Visiting hours of the ward</div>${hours}
            ${i.Rules ? `<div class="rx-advice mt-2 small" style="white-space:pre-line">${E(i.Rules)}</div>` : ''}
            <div class="fw-semibold small text-uppercase text-muted mt-3 mb-1">Cards</div>
            <div class="table-responsive"><table class="table table-sm align-middle mb-0"><thead class="table-light"><tr><th>Card no.</th><th>For</th><th>Issued</th><th>Status</th><th></th></tr></thead><tbody>${rows}</tbody></table></div>
            ${issue}`;
        const footer = active && D.printAll ? `<a class="btn btn-primary" href="${E(D.printAll)}" target="_blank"><i class="bi bi-printer me-1"></i>Print ${active > 1 ? 'all ' + active + ' cards' : 'card'}</a>` : '';
        U.modal('vcModal', '<i class="bi bi-person-badge me-1 text-primary"></i>Visiting Card', body, footer);
        const pick = $('vcAtt');
        pick?.addEventListener('change', () => {
            const a = att[Number(pick.value)];
            $('vcName').value = a ? a.Name || '' : ''; $('vcRel').value = a ? a.Relation || '' : ''; $('vcPhone').value = a ? a.Phone || '' : '';
        });
        $('vcIssue')?.addEventListener('click', async e => {
            const b = e.currentTarget; b.disabled = true;
            const r = await Ipd.post(`${C.base}IssueVisitorCard?id=${C.id}`, { holderName: U.v('vcName') || null, relation: U.v('vcRel') || null, phone: U.v('vcPhone') || null });
            if (!r.success) { b.disabled = false; return Ipd.error(r.error); }
            Ipd.toast(`Card ${r.data.CardNo} issued`); open();
        });
        $('vcModal').querySelectorAll('.vc-cancel').forEach(b => b.addEventListener('click', () => cancel(b.dataset.id, b.dataset.no, b)));
    }

    async function cancel(id, no, b) {
        const res = await Swal.fire({
            title: `Cancel visiting card ${no}?`, input: 'select', inputOptions: { Lost: 'Lost', Returned: 'Returned', Damaged: 'Damaged', 'Given to another person': 'Given to another person' },
            inputPlaceholder: 'Reason', showCancelButton: true, confirmButtonText: 'Cancel card', cancelButtonText: 'Keep', confirmButtonColor: '#dc3545',
            inputValidator: v => v ? undefined : 'Choose the reason.'
        });
        const reason = res.isConfirmed ? String(res.value || '').trim() : '';
        if (!reason) return;
        b.disabled = true;
        const r = await Ipd.post(`${C.base}CancelVisitorCard?id=${C.id}`, { cardId: Number(id), reason });
        if (!r.success) { b.disabled = false; return Ipd.error(r.error); }
        Ipd.toast('Card cancelled'); open();
    }

    document.querySelectorAll('.btn-vcards').forEach(b => b.addEventListener('click', open));
})();
