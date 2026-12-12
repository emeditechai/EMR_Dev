/* IPD Patient workspace > LAB and Radiology tabs (Phase 4, SQLScripts/2436): order at IPD rates, follow sample / report, cancel.
   SQLScripts/2637: the orders are IPD bills (IPD/<BranchCode><FY><serial>); one block per order with Collect samples (LAB, at the
   order or later) and its report prints (Lab Report / Microbiology / image report); each test has a view icon for its values. */
(function () {
    'use strict';
    const P = window.IpdLab; if (!P) return;
    const E = Ipd.esc;
    const cart = { LAB: [], RAD: [] }, items = {}, collectNow = { LAB: false };
    const canCollect = kind => kind === 'LAB' && P.can.collect;   // radiology is collected on order, as always
    let doctors = null;

    const statusPill = s => ({
        ORDERED: '<span class="ipd-pill warn">Ordered</span>', COLLECTED: '<span class="ipd-pill info">Sample collected</span>',
        RECOLLECT: '<span class="ipd-pill alert">Re-collect / rejected</span>', IN_PROCESS: '<span class="ipd-pill info">Result entry</span>',
        VALIDATED: '<span class="ipd-pill info">Validated</span>', REPORTED: '<span class="ipd-pill st-ADMITTED">Reported</span>', CANCELLED: '<span class="ipd-pill st-CANCELLED">Cancelled</span>'
    }[s] || E(s));

    async function loadDoctors() {
        if (doctors) return doctors;
        try { const d = await Ipd.getOnce(window.IpdBill.base + 'ChargeLookups?id=' + P.id); doctors = d.doctors || []; } catch { doctors = []; }
        return doctors;
    }

    async function initForm(box) {
        const kind = box.dataset.kind;
        if (!P.can.order) { box.innerHTML = '<div class="small text-muted">You can see the orders; ordering needs the IPD Patient › Order LAB tests permission.</div>'; return; }
        if (!P.open) { box.innerHTML = '<div class="small text-muted"><i class="bi bi-lock me-1"></i>The patient is not admitted (or the final bill is made): tests cannot be ordered.</div>'; return; }
        let data;
        try { data = await Ipd.get(P.base + 'LabItems?id=' + P.id + '&kind=' + kind); } catch (e) { box.innerHTML = `<div class="text-danger small">${E(e.message)}</div>`; return; }
        if (!(data.hasRateList && data.hasRateList[0] && data.hasRateList[0].HasRateList)) {
            box.innerHTML = '<div class="alert alert-warning py-2 small mb-0"><i class="bi bi-exclamation-triangle me-1"></i>This branch has no IPD LAB Rate List in force today: add it in Master › IPD Master › IPD LAB Rate List.</div>'; return;
        }
        items[kind] = data.items || [];
        const docs = await loadDoctors();
        box.innerHTML = `<div class="row g-2 align-items-end">
            <div class="col-12 col-lg-6 position-relative"><label class="form-label small fw-semibold">Find a test / profile / package</label>
                <input class="form-control l-find" placeholder="${items[kind].length} item(s) on the IPD rate list · type code or name" autocomplete="off" />
                <div class="sug-list list-group l-sug"></div></div>
            <div class="col-6 col-lg-3"><label class="form-label small fw-semibold">Ordering doctor</label>
                <select class="form-select l-doc"><option value="">—</option>${docs.map(d => `<option value="${d.Id}" ${d.Id === P.consultant ? 'selected' : ''}>${E(d.Name)}</option>`).join('')}</select></div>
            <div class="col-6 col-lg-3"><label class="form-label small fw-semibold">Clinical note</label><input class="form-control l-rem" maxlength="300" placeholder="e.g. fever since 3 days" /></div>
            <div class="col-12"><div class="l-cart"></div></div>
        </div>`;
        const q = s => box.querySelector(s);
        const sug = q('.l-sug'), find = q('.l-find');
        let hits = [], idx = 0;
        const renderSug = () => {
            sug.innerHTML = hits.map((x, i) => `<button type="button" class="list-group-item list-group-item-action sug py-2 px-3 ${i === idx ? 'active' : ''}" data-i="${i}">
                <span class="badge text-bg-light border me-1">${E(x.ItemType)}</span><b>${E(x.Name)}</b> <span class="text-muted small">${E(x.Code || '')}${x.DepartmentName ? ' · ' + E(x.DepartmentName) : ''}</span>
                <span class="float-end fw-semibold">${Ipd.money(x.Rate)}</span></button>`).join('');
            sug.style.display = hits.length ? 'block' : 'none';
        };
        const add = x => {
            if (!x) return;
            if (cart[kind].some(c => c.ItemType === x.ItemType && c.ItemId === x.ItemId)) { Ipd.toast('Already in the list', 'info'); return; }
            cart[kind].push({ ItemType: x.ItemType, ItemId: x.ItemId, Name: x.Name, Code: x.Code, Rate: Number(x.Rate), IsUrgent: false });
            find.value = ''; hits = []; renderSug(); renderCart();
        };
        find.addEventListener('input', () => {
            const v = find.value.trim().toLowerCase();
            hits = v.length < 1 ? [] : items[kind].filter(x => (x.Name || '').toLowerCase().includes(v) || (x.Code || '').toLowerCase().includes(v)).slice(0, 25);
            idx = 0; renderSug();
        });
        find.addEventListener('keydown', e => {
            if (sug.style.display !== 'block') return;
            if (e.key === 'ArrowDown' || e.key === 'ArrowUp') { e.preventDefault(); idx = (idx + (e.key === 'ArrowDown' ? 1 : -1) + hits.length) % hits.length; renderSug(); }
            else if (e.key === 'Enter') { e.preventDefault(); add(hits[idx]); }
            else if (e.key === 'Escape') sug.style.display = 'none';
        });
        sug.addEventListener('mousedown', e => e.preventDefault());
        sug.addEventListener('click', e => { const b = e.target.closest('[data-i]'); if (b) add(hits[Number(b.dataset.i)]); });
        document.addEventListener('click', e => { if (!sug.contains(e.target) && e.target !== find) sug.style.display = 'none'; });

        function renderCart() {
            const c = cart[kind], total = c.reduce((s, x) => s + x.Rate, 0);
            q('.l-cart').innerHTML = !c.length ? '<div class="small text-muted">Add tests above; they are ordered together as one LAB bill.</div>' : `
                <table class="table table-sm align-middle mb-2"><thead><tr><th>Item</th><th class="text-end">IPD rate</th><th class="text-center">Urgent</th><th></th></tr></thead><tbody>
                ${c.map((x, i) => `<tr><td><span class="badge text-bg-light border me-1">${E(x.ItemType)}</span>${E(x.Name)} <span class="text-muted small">${E(x.Code || '')}</span></td>
                    <td class="text-end">${Ipd.money(x.Rate)}</td>
                    <td class="text-center"><input type="checkbox" class="form-check-input l-urg" data-i="${i}" ${x.IsUrgent ? 'checked' : ''}></td>
                    <td class="text-end"><button type="button" class="btn btn-sm btn-light border text-danger l-del" data-i="${i}"><i class="bi bi-x-lg"></i></button></td></tr>`).join('')}
                </tbody><tfoot><tr><td class="fw-bold">${c.length} item(s)</td><td class="text-end fw-bold">${Ipd.money(total)}</td><td colspan="2"></td></tr></tfoot></table>
                <div class="d-flex gap-2 justify-content-end align-items-center flex-wrap">
                ${canCollect(kind) ? `<label class="form-check-label small me-auto" title="Collect every sample of this order now: the barcodes are made at once"><input type="checkbox" class="form-check-input me-1 l-collect" ${collectNow[kind] ? 'checked' : ''}>Collect sample(s) now</label>` : ''}
                <button type="button" class="btn btn-light border l-clear">Clear</button>
                <button type="button" class="btn btn-primary l-save"><i class="bi bi-send me-1"></i>Order ${c.length} item(s) · ${Ipd.money(total)}</button></div>`;
        }
        q('.l-cart').addEventListener('change', e => {
            const u = e.target.closest('.l-urg'); if (u) cart[kind][Number(u.dataset.i)].IsUrgent = u.checked;
            const k = e.target.closest('.l-collect'); if (k) collectNow[kind] = k.checked;
        });
        q('.l-cart').addEventListener('click', async e => {
            if (e.target.closest('.l-del')) { cart[kind].splice(Number(e.target.closest('.l-del').dataset.i), 1); renderCart(); return; }
            if (e.target.closest('.l-clear')) { cart[kind] = []; renderCart(); return; }
            const b = e.target.closest('.l-save'); if (!b) return;
            const c = cart[kind];
            const collect = canCollect(kind) && collectNow[kind];
            if (!await Ipd.confirm('Order these tests?', `${c.length} item(s), ${Ipd.money(c.reduce((s, x) => s + x.Rate, 0))}, charged to the IP bill.${collect ? '<br>The samples are collected now.' : ''}`, 'Order')) return;
            b.disabled = true;
            try {
                const r = await Ipd.post(P.base + 'Order?id=' + P.id, { items: c.map(x => ({ itemType: x.ItemType, itemId: x.ItemId, isUrgent: x.IsUrgent })), doctorId: Number(q('.l-doc').value) || null, remarks: q('.l-rem').value.trim() || null, collectNow: collect });
                if (!r.success) { Ipd.error(r.error); return; }
                const bill = `IPD bill ${r.data.BillNo}${r.data.TokenNo ? ', token ' + r.data.TokenNo : ''}`;
                if (r.data.CollectError && window.Swal) Swal.fire({ icon: 'warning', title: 'Ordered: ' + bill, text: 'The samples were not collected: ' + r.data.CollectError + ' Collect them from the order below.' });
                else Ipd.toast(`Ordered: ${bill}${r.data.Collected ? `; ${r.data.Collected} sample(s) collected` : ''}`);
                cart[kind] = []; q('.l-rem').value = ''; renderCart(); loadRows();
                if (window.IpdBillRefresh) window.IpdBillRefresh();
            } finally { b.disabled = false; }
        });
        renderCart();
    }

    // the report prints of an order: one button per report type that has a validated / approved test
    const REPORTS = [
        { key: 'NumericReady', type: 'Numeric', label: 'Lab Report', icon: 'bi-file-earmark-medical' },
        { key: 'TemplateReady', type: 'Template', label: 'Microbiology Report', icon: 'bi-virus' },
        { key: 'ImageReady', type: 'Image', label: kind => kind === 'RAD' ? 'Radiology Report' : 'Descriptive Report', icon: 'bi-file-earmark-image' }
    ];
    const enc = {};   // LabOrderId -> encrypted q token (from the server)
    const orders = {}; // LabOrderId -> first row of the order

    function orderHead(o, n, kind) {
        const pend = Number(o.PendingSamples) || 0, all = Number(o.OrderSamples) || 0;
        const samples = !all ? '' : pend > 0
            ? `<span class="ipd-pill warn"><i class="bi bi-droplet"></i>${pend} of ${all} sample(s) to collect</span>`
            : `<span class="ipd-pill info"><i class="bi bi-check2-circle"></i>${all} sample(s) collected</span>`;
        const ready = Number(o.AllReady) || 0, approved = Number(o.ApprovedReady) || 0;
        const reportPill = !ready ? '' : `<span class="ipd-pill ${approved >= ready ? 'st-ADMITTED' : 'info'}" title="Tests validated or approved by the LAB">${ready} result(s) ready${approved < ready ? ` · ${approved} approved` : ''}</span>`;
        const btns = [];
        if (o.OrderActive && pend > 0 && P.can.collect && kind === 'LAB')
            btns.push(`<button type="button" class="btn btn-sm btn-primary l-collect-now" data-order="${o.LabOrderId}" data-bill="${E(o.BillNo)}"><i class="bi bi-droplet-half me-1"></i>Collect sample(s)</button>`);
        if (P.can.report && enc[o.LabOrderId])
            for (const r of REPORTS) if (Number(o[r.key]) > 0) {
                const label = typeof r.label === 'function' ? r.label(kind) : r.label;
                btns.push(`<button type="button" class="btn btn-sm btn-light border l-print" data-order="${o.LabOrderId}" data-type="${r.type}" data-bill="${E(o.BillNo)}" data-label="${E(label)}"><i class="bi ${r.icon} me-1 text-primary"></i>${E(label)}</button>`);
            }
        return `<tr class="ipd-lab-order"><td colspan="5"><div class="d-flex flex-wrap align-items-center gap-2">
            <i class="bi bi-receipt text-primary"></i><span class="l-bill">${E(o.BillNo)}</span>
            ${o.TokenNo ? `<span class="badge text-bg-light border">Token ${E(o.TokenNo)}</span>` : ''}
            <span class="small text-muted">${Ipd.dt(o.OrderDate)}${o.OrderedByDoctor ? ' · ' + E(o.OrderedByDoctor) : ''}${o.OrderedByUser ? ' · by ' + E(o.OrderedByUser) : ''} · ${n} test(s)</span>
            ${o.OrderActive ? samples + reportPill : '<span class="ipd-pill st-CANCELLED">Cancelled</span>'}
            <div class="ms-auto d-flex flex-wrap gap-1">${btns.join('')}</div></div></td></tr>`;
    }

    const itemRow = r => `<tr class="ipd-lab-item ${r.IsActive ? '' : 'text-muted'}">
        <td><div class="fw-semibold">${E(r.ItemName)}${r.IsUrgent ? ' <span class="ipd-pill alert">Urgent</span>' : ''}</div>
            <div class="small text-muted">${E(r.ItemType)} · ${E(r.ItemCode || '')}${r.DepartmentName ? ' · ' + E(r.DepartmentName) : ''}${r.IpdRemarks ? ' · ' + E(r.IpdRemarks) : ''}</div>
            ${!r.IsActive && r.CancelReason ? `<div class="small text-danger">Cancelled: ${E(r.CancelReason)}</div>` : ''}</td>
        <td>${r.BarcodeNo ? `<span class="font-monospace small">${E(r.BarcodeNo)}</span>` : '<span class="small text-muted">—</span>'}${r.Samples ? `<div class="small text-muted">${r.Collected || 0}/${r.Samples} collected</div>` : ''}</td>
        <td class="text-end fw-semibold">${Ipd.money(r.Price)}</td>
        <td>${statusPill(r.ItemStatus)}</td>
        <td class="text-nowrap text-end">${P.can.report && r.IsActive ? `<button type="button" class="btn btn-sm btn-light border l-view" data-id="${r.LabOrderItemId}" data-name="${E(r.ItemName)}" title="View result values"><i class="bi bi-eye"></i></button>` : ''}
            ${r.CanCancel && P.can.cancel ? `<button type="button" class="btn btn-sm btn-light border text-danger l-cancel" data-id="${r.LabOrderItemId}" title="Cancel test"><i class="bi bi-x-lg"></i></button>` : ''}</td></tr>`;

    async function loadRows() {
        const inc = [...document.querySelectorAll('.ipd-lab-cancelled')].some(c => c.checked);
        for (const tb of document.querySelectorAll('.ipd-lab-rows')) {
            const kind = tb.dataset.kind;
            let data;
            try { data = await Ipd.get(P.base + 'LabOrders?id=' + P.id + '&kind=' + kind + '&includeCancelled=' + inc) || {}; }
            catch (e) { tb.innerHTML = `<tr><td colspan="5" class="text-danger small">${E(e.message)}</td></tr>`; continue; }
            Object.assign(enc, data.enc || {});
            const groups = new Map();
            for (const r of data.rows || []) { if (!groups.has(r.LabOrderId)) groups.set(r.LabOrderId, []); groups.get(r.LabOrderId).push(r); }
            let html = '';
            for (const [id, rs] of groups) { orders[id] = rs[0]; html += orderHead(rs[0], rs.length, kind) + rs.map(itemRow).join(''); }
            tb.innerHTML = html || '<tr><td colspan="5" class="text-muted small">No tests ordered yet.</td></tr>';
        }
    }

    // ── results of one test (view icon) ──
    const resModal = document.getElementById('ipdLabResultModal');
    function resultTable(list) {
        const flagged = f => f && !/^(n|normal)$/i.test(String(f).trim());
        let tpl = '';
        const rows = list.map((x, i) => {
            const value = !x.ready ? `<span class="small text-muted">Not validated yet</span>`
                : x.testValue ? `<span class="${flagged(x.abnormalFlag) ? 'l-flag' : 'fw-semibold'}">${E(x.testValue)}${flagged(x.abnormalFlag) ? ' <span class="badge text-bg-danger">' + E(x.abnormalFlag) + '</span>' : ''}</span>`
                : x.templateHtml ? '<span class="small text-muted">See the report below</span>' : '<span class="small text-muted">—</span>';
            if (x.ready && x.templateHtml) tpl += `<div class="mt-3"><div class="fw-semibold small mb-1">${E(x.testName)}</div><iframe class="l-tpl" sandbox="allow-same-origin" data-i="${i}" title="${E(x.testName)}"></iframe></div>`;
            return `<tr><td><div class="fw-semibold">${E(x.testName)}</div><div class="small text-muted">${E([x.group, x.sampleTypeName, x.barcodeNo].filter(Boolean).join(' · '))}</div></td>
                <td>${value}${x.ready && x.remarks ? `<div class="small text-muted">${E(x.remarks)}</div>` : ''}</td>
                <td class="small">${E(x.unitName || '')}</td><td class="small">${E(x.referenceRange || '')}</td>
                <td><span class="badge ${E(x.reportBadgeClass || 'bg-secondary-subtle text-secondary')}">${E(x.reportStatusName || '')}</span>${x.collectionstatusID === 1 ? '<div class="small text-muted">Sample not collected</div>' : ''}</td></tr>`;
        }).join('');
        return `<div class="table-responsive"><table class="table table-sm align-middle mb-0"><thead><tr><th>Test</th><th>Result</th><th>Unit</th><th>Reference range</th><th>Status</th></tr></thead><tbody>${rows}</tbody></table></div>${tpl}`;
    }
    async function openResults(itemId, name) {
        const body = resModal.querySelector('.l-res-body');
        resModal.querySelector('.l-res-title').textContent = name || 'Test results';
        body.innerHTML = '<div class="text-muted small"><span class="spinner-border spinner-border-sm me-2"></span>Loading…</div>';
        bootstrap.Modal.getOrCreateInstance(resModal).show();
        let d;
        try { d = await Ipd.get(P.base + 'ItemResults?id=' + P.id + '&itemId=' + itemId); }
        catch (e) { body.innerHTML = `<div class="alert alert-warning mb-0">${E(e.message)}</div>`; return; }
        const it = d.item || {};
        const head = `<div class="small text-muted mb-2"><span class="font-monospace">${E(it.BillNo)}</span> · ${Ipd.dt(it.OrderDate)} · ${E(it.ItemType)} ${E(it.ItemCode || '')}</div>`;
        const list = d.results || [];
        body.classList.add('ipd-lab-res');
        body.innerHTML = head + (!d.samples ? '<div class="alert alert-info mb-0"><i class="bi bi-droplet me-1"></i>The sample of this test is not collected yet.</div>'
            : !list.length ? '<div class="alert alert-info mb-0">No result is entered for this test yet.</div>' : resultTable(list));
        body.querySelectorAll('iframe.l-tpl').forEach(f => {
            f.addEventListener('load', () => { try { f.style.height = (f.contentDocument.documentElement.scrollHeight + 16) + 'px'; } catch { /* keep min height */ } });
            f.srcdoc = list[Number(f.dataset.i)].templateHtml;
        });
    }

    // ── report PDF: preview in the page, Print / Download are recorded as prints (as on Report Dispatch) ──
    const pdfModal = document.getElementById('ipdLabPdfModal');
    const pq = s => pdfModal.querySelector(s);
    let pdfJob = null, pdfBlobUrl = null;
    const pdfLink = (o, type, mode) => `${P.pdfUrl}?q=${encodeURIComponent(enc[o] || '')}&mode=${mode}&scope=all&reportingType=${type}&_=${Date.now()}`;
    async function fetchPdf(o, type, mode) {
        const r = await fetch(pdfLink(o, type, mode), { headers: { 'X-Requested-With': 'XMLHttpRequest' } });
        if (!r.ok) {
            let m = null; try { m = (await r.json()).message; } catch { /* not JSON */ }
            throw new Error(m || (r.status === 403 ? 'You do not have permission to print this report.' : 'The report could not be made (' + r.status + ').'));
        }
        const name = /filename="?([^";]+)"?/i.exec(r.headers.get('Content-Disposition') || '');
        return { blob: await r.blob(), provisional: r.headers.get('X-Report-Status') === 'provisional', duplicate: r.headers.get('X-Report-Duplicate') === '1', name: name ? name[1] : 'Report.pdf' };
    }
    function resetPdf() {
        if (pdfBlobUrl) { URL.revokeObjectURL(pdfBlobUrl); pdfBlobUrl = null; }
        pq('.l-pdf-frame').classList.add('d-none'); pq('.l-pdf-frame').removeAttribute('src');
        pq('.l-pdf-error').classList.add('d-none'); pq('.l-pdf-loading').classList.remove('d-none');
        pq('.l-pdf-prov').classList.add('d-none'); pq('.l-pdf-dup').classList.add('d-none');
        pq('.l-pdf-print').disabled = pq('.l-pdf-download').disabled = true;
    }
    async function openPdf(o, type, label, bill) {
        if (type === 'Image') { window.open(P.imageUrl + '?q=' + encodeURIComponent(enc[o] || ''), '_blank'); return; }   // image / descriptive report page
        pdfJob = { o, type };
        resetPdf();
        pq('.l-pdf-title').textContent = `${label} · ${bill}`;
        bootstrap.Modal.getOrCreateInstance(pdfModal).show();
        try {
            const p = await fetchPdf(o, type, 'preview');
            if (pdfJob?.o !== o || pdfJob?.type !== type) return;
            pdfBlobUrl = URL.createObjectURL(p.blob);
            pq('.l-pdf-frame').src = pdfBlobUrl; pq('.l-pdf-frame').classList.remove('d-none');
            pq('.l-pdf-prov').classList.toggle('d-none', !p.provisional);
            pq('.l-pdf-print').disabled = pq('.l-pdf-download').disabled = false;
        } catch (e) { pq('.l-pdf-error').textContent = e.message; pq('.l-pdf-error').classList.remove('d-none'); }
        finally { pq('.l-pdf-loading').classList.add('d-none'); }
    }
    pdfModal?.addEventListener('hidden.bs.modal', () => { pdfJob = null; resetPdf(); });
    pq('.l-pdf-print')?.addEventListener('click', async e => {
        if (!pdfJob) return;
        const b = e.currentTarget; b.disabled = true;
        try {
            const p = await fetchPdf(pdfJob.o, pdfJob.type, 'print');
            pq('.l-pdf-dup').classList.toggle('d-none', !p.duplicate);
            const f = document.createElement('iframe');
            f.style.cssText = 'position:fixed;right:0;bottom:0;width:0;height:0;border:0;';
            const url = URL.createObjectURL(p.blob);
            f.onload = () => { try { f.contentWindow.focus(); f.contentWindow.print(); } catch { window.open(url, '_blank'); } setTimeout(() => { f.remove(); URL.revokeObjectURL(url); }, 60000); };
            f.src = url; document.body.appendChild(f);
        } catch (err) { Ipd.error(err.message); }
        finally { b.disabled = false; }
    });
    pq('.l-pdf-download')?.addEventListener('click', async e => {
        if (!pdfJob) return;
        const b = e.currentTarget; b.disabled = true;
        try {
            const p = await fetchPdf(pdfJob.o, pdfJob.type, 'download');
            pq('.l-pdf-dup').classList.toggle('d-none', !p.duplicate);
            const a = document.createElement('a'), url = URL.createObjectURL(p.blob);
            a.href = url; a.download = p.name; document.body.appendChild(a); a.click(); a.remove();
            setTimeout(() => URL.revokeObjectURL(url), 30000);
        } catch (err) { Ipd.error(err.message); }
        finally { b.disabled = false; }
    });

    document.addEventListener('click', async e => {
        const v = e.target.closest('.l-view');
        if (v) return openResults(v.dataset.id, v.dataset.name);
        const pr = e.target.closest('.l-print');
        if (pr) return openPdf(Number(pr.dataset.order), pr.dataset.type, pr.dataset.label, pr.dataset.bill);
        const col = e.target.closest('.l-collect-now');
        if (col) {
            const o = orders[col.dataset.order] || {};
            if (!await Ipd.confirm('Collect the samples?', `${E(col.dataset.bill)}: ${Number(o.PendingSamples) || 0} sample(s) are collected now and their barcodes made.`, 'Collect')) return;
            col.disabled = true;
            try {
                const r = await Ipd.post(P.base + 'CollectSamples?id=' + P.id + '&labOrderId=' + col.dataset.order, {});
                if (!r.success) return Ipd.error(r.error);
                Ipd.toast(`${r.data.Collected || 0} sample(s) collected${r.data.StillPending ? `; ${r.data.StillPending} still pending` : ''}`);
                loadRows();
            } finally { col.disabled = false; }
            return;
        }
        const b = e.target.closest('.l-cancel'); if (!b) return;
        const reason = await Ipd.reason('Cancel this test?', 'Reason (only a test whose sample is not collected can be cancelled)'); if (!reason) return;
        const r = await Ipd.post(P.base + 'CancelItem?itemId=' + b.dataset.id, { reason });
        if (!r.success) return Ipd.error(r.error);
        Ipd.toast('Test cancelled: removed from the IP bill'); loadRows();
        if (window.IpdBillRefresh) window.IpdBillRefresh();
    });
    document.querySelectorAll('.ipd-lab-cancelled').forEach(c => c.addEventListener('change', () => { document.querySelectorAll('.ipd-lab-cancelled').forEach(o => o.checked = c.checked); loadRows(); }));

    Ipd.onShow(['tab-lab', 'tab-radiology'], () => { document.querySelectorAll('.ipd-lab-form').forEach(initForm); loadRows(); });   // on first open
})();
