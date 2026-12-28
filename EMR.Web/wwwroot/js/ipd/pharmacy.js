/* IPD Patient workspace > Medicines / Consumables tabs (Phase 4, SQLScripts/2437): issue batches against the IP number, return unused. */
(function () {
    'use strict';
    const P = window.IpdPh; if (!P) return;
    const E = Ipd.esc, cart = { PHARMACY: [], CONSUMABLE: [] };
    let doctors = null, stores = null;

    async function loadDoctors() {
        if (doctors) return doctors;
        try { const d = await Ipd.getOnce(window.IpdBill.base + 'ChargeLookups?id=' + P.id); doctors = d.doctors || []; } catch { doctors = []; }
        return doctors;
    }
    async function initForm(box) {
        const head = box.dataset.head;
        if (!P.can.issue) { box.innerHTML = '<div class="ipo-note"><i class="bi bi-eye"></i>You can see the issues; issuing needs the IPD Patient › Issue medicines permission.</div>'; return; }
        if (!P.open) { box.innerHTML = '<div class="ipo-note"><i class="bi bi-lock"></i>The patient is not admitted (or the final bill is made): nothing can be issued.</div>'; return; }
        const docs = await loadDoctors();
        if (!stores) { try { stores = (await Ipd.get(P.base + 'PhItems?id=' + P.id + '&q=')).stores || []; } catch { stores = []; } }
        const what = head === 'CONSUMABLE' ? 'consumable' : 'medicine';
        box.innerHTML = `<div class="ipo-label"><i class="bi bi-plus-circle-fill"></i>New issue</div>
        <div class="row g-3 align-items-end">
            <div class="col-12 col-lg-5"><label class="form-label">Find a ${what}</label>
                <div class="ipo-search"><i class="bi bi-search"></i><input class="form-control p-find" autocomplete="off" placeholder="Name, code or barcode (at least 2 letters)" /><div class="sug-list list-group p-sug"></div></div></div>
            <div class="col-6 col-lg-2"><label class="form-label">Store</label><select class="form-select p-store">${stores.map(s => `<option value="${s.StoreId}" ${s.IsDefault ? 'selected' : ''}>${E(s.StoreName)}</option>`).join('')}</select></div>
            <div class="col-6 col-lg-2"><label class="form-label">Prescribed by</label><select class="form-select p-doc"><option value="">— Select —</option>${docs.map(d => `<option value="${d.Id}" ${d.Id === P.consultant ? 'selected' : ''}>${E(d.Name)}</option>`).join('')}</select></div>
            <div class="col-12 col-lg-3"><label class="form-label">Remarks <span class="text-muted fw-normal">(optional)</span></label><input class="form-control p-rem" maxlength="300" placeholder="e.g. ward indent no." /></div>
        </div>
        <div class="ipo-cart p-cart"></div>`;
        const q = s => box.querySelector(s), find = q('.p-find'), sug = q('.p-sug');
        let t, hits = [], idx = 0;
        const renderSug = () => {
            sug.innerHTML = hits.map((x, i) => `<button type="button" class="list-group-item list-group-item-action sug py-2 px-3 ${i === idx ? 'active' : ''}" data-i="${i}">
                <b>${E(x.ItemName)}</b> <span class="text-muted small">${E(x.ItemCode || '')} · ${E(x.PackSize || '')}${x.ScheduleCode ? ' · Sch ' + E(x.ScheduleCode) : ''}</span>
                ${x.IsHighAlert ? '<span class="ipd-pill alert ms-1">High alert</span>' : ''}${x.IsLasa ? '<span class="ipd-pill warn ms-1">LASA</span>' : ''}
                <span class="float-end small ${Number(x.Stock) > 0 ? 'text-success' : 'text-danger'}">stock ${Number(x.Stock)}</span></button>`).join('');
            sug.style.display = hits.length ? 'block' : 'none';
        };
        find.addEventListener('input', () => {
            clearTimeout(t); const v = find.value.trim();
            if (v.length < 2) { hits = []; renderSug(); return; }
            t = setTimeout(async () => { try { hits = (await Ipd.get(P.base + 'PhItems?id=' + P.id + '&q=' + encodeURIComponent(v) + '&storeId=' + q('.p-store').value)).items || []; } catch { hits = []; } idx = 0; renderSug(); }, 250);
        });
        find.addEventListener('keydown', e => {
            if (sug.style.display !== 'block') return;
            if (e.key === 'ArrowDown' || e.key === 'ArrowUp') { e.preventDefault(); idx = (idx + (e.key === 'ArrowDown' ? 1 : -1) + hits.length) % hits.length; renderSug(); }
            else if (e.key === 'Enter') { e.preventDefault(); pick(hits[idx]); }
            else if (e.key === 'Escape') sug.style.display = 'none';
        });
        sug.addEventListener('mousedown', e => e.preventDefault());
        sug.addEventListener('click', e => { const b = e.target.closest('[data-i]'); if (b) pick(hits[Number(b.dataset.i)]); });
        document.addEventListener('click', e => { if (!sug.contains(e.target) && e.target !== find) sug.style.display = 'none'; });
        q('.p-store').addEventListener('change', () => { if (cart[head].length && !confirm('Changing the store clears the list. Continue?')) return; cart[head] = []; renderCart(); });

        async function pick(x) {
            if (!x) return;
            find.value = ''; hits = []; renderSug();
            let batches = [];
            try { batches = await Ipd.get(P.base + 'PhBatches?itemId=' + x.ItemId + '&storeId=' + q('.p-store').value) || []; } catch (e) { Ipd.error(e.message); return; }
            if (!batches.length) { Ipd.error('No saleable batch of this item in the store (expired, blocked or out of stock).'); return; }
            const b = batches[0];   // FEFO: nearest expiry first
            if (cart[head].some(c => c.BatchId === b.BatchId)) { Ipd.toast('Already in the list: change the quantity', 'info'); return; }
            cart[head].push({ ItemId: x.ItemId, Name: x.ItemName, Schedule: x.ScheduleCode, Batches: batches, BatchId: b.BatchId, Qty: 1 });
            renderCart();
        }
        const mrpOf = () => cart[head].reduce((s, x) => { const b = x.Batches.find(y => y.BatchId === x.BatchId) || x.Batches[0]; return s + (Number(b.UnitMrp) || 0) * (Number(x.Qty) || 0); }, 0);
        function renderCart() {
            const c = cart[head];
            const mrp = mrpOf();
            q('.p-cart').innerHTML = !c.length ? `<div class="ipo-empty"><i class="bi bi-cart"></i><span>No ${head === 'CONSUMABLE' ? 'consumable' : 'medicine'} added yet. Search above and press <b>Enter</b>; the batch with the nearest expiry is chosen first (FEFO).</span></div>` : `
                <div class="ipo-cart-box"><div class="table-responsive"><table class="table align-middle"><thead><tr><th style="width:44px">#</th><th>Item</th><th style="width:230px">Batch</th><th class="text-end" style="width:90px">Stock</th><th style="width:110px">Qty</th><th class="text-end" style="width:120px">MRP / unit</th><th style="width:56px"></th></tr></thead><tbody>
                ${c.map((x, i) => { const b = x.Batches.find(y => y.BatchId === x.BatchId) || x.Batches[0];
                    return `<tr><td class="text-muted">${i + 1}</td><td><span class="fw-semibold">${E(x.Name)}</span>${x.Schedule ? ` <span class="ipo-type">Sch ${E(x.Schedule)}</span>` : ''}</td>
                    <td><select class="form-select form-select-sm p-batch" data-i="${i}">${x.Batches.map(y => `<option value="${y.BatchId}" ${y.BatchId === x.BatchId ? 'selected' : ''}>${E(y.BatchNo)} · exp ${Ipd.date(y.ExpiryDate)}</option>`).join('')}</select></td>
                    <td class="text-end text-muted">${Number(b.Stock)}</td>
                    <td><input type="number" class="form-control form-control-sm text-end p-qty" data-i="${i}" min="0.001" step="any" value="${x.Qty}" /></td>
                    <td class="text-end">${Ipd.money(b.UnitMrp)}</td>
                    <td class="text-end"><button type="button" class="btn btn-sm btn-light border text-danger ipo-del p-del" data-i="${i}" title="Remove"><i class="bi bi-x-lg"></i></button></td></tr>`; }).join('')}
                </tbody></table></div>
                <div class="ipo-actions"><div class="ipo-total"><span>${c.length} item(s) · MRP value <b class="p-mrp">${Ipd.money(mrp)}</b></span><span class="small text-muted">Charged by the payer's Price Rule, never above MRP.</span></div>
                <button type="button" class="btn btn-light border p-clear">Clear</button><button type="button" class="btn btn-success p-save"><i class="bi bi-box-arrow-right me-1"></i>Issue ${c.length} item(s)</button></div></div>`;
        }
        q('.p-cart').addEventListener('change', e => {
            const b = e.target.closest('.p-batch'), qq = e.target.closest('.p-qty');
            if (b) { cart[head][Number(b.dataset.i)].BatchId = Number(b.value); renderCart(); }
            if (qq) { cart[head][Number(qq.dataset.i)].Qty = Number(qq.value) || 0; const m = q('.p-mrp'); if (m) m.textContent = Ipd.money(mrpOf()); }   // keep the focus: only the total changes
        });
        q('.p-cart').addEventListener('click', async e => {
            if (e.target.closest('.p-del')) { cart[head].splice(Number(e.target.closest('.p-del').dataset.i), 1); renderCart(); return; }
            if (e.target.closest('.p-clear')) { cart[head] = []; renderCart(); return; }
            const s = e.target.closest('.p-save'); if (!s) return;
            const c = cart[head];
            for (const x of c) {
                const b = x.Batches.find(y => y.BatchId === x.BatchId);
                if (!(x.Qty > 0)) return Ipd.error('Enter the quantity of ' + x.Name + '.');
                if (b && x.Qty > Number(b.Stock)) return Ipd.error(`Only ${Number(b.Stock)} of ${x.Name} batch ${b.BatchNo} in the store.`);
            }
            if (!await Ipd.confirm('Issue these items?', `${c.length} item(s), charged to the IP bill.`, 'Issue')) return;
            s.disabled = true;
            try {
                const r = await Ipd.post(P.base + 'Issue?id=' + P.id, { lines: c.map(x => ({ itemId: x.ItemId, batchId: x.BatchId, qty: x.Qty })), head, storeId: Number(q('.p-store').value) || null,
                    doctorId: Number(q('.p-doc').value) || null, remarks: q('.p-rem').value.trim() || null });
                if (!r.success) { Ipd.error(r.error); return; }
                Ipd.toast(`Issued ${r.data.IssueNo}: ${Ipd.money(r.data.Total)}`);
                cart[head] = []; q('.p-rem').value = ''; renderCart(); loadRows();
                if (window.IpdBillRefresh) window.IpdBillRefresh();
            } finally { s.disabled = false; }
        });
        renderCart();
    }

    function recvCell(r) {
        if (!r.ReceiveStatus) return '<span class="small text-muted">—</span>';
        const pill = { PENDING: '<span class="ipd-pill warn">To receive</span>', RECEIVED: '<span class="ipd-pill ok">Received</span>',
                       NOT_RECEIVED: '<span class="ipd-pill alert">Not received</span>', TAKEN_BACK: '<span class="ipd-pill muted">Taken back by pharmacy</span>' }[r.ReceiveStatus] || '';
        return pill + (r.ReceivedBy ? `<div class="small text-muted">${E(r.ReceivedBy)} ${Ipd.dt(r.ReceivedAt)}</div>` : '') + (r.ReceiveRemarks ? `<div class="small">${E(r.ReceiveRemarks)}</div>` : '');
    }
    window.IpdPhReload = () => loadRows();

    // figures in the tab header and the list counts
    function stats(head, rows, rets) {
        const sum = (list, f) => list.reduce((s, x) => s + (Number(x[f]) || 0), 0);
        const issues = new Set(rows.map(r => r.IssueNo)).size, toRecv = rows.filter(r => r.ReceiveStatus === 'PENDING').length;
        const cell = (v, l, cls) => `<div class="ipo-stat ${cls || ''}"><b>${v}</b><span>${l}</span></div>`;
        const box = document.querySelector(`[data-ph-stats="${head}"]`);
        if (box) box.innerHTML = !rows.length ? '' : cell(issues, 'Issues') + cell(rows.length, 'Items')
            + (head === 'PHARMACY' ? cell(toRecv, 'To receive', toRecv > 0 ? 'warn' : '') : '')
            + (rets.length ? cell(Ipd.money(sum(rets, 'Amount')), 'Returned') : '') + cell(Ipd.money(sum(rows, 'KeptAmount')), 'Amount', 'money');
        const c1 = document.querySelector(`[data-ph-count="${head}"]`), c2 = document.querySelector(`[data-ph-retcount="${head}"]`);
        if (c1) c1.textContent = rows.length ? rows.length + (rows.length === 1 ? ' item' : ' items') : '';
        if (c2) c2.textContent = rets.length ? String(rets.length) : '';
    }

    async function loadRows() {
        for (const tb of document.querySelectorAll('.ipd-ph-rows')) {
            const head = tb.dataset.head, rt = document.querySelector(`.ipd-ph-returns[data-head="${head}"]`);
            let d;
            try { d = await Ipd.get(P.base + 'PhIssues?id=' + P.id + '&head=' + head); } catch (e) { tb.innerHTML = `<tr><td colspan="9" class="text-danger small">${E(e.message)}</td></tr>`; continue; }
            const rows = d.issues || [], rets = d.returns || [];
            tb.innerHTML = rows.length ? rows.map(r => `<tr>
                <td><div class="fw-semibold font-monospace small">${E(r.IssueNo)}</div><div class="small text-muted">${Ipd.dt(r.IssueAt)}</div></td>
                <td><div class="fw-semibold">${E(r.ItemName)}${r.ScheduleCode ? ` <span class="badge text-bg-light border">Sch ${E(r.ScheduleCode)}</span>` : ''}</div>
                    <div class="small text-muted">Batch ${E(r.BatchNo)} · exp ${Ipd.date(r.ExpiryDate)} · ${E(r.StoreName || '')}${r.DoctorName ? ' · Dr ' + E(r.DoctorName) : ''}</div>
                    ${r.SubstituteFor ? `<div class="ind-sub"><i class="bi bi-arrow-left-right me-1"></i>Changed by the pharmacy: given in place of <b>${E(r.SubstituteFor)}</b>. Check it before giving.</div>` : ''}</td>
                <td class="text-end">${Number(r.Qty)}</td><td class="text-end">${Number(r.ReturnedQty) ? Number(r.ReturnedQty) : '—'}</td>
                <td class="text-end">${Ipd.num(r.UnitPrice)}</td><td class="text-end fw-semibold">${Ipd.num(r.KeptAmount)}</td>
                <td class="small">${E(r.IssuedBy || '')}${r.IndentNo ? `<div class="text-muted font-monospace">${E(r.IndentNo)}</div>` : ''}</td>
                ${head === 'PHARMACY' ? `<td>${recvCell(r)}</td>` : ''}
                <td class="text-end text-nowrap">${r.CanReceive && P.can.receive ? `<button type="button" class="btn btn-sm btn-success p-recv" data-line="${r.LineId}" title="Received on the ward"><i class="bi bi-check2"></i></button>
                    ${r.ReceiveStatus === 'PENDING' ? `<button type="button" class="btn btn-sm btn-light border text-danger p-notrecv" data-line="${r.LineId}" data-name="${E(r.ItemName)}" title="Not received"><i class="bi bi-x-lg"></i></button>` : ''}` : ''}
                ${r.CanReIndent && P.can.indent ? `<button type="button" class="btn btn-sm btn-outline-primary p-reind-issue" data-line="${r.LineId}" data-item="${r.ItemId}" data-name="${E(r.ItemName)}" data-qty="${Number(r.Qty)}" data-uom="${E(r.SaleUom || '')}" title="Re-indent"><i class="bi bi-arrow-repeat"></i></button>` : ''}
                ${r.CanReturn && P.can.ret ? `<button type="button" class="btn btn-sm btn-light border p-ret" data-line="${r.LineId}" data-max="${Number(r.KeptQty)}" data-name="${E(r.ItemName)}" title="Return unused"><i class="bi bi-arrow-return-left"></i></button>` : ''}</td></tr>`).join('')
                : `<tr class="ipo-none"><td colspan="9"><i class="bi ${head === 'CONSUMABLE' ? 'bi-bandaid' : 'bi-capsule'}"></i>Nothing issued yet for this admission.</td></tr>`;
            if (head === 'PHARMACY') document.querySelector('.ipd-recv-all')?.classList.toggle('d-none', !(P.can.receive && rows.some(r => r.CanReceive && r.ReceiveStatus === 'PENDING')));
            if (rt) rt.innerHTML = rets.length ? rets.map(r => `<tr><td><div class="font-monospace small fw-semibold">${E(r.IssueNo)}</div><div class="small text-muted">${Ipd.dt(r.IssueAt)} · from ${E(r.FromIssueNo)}</div></td>
                <td>${E(r.ItemName)} <span class="small text-muted">batch ${E(r.BatchNo)}</span></td><td class="text-end">${Number(r.Qty)}</td><td class="text-end">${Ipd.num(r.Amount)}</td>
                <td class="small">${E(r.Remarks || '')}</td><td class="small">${E(r.ReturnedBy || '')}</td></tr>`).join('') : '<tr class="ipo-none"><td colspan="6"><i class="bi bi-arrow-return-left"></i>No returns.</td></tr>';
            stats(head, rows, rets);
        }
    }
    document.addEventListener('click', async e => {
        const b = e.target.closest('.p-ret'); if (!b || !window.Swal) return;
        const max = Number(b.dataset.max);
        const r = await Swal.fire({
            title: 'Return unused ' + b.dataset.name, html: `<div class="text-start small mb-2">Up to ${max} can be returned to the store.</div>
                <input id="rq" type="number" class="form-control mb-2" min="0.001" max="${max}" step="any" value="${max}" />
                <input id="rr" class="form-control" maxlength="300" placeholder="Reason (e.g. patient discharged, dose changed)" />`,
            showCancelButton: true, confirmButtonText: 'Return',
            preConfirm: () => { const qv = Number(document.getElementById('rq').value), rv = document.getElementById('rr').value.trim();
                if (!(qv > 0) || qv > max) { Swal.showValidationMessage('Enter a quantity up to ' + max + '.'); return false; }
                if (!rv) { Swal.showValidationMessage('Enter the reason.'); return false; } return { qv, rv }; }
        });
        if (!r.isConfirmed) return;
        const res = await Ipd.post(P.base + 'Return?id=' + P.id, { lines: [{ lineId: Number(b.dataset.line), qty: r.value.qv }], reason: r.value.rv });
        if (!res.success) return Ipd.error(res.error);
        Ipd.toast('Returned ' + res.data.IssueNo); loadRows();
        if (window.IpdBillRefresh) window.IpdBillRefresh();
    });

    // ward receipt of indent issues (SQLScripts/2475)
    async function receive(lines) {
        const r = await Ipd.post(P.base + 'Receive?id=' + P.id, { lines });
        if (!r.success) return Ipd.error(r.error);
        Ipd.toast(lines.every(l => l.received) ? 'Received' : 'Marked not received'); loadRows();
        if (window.IpdIndentReload) window.IpdIndentReload();
    }
    document.addEventListener('click', async e => {
        const ok = e.target.closest('.p-recv');
        if (ok) return receive([{ lineId: Number(ok.dataset.line), received: true }]);
        const no = e.target.closest('.p-notrecv');
        if (no) {
            const why = await Ipd.reason('Not received: ' + no.dataset.name, 'Reason (e.g. not delivered, wrong item, damaged)'); if (!why) return;
            return receive([{ lineId: Number(no.dataset.line), received: false, remarks: why }]);
        }
        if (e.target.closest('.ipd-recv-all')) {
            let d; try { d = await Ipd.get(P.base + 'PhIssues?id=' + P.id + '&head=PHARMACY'); } catch (x) { return Ipd.error(x.message); }
            const pend = (d.issues || []).filter(r => r.CanReceive && r.ReceiveStatus === 'PENDING');
            if (!pend.length) return;
            if (!await Ipd.confirm('Receive all pending items?', pend.map(r => E(r.ItemName) + ' × ' + Number(r.KeptQty) + (r.SubstituteFor ? ` <span class="ipd-pill warn">for ${E(r.SubstituteFor)}</span>` : '')).join('<br>'), 'Receive')) return;
            return receive(pend.map(r => ({ lineId: r.LineId, received: true })));
        }
        const ri = e.target.closest('.p-reind-issue');
        if (ri && window.IpdReIndent) window.IpdReIndent({ itemId: Number(ri.dataset.item), name: ri.dataset.name, qty: Number(ri.dataset.qty), uom: ri.dataset.uom, issueLineId: Number(ri.dataset.line) });
    });

    Ipd.onShow(['tab-indent', 'tab-consumables'], () => { document.querySelectorAll('.ipd-ph-form').forEach(initForm); loadRows(); });   // on first open
})();
