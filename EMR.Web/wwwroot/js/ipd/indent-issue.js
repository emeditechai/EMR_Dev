/* Pharmacy > Sales > IPD Issue (SQLScripts/2475): the medicine indents of the wards - issue batches (FEFO) or close with a reason.
   2716: any open line may be changed to another medicine in stock (same generic first); the substitute is issued and
   billed in its place and the ward's Nursing Station is alerted when it is issued. */
(function () {
    'use strict';
    const P = window.PhIpd; if (!P) return;
    const E = Ipd.esc, $ = id => document.getElementById(id);
    const REASONS = [['NO_STOCK', 'Out of stock'], ['NOT_STOCKED', 'Not stocked / not available'], ['SUBSTITUTE', 'Substitute needed (ask the doctor)'],
                     ['DOCTOR_STOPPED', 'Stopped by the doctor'], ['DUPLICATE', 'Duplicate request'], ['OTHER', 'Other']];
    const SUB_REASONS = [['NO_STOCK', 'Out of stock'], ['NOT_STOCKED', 'Not stocked'], ['NEAR_EXPIRY', 'Only short-expiry stock'], ['OTHER', 'Other']];
    const qn = v => Number(v || 0), fq = v => Number(qn(v).toFixed(3));
    let selected = null, detail = null;

    const statusPill = s => ({
        PENDING: '<span class="ipd-pill warn">Pending</span>', PARTIAL: '<span class="ipd-pill info">Part issued</span>', COMPLETED: '<span class="ipd-pill ok">Completed</span>',
        CANCELLED: '<span class="ipd-pill muted">Cancelled</span>', ISSUED: '<span class="ipd-pill ok">Issued</span>', NOT_ISSUED: '<span class="ipd-pill alert">Not issued</span>',
        SHORT_CLOSED: '<span class="ipd-pill warn">Part issued, rest not</span>'
    }[s] || `<span class="ipd-pill muted">${E(s)}</span>`);
    const recvPill = s => ({
        PENDING: '<span class="ipd-pill warn">Awaiting ward</span>', RECEIVED: '<span class="ipd-pill ok">Received</span>',
        NOT_RECEIVED: '<span class="ipd-pill alert">Not received</span>', TAKEN_BACK: '<span class="ipd-pill muted">Taken back</span>'
    }[s] || '');
    const priPill = p => p === 'STAT' ? '<span class="ipd-pill alert">STAT</span>' : p === 'URGENT' ? '<span class="ipd-pill warn">Urgent</span>' : '';

    // ── board ────────────────────────────────────────────────────────────────────────────────────────────────
    async function loadBoard() {
        const qs = new URLSearchParams({ status: $('indStatus').value, q: $('indQ').value.trim(), from: $('indFrom').value, to: $('indTo').value });
        let d;
        try { d = await Ipd.get(P.base + 'Board?' + qs); } catch (e) { $('indRows').innerHTML = `<tr><td colspan="4" class="text-danger small">${E(e.message)}</td></tr>`; return; }
        const t = (d.tiles || [])[0] || {}, st = $('indStatus').value;
        const tile = (key, label, val, sub, cls) => `<div class="col-6 col-md-4 col-xl-2"><div class="ipd-tile ${cls} ind-tile ${st === key ? 'sel' : ''}" data-status="${key}">
            <div class="lbl">${label}</div><div class="val">${val ?? 0}</div><div class="sub">${sub}</div></div></div>`;
        $('indTiles').innerHTML = tile('PENDING', 'Pending', t.Pending, 'nothing issued yet', 'warn') + tile('PARTIAL', 'Part issued', t.Partial, 'lines still open', 'accent')
            + tile('OPEN', 'Urgent / STAT', t.UrgentOpen, 'open now', 'bad') + tile('NOT_RECEIVED', 'Not received', t.NotReceived, 'ward did not get it', 'bad')
            + tile('COMPLETED', 'Completed today', t.CompletedToday, 'all lines closed', 'good') + tile('ALL', 'Not issued today', t.NotIssuedToday, 'lines closed with a reason', 'warn');
        const rows = d.rows || [];
        $('indCount').textContent = rows.length || '';
        $('indRows').innerHTML = rows.length ? rows.map(r => `<tr class="ind-row pri-${E(r.Priority)} ${r.IndentId === selected ? 'sel' : ''}" data-id="${r.IndentId}">
            <td><div class="fw-semibold font-monospace small">${E(r.IndentNo)} ${priPill(r.Priority)}</div><div class="small text-muted">${Ipd.dt(r.IndentAt)}</div></td>
            <td><div class="fw-semibold">${E(r.PatientName)}</div><div class="small text-muted">${E(r.IpNo)} · ${E(r.BedNumber || 'no bed')}${r.WardName ? ' · ' + E(r.WardName) : ''}</div></td>
            <td class="text-center small"><span class="fw-semibold">${r.OpenLines}</span> open / ${r.Lines}${r.NotReceived ? `<div class="text-danger">${r.NotReceived} not received</div>` : ''}</td>
            <td>${statusPill(r.Status)}${!r.IsOpen || r.Billed ? '<div class="small text-danger mt-1">Not admitted / billed</div>' : ''}</td></tr>`).join('')
            : '<tr><td colspan="4" class="text-muted small">No indents for this filter.</td></tr>';
    }

    // ── detail: a line table; Issue / Not issue open a popup (batches nearest expiry first) ─────────────────────
    const isOpen = l => ['PENDING', 'PARTIAL'].includes(l.Status);
    const conv = l => qn(l.ConversionQty) > 1 ? qn(l.ConversionQty) : 1;
    const su = l => E(l.SaleUom || 'unit');
    const asked = l => l.QtyMode === 'P' && conv(l) > 1
        ? `${fq(l.QtyIn)} ${E(l.PurchaseUom || 'pack')}<div class="small text-muted">${fq(l.ReqQty)} ${su(l)}</div>` : `${fq(l.ReqQty)} <span class="small text-muted">${su(l)}</span>`;
    const inPacks = (l, units) => conv(l) > 1 && units > 0 ? ` <span class="text-muted">(= ${fq(units / conv(l))} ${E(l.PurchaseUom || 'pack')})</span>` : '';
    const reasonSelect = (id, val, list = REASONS) => `<select id="${id}" class="form-select form-select-sm"><option value="">Reason…</option>${list.map(r => `<option value="${r[0]}" ${val === r[0] ? 'selected' : ''}>${r[1]}</option>`).join('')}</select>`;
    // what is issued for a line: the medicine asked, or the substitute the pharmacy chose (2716)
    const subbed = l => !!l.SubItemId;
    const issName = l => subbed(l) ? l.SubItemName : l.ItemName;
    const issStock = l => qn(subbed(l) ? l.SubStock : l.Stock);
    const forWhat = l => subbed(l) ? ` <span class="text-muted fw-normal">for ${E(l.ItemName)}</span>` : '';
    const isu = l => E(subbed(l) ? (l.SubSaleUom || 'unit') : (l.SaleUom || 'unit'));   // the unit of the medicine issued
    const genPill = l => l.SubSameGeneric ? ' <span class="ipd-pill ok">same generic</span>' : ' <span class="ipd-pill warn">different medicine</span>';

    async function batchesFor(l) {
        if (issStock(l) <= 0) return [];
        try { return await Ipd.get(P.base + 'Batches?itemId=' + (l.SubItemId || l.ItemId) + '&storeId=' + detail.header[0].StoreId) || []; } catch { return []; }
    }
    const fefo = (batches, need) => batches.map(b => { const q = Math.min(need, qn(b.Stock)); need = fq(need - q); return fq(q); });

    async function openIndent(id) {
        selected = id;
        document.querySelectorAll('.ind-row').forEach(r => r.classList.toggle('sel', Number(r.dataset.id) === id));
        $('indDetail').innerHTML = '<div class="ind-detail-empty">Loading…</div>';
        try { detail = await Ipd.get(P.base + 'Detail?id=' + id); } catch (e) { $('indDetail').innerHTML = `<div class="alert alert-danger mb-0">${E(e.message)}</div>`; return; }
        if (!(detail.header || [])[0]) { $('indDetail').innerHTML = '<div class="alert alert-warning mb-0">The indent was not found.</div>'; return; }
        render();
    }

    function render() {
        const h = detail.header[0], lines = detail.lines || [], issues = detail.issues || [];
        const open = lines.filter(isOpen), canAct = P.can.issue, canIssue = canAct && h.CanIssue;
        const blocked = !h.CanIssue && open.length ? `<div class="alert alert-warning py-2 small mb-3"><i class="bi bi-lock me-1"></i>The patient is ${E((h.AdmissionStatus || '').replace('_', ' ').toLowerCase())}${h.Billed ? ' and the final bill is made' : ''}: nothing can be issued. Close the open lines with "Not issue".</div>` : '';
        const flags = l => `${l.ScheduleCode ? ` <span class="badge text-bg-light border">Sch ${E(l.ScheduleCode)}</span>` : ''}${l.IsHighAlert ? ' <span class="ipd-pill alert">High alert</span>' : ''}${l.IsLasa ? ' <span class="ipd-pill warn">LASA</span>' : ''}${l.IsColdChain ? ' <span class="ipd-pill info">Cold chain</span>' : ''}`;
        const why = l => l.Status === 'CANCELLED' ? `Cancelled by the ward: ${E(l.CancelReason || '')}`
            : l.NotIssueReason ? `${E(l.NotIssueReasonText || l.NotIssueReason)}${l.NotIssueRemarks ? ': ' + E(l.NotIssueRemarks) : ''} · ${E(l.NotIssuedBy || '')}` : '';
        const subFlags = l => `${l.SubScheduleCode ? ` <span class="badge text-bg-light border">Sch ${E(l.SubScheduleCode)}</span>` : ''}${l.SubIsHighAlert ? ' <span class="ipd-pill alert">High alert</span>' : ''}${l.SubIsLasa ? ' <span class="ipd-pill warn">LASA</span>' : ''}${l.SubIsColdChain ? ' <span class="ipd-pill info">Cold chain</span>' : ''}`;
        const changed = l => subbed(l) ? `<div class="ind-sub"><i class="bi bi-arrow-left-right me-1"></i>Changed to <b>${E(l.SubItemName)}</b>${genPill(l)}${subFlags(l)}
            <div class="small text-muted">${E(l.SubItemCode || '')}${l.SubPackSize ? ' · ' + E(l.SubPackSize) : ''}${l.SubReasonText ? ' · ' + E(l.SubReasonText) : ''}${l.SubRemarks ? (l.SubReasonText ? ': ' : ' · ') + E(l.SubRemarks) : ''} · ${E(l.SubBy || '')} ${Ipd.dt(l.SubAt)}
            ${isOpen(l) && canIssue ? ` · <button type="button" class="btn btn-link btn-sm p-0 align-baseline l-unsub" data-line="${l.LineId}">Undo change</button>` : ''}</div></div>` : '';
        const subBtn = l => canIssue ? `<button type="button" class="btn btn-sm ${!subbed(l) && qn(l.Stock) < qn(l.OpenQty) ? 'btn-primary' : 'btn-outline-primary'} l-sub" data-line="${l.LineId}"
            title="${subbed(l) ? 'Choose another medicine' : 'Issue another medicine in stock in its place'}"><i class="bi bi-arrow-left-right${subbed(l) ? '' : ' me-1'}"></i>${subbed(l) ? '' : 'Change'}${!subbed(l) && qn(l.SubInStock) > 0 ? ` <span class="badge text-bg-light" title="Medicines of the same generic in stock">${qn(l.SubInStock)} same generic</span>` : ''}</button>` : '';
        $('indDetail').innerHTML = `
            <div class="d-flex justify-content-between flex-wrap gap-2 mb-3">
                <div><div class="h5 fw-bold mb-0">${E(h.IndentNo)} ${priPill(h.Priority)} ${statusPill(h.Status)}</div>
                    <div class="small text-muted">${Ipd.dt(h.IndentAt)} · raised by ${E(h.RaisedBy || '')} · ${E(h.StoreName || '')}${h.DoctorName ? ' · Dr ' + E(h.DoctorName) : ''}</div>
                    ${h.Remarks ? `<div class="small mt-1"><i class="bi bi-chat-left-text me-1"></i>${E(h.Remarks)}</div>` : ''}</div>
                <div class="text-end">${detail.patientUrl ? `<a class="fw-semibold" href="${E(detail.patientUrl)}">${E(h.PatientName)}</a>` : `<span class="fw-semibold">${E(h.PatientName)}</span>`}
                    <div class="small text-muted">${E(h.PatientCode)} · ${E(h.AgeText || '')} ${E(h.Gender || '')} · ${E(Ipd.payer(h.PayerType))}</div>
                    <div class="small text-muted">${E(h.IpNo)} · ${E(h.BedNumber || 'no bed')}${h.WardName ? ' · ' + E(h.WardName) : ''}</div></div></div>
            ${blocked}
            <div class="table-responsive"><table class="table ipd-table align-middle mb-0">
                <thead><tr><th>Medicine</th><th class="text-end">Asked</th><th class="text-end">Issued</th><th class="text-end">Open</th><th class="text-end">Stock</th><th>Status</th><th></th></tr></thead><tbody>
                ${lines.map(l => `<tr class="${isOpen(l) ? '' : 'text-muted'}">
                    <td><div class="fw-semibold ${isOpen(l) ? '' : 'text-body-secondary'}">${E(l.ItemName)}${flags(l)}</div>
                        <div class="small text-muted">${E(l.ItemCode || '')}${l.PackSize ? ' · ' + E(l.PackSize) : ''}${l.Remarks ? ' · <i>' + E(l.Remarks) + '</i>' : ''}${l.ReIndentOfNo ? ' · re-indent of ' + E(l.ReIndentOfNo) : ''}</div>
                        ${changed(l)}
                        ${why(l) ? `<div class="small text-danger">${why(l)}</div>` : ''}</td>
                    <td class="text-end ind-qty">${asked(l)}</td>
                    <td class="text-end ind-qty">${qn(l.IssuedQty) ? fq(l.IssuedQty) : '—'}${qn(l.NotIssuedQty) ? `<div class="small text-danger">not ${fq(l.NotIssuedQty)}</div>` : ''}</td>
                    <td class="text-end ind-qty fw-semibold">${isOpen(l) ? fq(l.OpenQty) : '—'}</td>
                    <td class="text-end ind-qty ${isOpen(l) && issStock(l) < qn(l.OpenQty) ? 'text-danger' : ''}">${isOpen(l) ? fq(issStock(l)) : ''}${isOpen(l) && subbed(l) ? `<div class="small text-muted" title="Stock of ${E(l.ItemName)}">asked ${fq(l.Stock)}</div>` : ''}</td>
                    <td>${statusPill(l.Status)}</td>
                    <td class="text-end text-nowrap">${isOpen(l) && canAct ? `
                        ${subBtn(l)}
                        ${canIssue && issStock(l) > 0 ? `<button type="button" class="btn btn-sm btn-success l-issue" data-line="${l.LineId}"><i class="bi bi-box-arrow-right me-1"></i>Issue</button>` : ''}
                        <button type="button" class="btn btn-sm btn-outline-danger l-not" data-line="${l.LineId}" title="Close as not issued"><i class="bi bi-slash-circle me-1"></i>Not issue</button>` : ''}</td></tr>`).join('')}
            </tbody></table></div>
            ${canIssue && open.some(l => issStock(l) > 0) && open.length > 1 ? `<div class="d-flex justify-content-end mt-2"><button type="button" class="btn btn-outline-success btn-sm" id="indIssueAll"><i class="bi bi-lightning-charge me-1"></i>Issue all available (nearest expiry first)</button></div>` : ''}
            ${open.length && !canAct ? '<div class="small text-muted mt-2">Issuing needs the IPD Issue › Issue permission.</div>' : ''}
            <h6 class="fw-bold mt-4 mb-2">Issued against this indent</h6>
            <div class="table-responsive"><table class="table table-sm ipd-table mb-0"><thead><tr><th>Issue</th><th>Medicine / batch</th><th class="text-end">Qty</th><th class="text-end">Amount</th><th>Ward</th><th></th></tr></thead><tbody>
            ${issues.length ? issues.map(r => `<tr><td><div class="font-monospace small fw-semibold">${E(r.IssueNo)}</div><div class="small text-muted">${Ipd.dt(r.IssueAt)} · ${E(r.IssuedBy || '')}</div></td>
                <td>${E(r.ItemName)} <span class="small text-muted">batch ${E(r.BatchNo)} · exp ${Ipd.date(r.ExpiryDate)}</span>
                    ${r.SubstituteFor ? `<div class="small"><span class="ipd-pill warn">Substitute</span> for ${E(r.SubstituteFor)}</div>` : ''}</td>
                <td class="text-end ind-qty">${fq(r.Qty)}${qn(r.ReturnedQty) ? `<div class="small text-muted">returned ${fq(r.ReturnedQty)}</div>` : ''}</td><td class="text-end">${Ipd.num(r.Amount)}</td>
                <td>${recvPill(r.ReceiveStatus)}${r.ReceivedBy ? `<div class="small text-muted">${E(r.ReceivedBy)} ${Ipd.dt(r.ReceivedAt)}</div>` : ''}${r.ReceiveRemarks ? `<div class="small">${E(r.ReceiveRemarks)}</div>` : ''}</td>
                <td class="text-end">${r.CanTakeBack && P.can.takeBack ? `<button type="button" class="btn btn-sm btn-outline-danger t-back" data-line="${r.LineId}" data-name="${E(r.ItemName)}" title="Take back to stock"><i class="bi bi-arrow-return-left me-1"></i>Take back</button>` : ''}</td></tr>`).join('')
                : '<tr><td colspan="6" class="text-muted small">Nothing issued yet.</td></tr>'}
            </tbody></table></div>`;
    }

    async function process(body) {
        const r = await Ipd.post(P.base + 'Process?id=' + selected, body);
        if (!r.success) { Swal.showValidationMessage(r.error || 'Not saved.'); return false; }
        return Object.assign({}, r.data || {}, { alerted: qn(r.alerted) });
    }
    const after = async (data, fallback) => {
        Ipd.toast(data && data.IssueNo ? `Issued ${data.IssueNo}: ${Ipd.money(data.Total)}${data.alerted ? ' · the ward is alerted: medicine changed' : ''}` : fallback);
        await openIndent(selected); loadBoard();
    };

    // issue one line: batch popup
    async function issueLine(l) {
        const batches = await batchesFor(l);
        if (!batches.length) return Ipd.error('No saleable batch of this medicine in the store (expired, blocked or out of stock).');
        const open = qn(l.OpenQty), init = fefo(batches, open);
        const res = await Swal.fire({
            title: 'Issue ' + E(issName(l)) + forWhat(l), width: 760, showCancelButton: true, confirmButtonText: '<i class="bi bi-box-arrow-right me-1"></i>Issue', confirmButtonColor: '#16a34a',
            showLoaderOnConfirm: true, focusConfirm: false,
            html: `<div class="text-start">
                <div class="d-flex flex-wrap gap-3 small mb-2"><span>Asked <b>${l.QtyMode === 'P' && conv(l) > 1 ? fq(l.QtyIn) + ' ' + E(l.PurchaseUom || 'pack') + ' (' + fq(l.ReqQty) + ' ' + su(l) + ')' : fq(l.ReqQty) + ' ' + su(l)}</b></span>
                    <span>Issued <b>${fq(l.IssuedQty)}</b></span><span>Open <b>${fq(open)} ${su(l)}</b></span><span>In store <b>${fq(issStock(l))} ${isu(l)}</b></span></div>
                ${subbed(l) ? `<div class="alert alert-warning py-2 small mb-2"><i class="bi bi-arrow-left-right me-1"></i>Substitute for <b>${E(l.ItemName)}</b> (${l.SubSameGeneric ? 'same generic' : 'different medicine'}${l.SubReasonText ? ', ' + E(l.SubReasonText) : ''}). It is charged to the patient as ${E(l.SubItemName)}, and the ward's Nursing Station is alerted.</div>` : ''}
                ${l.Remarks ? `<div class="small mb-2"><i class="bi bi-chat-left-text me-1"></i>${E(l.Remarks)}</div>` : ''}
                <table class="table table-sm align-middle mb-2"><thead><tr><th>Batch</th><th>Expiry</th><th class="text-end">Stock</th><th class="text-end">MRP / ${isu(l)}</th><th style="width:120px">Issue (${isu(l)})</th></tr></thead><tbody>
                ${batches.map((b, i) => `<tr><td class="font-monospace">${E(b.BatchNo)}${i === 0 ? ' <span class="ipd-pill info">FEFO</span>' : ''}</td><td>${Ipd.date(b.ExpiryDate)}</td><td class="text-end">${fq(b.Stock)}</td>
                    <td class="text-end">${Ipd.num(b.UnitMrp)}</td><td><input type="number" class="form-control form-control-sm text-end sw-q" data-i="${i}" min="0" max="${fq(b.Stock)}" step="any" value="${init[i]}" /></td></tr>`).join('')}
                </tbody></table>
                <div class="d-flex justify-content-between align-items-center small"><span id="swTot"></span><button type="button" class="btn btn-link btn-sm p-0" id="swFefo">Reset to nearest expiry</button></div>
                <div id="swRest" class="border rounded p-2 mt-2 d-none"><div class="form-check mb-1"><input class="form-check-input" type="checkbox" id="swClose" />
                    <label class="form-check-label small" for="swClose">Close the rest (<span id="swRestQty"></span> ${su(l)}) as not issued</label></div>
                    <div class="d-flex gap-2">${reasonSelect('swReason', '')}<input id="swRem" class="form-control form-control-sm" maxlength="300" placeholder="Remarks" /></div>
                    <div class="small text-muted mt-1">Leave it unticked to keep the rest open for a later issue.</div></div>
                <input id="swNote" class="form-control form-control-sm mt-2" maxlength="300" placeholder="Remarks for the issue (optional)" /></div>`,
            didOpen: () => {
                const pop = Swal.getPopup(), qs = () => [...pop.querySelectorAll('.sw-q')];
                const upd = () => {
                    const tot = fq(qs().reduce((s, x) => s + qn(x.value), 0)), rest = fq(open - tot);
                    pop.querySelector('#swTot').innerHTML = subbed(l) ? `Issuing <b>${tot}</b> ${isu(l)} of ${fq(open)} ${su(l)} open` : `Issuing <b>${tot}</b> of ${fq(open)} ${su(l)}${inPacks(l, tot)}`;
                    pop.querySelector('#swRest').classList.toggle('d-none', !(rest > 0 && tot > 0));
                    pop.querySelector('#swRestQty').textContent = rest;
                };
                pop.addEventListener('input', upd);
                pop.querySelector('#swFefo').addEventListener('click', () => { qs().forEach((x, i) => { x.value = init[i]; }); upd(); });
                upd();
            },
            preConfirm: async () => {
                const pop = Swal.getPopup(), issue = [];
                let tot = 0;
                for (const x of pop.querySelectorAll('.sw-q')) {
                    const b = batches[Number(x.dataset.i)], q = qn(x.value);
                    if (q < 0) { Swal.showValidationMessage('Quantities cannot be negative.'); return false; }
                    if (q > qn(b.Stock)) { Swal.showValidationMessage(`Only ${fq(b.Stock)} in batch ${b.BatchNo}.`); return false; }
                    if (q > 0) { issue.push({ indentLineId: l.LineId, batchId: b.BatchId, qty: fq(q) }); tot += q; }
                }
                if (!issue.length) { Swal.showValidationMessage('Enter the quantity to issue.'); return false; }
                if (fq(tot) > fq(open)) { Swal.showValidationMessage(`At most ${fq(open)} ${l.SaleUom || ''} can be issued.`); return false; }
                const notIssue = [];
                if (fq(tot) < fq(open) && pop.querySelector('#swClose').checked) {
                    const reason = pop.querySelector('#swReason').value, rem = pop.querySelector('#swRem').value.trim();
                    if (!reason) { Swal.showValidationMessage('Choose the reason the rest is not issued.'); return false; }
                    if (reason === 'OTHER' && !rem) { Swal.showValidationMessage('Write the reason ("Other").'); return false; }
                    notIssue.push({ indentLineId: l.LineId, reason, remarks: rem || null });
                }
                return process({ issue, notIssue, storeId: detail.header[0].StoreId, remarks: pop.querySelector('#swNote').value.trim() || null });
            }
        });
        if (res.isConfirmed) await after(res.value, 'Saved');
    }

    // close one line as not issued
    async function notIssueLine(l) {
        const res = await Swal.fire({
            title: 'Not issue ' + E(l.ItemName), showCancelButton: true, confirmButtonText: 'Close as not issued', confirmButtonColor: '#dc2626', showLoaderOnConfirm: true,
            html: `<div class="text-start"><div class="small mb-2">${fq(l.OpenQty)} ${su(l)} open${issStock(l) <= 0 ? ' · <span class="text-danger">no stock in the store</span>' : ''}. The ward sees the reason and can re-indent.</div>
                ${!subbed(l) && qn(l.SubInStock) > 0 && P.can.issue ? `<div class="alert alert-info py-2 small mb-2"><i class="bi bi-arrow-left-right me-1"></i>${qn(l.SubInStock)} medicine(s) of the same generic in stock: "Change" issues one of them instead.</div>` : ''}
                ${reasonSelect('swReason', issStock(l) <= 0 ? 'NO_STOCK' : '')}<input id="swRem" class="form-control form-control-sm mt-2" maxlength="300" placeholder="Remarks (e.g. expected tomorrow)" /></div>`,
            preConfirm: () => {
                const pop = Swal.getPopup(), reason = pop.querySelector('#swReason').value, rem = pop.querySelector('#swRem').value.trim();
                if (!reason) { Swal.showValidationMessage('Choose the reason.'); return false; }
                if (reason === 'OTHER' && !rem) { Swal.showValidationMessage('Write the reason ("Other").'); return false; }
                return process({ issue: [], notIssue: [{ indentLineId: l.LineId, reason, remarks: rem || null }], storeId: detail.header[0].StoreId });
            }
        });
        if (res.isConfirmed) await after(res.value, 'Closed as not issued');
    }

    // every open line with stock, nearest expiry first; the rest stays open
    async function issueAll() {
        const open = (detail.lines || []).filter(l => isOpen(l) && issStock(l) > 0);
        const plan = [];
        for (const l of open) {
            const batches = await batchesFor(l), q = fefo(batches, qn(l.OpenQty));
            batches.forEach((b, i) => { if (q[i] > 0) plan.push({ l, b, qty: q[i] }); });
        }
        if (!plan.length) return Ipd.error('Nothing can be issued from the store.');
        const res = await Swal.fire({
            title: 'Issue all available?', width: 720, showCancelButton: true, confirmButtonText: 'Issue', confirmButtonColor: '#16a34a', showLoaderOnConfirm: true,
            html: `<table class="table table-sm text-start mb-1"><thead><tr><th>Medicine</th><th>Batch</th><th>Expiry</th><th class="text-end">Qty</th></tr></thead><tbody>
                ${plan.map(p => `<tr><td>${E(issName(p.l))}${subbed(p.l) ? ` <span class="ipd-pill warn">for ${E(p.l.ItemName)}</span>` : ''}</td><td class="font-monospace">${E(p.b.BatchNo)}</td><td>${Ipd.date(p.b.ExpiryDate)}</td><td class="text-end">${fq(p.qty)} ${su(p.l)}</td></tr>`).join('')}
                </tbody></table><div class="small text-muted text-start">Lines short of stock stay open for a later issue or "Not issue".${plan.some(p => subbed(p.l)) ? ' The ward is alerted of the changed medicine.' : ''}</div>`,
            preConfirm: () => process({ issue: plan.map(p => ({ indentLineId: p.l.LineId, batchId: p.b.BatchId, qty: p.qty })), notIssue: [], storeId: detail.header[0].StoreId })
        });
        if (res.isConfirmed) await after(res.value, 'Issued');
    }

    // change the medicine of a line to another one in stock in the indent's store, same generic first (2716); then issue it straight away
    async function changeLine(l) {
        const open = qn(l.OpenQty), list = q => Ipd.get(P.base + 'Substitutes?lineId=' + l.LineId + (q ? '&q=' + encodeURIComponent(q) : ''));
        let d;
        try { d = await list(''); } catch (e) { return Ipd.error(e.message); }
        const ln = (d.line || [])[0] || {};
        let opts = d.options || [];
        const sameFirst = opts.filter(o => o.SameGeneric);
        let chosen = (opts.find(o => o.ItemId === l.SubItemId) || sameFirst.find(o => qn(o.Stock) >= open) || sameFirst[0] || {}).ItemId || null;
        const money = v => v == null ? '—' : Ipd.money(v);
        const flagsOf = o => `${o.ScheduleCode ? ` <span class="badge text-bg-light border">Sch ${E(o.ScheduleCode)}</span>` : ''}${o.IsHighAlert ? ' <span class="ipd-pill alert">High alert</span>' : ''}${o.IsLasa ? ' <span class="ipd-pill warn">LASA</span>' : ''}${o.IsColdChain ? ' <span class="ipd-pill info">Cold chain</span>' : ''}`;
        const rows = () => opts.length ? opts.map(o => `<tr class="sw-sub-row ${o.ItemId === chosen ? 'table-primary' : ''}" data-id="${o.ItemId}">
                <td><input class="form-check-input sw-sub" type="radio" name="swSub" value="${o.ItemId}" ${o.ItemId === chosen ? 'checked' : ''} /></td>
                <td><div class="fw-semibold">${E(o.ItemName)}${o.SameGeneric ? ' <span class="ipd-pill ok">same generic</span>' : ''}${flagsOf(o)}${o.ItemId === l.SubItemId ? ' <span class="ipd-pill info">chosen</span>' : ''}</div>
                    <div class="small text-muted">${E(o.ItemCode || '')}${o.GenericName ? ' · ' + E(o.GenericName) : ''}${o.PackSize ? ' · ' + E(o.PackSize) : ''}${o.ManufacturerName ? ' · ' + E(o.ManufacturerName) : ''}</div></td>
                <td class="text-end text-nowrap ${qn(o.Stock) < open ? 'text-warning' : ''}">${fq(o.Stock)} <span class="small text-muted">${E(o.SaleUom || '')}</span></td>
                <td class="text-nowrap">${o.NearestExpiry ? Ipd.date(o.NearestExpiry) : '—'}</td>
                <td class="text-end text-nowrap">${money(o.UnitPrice)}${o.SaleUom ? ` <span class="small text-muted">/ ${E(o.SaleUom)}</span>` : ''}</td></tr>`).join('')
            : '<tr><td colspan="5" class="text-muted small">No medicine in stock in this store matches.</td></tr>';
        const more = () => opts.length >= 100 ? 'Showing the first 100: type to search.' : `${opts.length} medicine${opts.length === 1 ? '' : 's'} in stock`;
        const res = await Swal.fire({
            title: 'Change ' + E(l.ItemName), width: 860, showCancelButton: true, confirmButtonText: '<i class="bi bi-arrow-left-right me-1"></i>Change and issue',
            confirmButtonColor: '#2563eb', showLoaderOnConfirm: true, focusConfirm: false,
            html: `<div class="text-start">
                <div class="small mb-2">${E(l.ItemName)}${ln.GenericName ? ' (' + E(ln.GenericName) + ')' : ''} · open <b>${fq(open)} ${su(l)}</b> · in store <b class="${qn(l.Stock) < open ? 'text-danger' : ''}">${fq(l.Stock)}</b>
                    <span class="text-muted">· medicines in stock in ${E(ln.StoreName || 'the store')}, same generic first</span></div>
                <div class="d-flex gap-2 align-items-center mb-2"><input id="swSubQ" class="form-control form-control-sm" maxlength="100" placeholder="Search medicine, code or generic" autocomplete="off" />
                    <span class="small text-muted text-nowrap" id="swSubMore">${more()}</span></div>
                <div class="ind-sub-list"><table class="table table-sm table-hover align-middle mb-2 small"><thead class="text-nowrap"><tr><th></th><th>Medicine</th><th class="text-end">Stock</th><th>Nearest expiry</th><th class="text-end">Price</th></tr></thead>
                    <tbody id="swSubRows">${rows()}</tbody></table></div>
                <div class="d-flex gap-2">${reasonSelect('swSubReason', l.SubReason || (qn(l.Stock) < open ? 'NO_STOCK' : ''), SUB_REASONS).replace('Reason…', 'Reason (optional)')}
                    <input id="swSubRem" class="form-control form-control-sm" maxlength="300" placeholder="Remarks (optional)" value="${E(l.SubRemarks || '')}" /></div>
                <div class="small text-muted mt-2"><i class="bi bi-info-circle me-1"></i>The patient is charged for the medicine issued (its batch and price). The ward's Nursing Station is alerted when it is issued; the ward marks it Not received if it must not be given.</div></div>`,
            didOpen: () => {
                const pop = Swal.getPopup(), tb = pop.querySelector('#swSubRows');
                const paint = () => { tb.innerHTML = rows(); pop.querySelector('#swSubMore').textContent = more(); };
                tb.addEventListener('click', e => {
                    const tr = e.target.closest('.sw-sub-row'); if (!tr) return;
                    chosen = Number(tr.dataset.id); Swal.resetValidationMessage(); paint();
                });
                let t, seq = 0;
                pop.querySelector('#swSubQ').addEventListener('input', e => {
                    clearTimeout(t);
                    t = setTimeout(async () => {
                        const my = ++seq;
                        try { const r = await list(e.target.value.trim()); if (my === seq) { opts = r.options || []; paint(); } } catch (x) { Swal.showValidationMessage(x.message); }
                    }, 300);
                });
                pop.querySelector('#swSubQ').focus();
            },
            preConfirm: async () => {
                const pop = Swal.getPopup();
                if (!chosen) { Swal.showValidationMessage('Choose the medicine to issue instead.'); return false; }
                const reason = pop.querySelector('#swSubReason').value || null, rem = pop.querySelector('#swSubRem').value.trim();
                const r = await Ipd.post(P.base + 'Substitute?lineId=' + l.LineId, { subItemId: chosen, reason, remarks: rem || null });
                if (!r.success) { Swal.showValidationMessage(r.error || 'Not saved.'); return false; }
                return chosen;
            }
        });
        if (!res.isConfirmed) return;
        await openIndent(selected); loadBoard();
        const now = (detail.lines || []).find(x => x.LineId === l.LineId);
        if (now && isOpen(now) && issStock(now) > 0 && detail.header[0].CanIssue) await issueLine(now);
    }

    async function undoChange(l) {
        const ok = await Swal.fire({ title: 'Undo the change?', html: `Issue <b>${E(l.ItemName)}</b> again instead of ${E(l.SubItemName)}.`, showCancelButton: true,
            confirmButtonText: 'Undo change', showLoaderOnConfirm: true,
            preConfirm: async () => {
                const r = await Ipd.post(P.base + 'Substitute?lineId=' + l.LineId, { subItemId: null });
                if (!r.success) { Swal.showValidationMessage(r.error || 'Not saved.'); return false; }
                return true;
            } });
        if (ok.isConfirmed) { Ipd.toast('Back to ' + l.ItemName); await openIndent(selected); }
    }

    $('indDetail').addEventListener('click', async e => {
        const line = id => (detail.lines || []).find(x => x.LineId === Number(id));
        const i = e.target.closest('.l-issue'); if (i) return issueLine(line(i.dataset.line));
        const n = e.target.closest('.l-not'); if (n) return notIssueLine(line(n.dataset.line));
        const c = e.target.closest('.l-sub'); if (c) return changeLine(line(c.dataset.line));
        const u = e.target.closest('.l-unsub'); if (u) return undoChange(line(u.dataset.line));
        if (e.target.closest('#indIssueAll')) return issueAll();
        const t = e.target.closest('.t-back'); if (!t) return;
        const remarks = await Ipd.reason(`Take back ${t.dataset.name} to stock?`, 'Remarks (e.g. found in the pharmacy, never sent)');
        if (!remarks) return;
        const r = await Ipd.post(P.base + 'TakeBack?lineId=' + t.dataset.line, { remarks });
        if (!r.success) return Ipd.error(r.error);
        Ipd.toast('Taken back ' + (r.data.IssueNo || '')); openIndent(selected); loadBoard();
    });

    $('indRows').addEventListener('click', e => { const r = e.target.closest('.ind-row'); if (r) openIndent(Number(r.dataset.id)); });
    $('indTiles').addEventListener('click', e => { const t = e.target.closest('.ind-tile'); if (!t) return; $('indStatus').value = t.dataset.status; loadBoard(); });
    let qt; $('indQ').addEventListener('input', () => { clearTimeout(qt); qt = setTimeout(loadBoard, 300); });
    ['indStatus', 'indFrom', 'indTo'].forEach(id => $(id).addEventListener('change', loadBoard));
    $('indRefresh').addEventListener('click', () => { loadBoard(); if (selected) openIndent(selected); });
    loadBoard();
    setInterval(() => { if (!document.hidden) loadBoard(); }, 60000);   // new indents from the wards
})();
