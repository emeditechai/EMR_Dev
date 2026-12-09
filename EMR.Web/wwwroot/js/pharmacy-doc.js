// Pharmacy > Purchase document form (indent / order / GRN / return) - SQLScripts/2344.
// Builds the line grid, the item / batch picker and the totals; on save the whole document goes to the server as JSON.
// Amounts here are a preview only: the server works them out again.
(function () {
    'use strict';
    const esc = v => String(v ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]);
    const num = v => { const n = parseFloat(v); return isFinite(n) ? n : 0; };
    const r2 = v => Math.round((v + Number.EPSILON) * 100) / 100;
    const money = v => r2(v).toLocaleString((window.emrCurrency?.culture ?? 'en-IN'), { minimumFractionDigits: (window.emrCurrency?.decimals ?? 2), maximumFractionDigits: (window.emrCurrency?.decimals ?? 2) });
    const qtyFmt = v => (Math.round(v * 1000) / 1000).toLocaleString('en-IN');
    const monthVal = d => d ? String(d).substring(0, 7) : '';
    const fmtMonth = d => d ? new Date(d).toLocaleDateString('en-GB', { month: 'short', year: 'numeric' }) : '';
    // expiry is typed as MM/YY (pharmacy bills print it so): "627" or "0627" -> 06/27; stored as yyyy-mm-01 (the server sets month end)
    const mmYY = d => d ? String(d).substring(5, 7) + '/' + String(d).substring(2, 4) : '';
    function expTyped(raw) {
        let dg = String(raw || '').replace(/\D/g, '');
        if (dg.length && +dg[0] > 1) dg = '0' + dg;            // 6 -> 06
        dg = dg.slice(0, 4);
        const text = dg.length > 2 ? dg.slice(0, 2) + '/' + dg.slice(2) : dg;
        const mm = +dg.slice(0, 2), ok = dg.length === 4 && mm >= 1 && mm <= 12;
        return { text, value: ok ? `20${dg.slice(2)}-${dg.slice(0, 2)}-01` : null, bad: (dg.length >= 2 && (mm < 1 || mm > 12)) || (dg.length === 4 && !ok) };
    }
    function expStep(d, by) {
        const t = new Date(d || new Date().toISOString().substring(0, 8) + '01'); t.setDate(1); t.setMonth(t.getMonth() + by);
        return `${t.getFullYear()}-${String(t.getMonth() + 1).padStart(2, '0')}-01`;
    }
    const pascal = o => { const r = {}; for (const k in o) r[k.charAt(0).toUpperCase() + k.slice(1)] = o[k]; return r; };

    const COLS = {
        indent: ['item', 'stock', 'reorder', 'qty', 'remarks'],
        po: ['item', 'stock', 'qty', 'free', 'rate', 'disc', 'gst', 'taxable', 'total'],
        grn: ['item', 'batch', 'expiry', 'mrp', 'qty', 'free', 'rate', 'disc', 'gst', 'taxable', 'total'],
        return: ['batchitem', 'expiry', 'mrp', 'stock', 'rqty', 'urate', 'gst', 'taxable', 'total']
    };
    const HEAD = {
        item: ['Item', ''], batchitem: ['Item / batch', ''], stock: ['Stock', 'text-end'], reorder: ['Reorder', 'text-end'], qty: ['Qty (packs)', 'text-end'],
        rqty: ['Return qty', 'text-end'], free: ['Free', 'text-end'], rate: ['Rate / pack', 'text-end'], urate: ['Rate / unit', 'text-end'], disc: ['Disc %', 'text-end'],
        gst: ['GST %', 'text-end'], taxable: ['Taxable', 'text-end'], total: ['Amount', 'text-end'], batch: ['Batch no.', ''], expiry: ['Expiry', ''],
        mrp: ['MRP / pack', 'text-end'], remarks: ['Remarks', '']
    };

    window.PhDocForm = function (cfg) {
        const kind = cfg.kind, editable = cfg.editable, doc = cfg.doc;
        const lines = (doc.Lines || []).map(l => Object.assign({}, l));
        const grnLike = kind === 'grn' || !!cfg.direct;   // stock comes in on this document
        const cols = kind === 'po' && cfg.direct ? COLS.grn : COLS[kind];
        const table = document.getElementById('phLines');
        const $ = id => document.getElementById(id);
        const inter = () => $('IsInterState') ? $('IsInterState').checked : false;
        const minExpiry = new Date(); minExpiry.setDate(minExpiry.getDate() + (cfg.minShelfDays || 0));

        table.querySelector('thead').innerHTML = '<tr><th style="width:40px">#</th>' + cols.map(c => `<th class="${HEAD[c][1]}">${HEAD[c][0]}</th>`).join('') + (editable ? '<th style="width:40px"></th>' : '') + '</tr>';
        const tbody = table.querySelector('tbody');

        function packs(l) { return l.ConversionQty > 1 ? ` <span class="text-muted small">(${qtyFmt(num(l.Stock) / l.ConversionQty)} ${esc(l.PurchaseUom)})</span>` : ''; }
        function price(l) {
            if (kind === 'indent') return;
            const q = num(l.Qty), rate = num(l.Rate), disc = kind === 'return' ? 0 : num(l.DiscPercent);
            l.TaxableAmount = r2(q * rate * (1 - disc / 100));
            l.GstAmount = r2(l.TaxableAmount * num(l.GstPercent) / 100);
        }
        function rowWarn(l) {
            const w = [];
            if (grnLike) {
                if (l.ExpiryDate && new Date(l.ExpiryDate) < minExpiry) w.push(`Short expiry: less than ${cfg.minShelfDays} days`);
                const cost = num(l.Rate) * (1 - num(l.DiscPercent) / 100) * (1 + num(l.GstPercent) / 100);
                if (num(l.Mrp) > 0 && cost > num(l.Mrp)) w.push(`Cost with GST ${(window.emrMoney ?? (v => '\u20B9' + Number(v).toFixed(2)))(cost)} is above MRP`);
                if (l.PoDtlId && num(l.Qty) > num(l.PendingQty)) w.push(`More than pending on order (${qtyFmt(num(l.PendingQty))})`);
                if (num(l.LastMrp) > 0 && num(l.Mrp) > 0 && num(l.Mrp) !== num(l.LastMrp)) w.push(`MRP changed from last purchase (${(window.emrMoneyText ?? (v => '\u20B9' + v))(money(num(l.LastMrp)))})`);
            }
            if (kind === 'return' && num(l.Qty) > num(l.Stock)) w.push('More than stock');
            return w;
        }
        const inp = (i, f, v, attrs = '', cls = 'text-end') => `<input class="form-control num ${cls}" data-i="${i}" data-f="${f}" value="${esc(v)}" ${attrs}>`;
        const n = (i, f, v, step = '0.01', w = 80) => editable ? inp(i, f, v === 0 || v ? v : '', `type="number" min="0" step="${step}" style="width:${w}px;margin-left:auto"`) : qtyFmt(num(v));

        function cell(c, l, i) {
            switch (c) {
                case 'item':
                    return `<div class="it-nm">${l.FormShort ? `<span class="ph-form-tag">${esc(l.FormShort)}</span>` : ''}${esc(l.ItemName)}</div>
                            <div class="it-sub">${esc(l.ItemCode || '')} · 1 ${esc(l.PurchaseUom)} = ${l.ConversionQty} ${esc(l.SaleUom)}${l.PoDtlId ? ` · <span class="text-primary">pending on PO ${qtyFmt(num(l.PendingQty))}</span>` : ''}
                            ${cfg.urls.rateHistory && (kind === 'po' || kind === 'grn') ? `<button type="button" class="btn btn-link btn-sm p-0 ms-1 align-baseline" data-hist="${l.ItemId}" data-name="${esc(l.ItemName)}" title="Purchase rate history"><i class="bi bi-clock-history"></i> rates</button>` : ''}</div>`;
                case 'batchitem':
                    return `<div class="it-nm">${l.FormShort ? `<span class="ph-form-tag">${esc(l.FormShort)}</span>` : ''}${esc(l.ItemName)}</div><div class="it-sub">Batch <b>${esc(l.BatchNo)}</b></div>`;
                case 'stock': return `<span class="text-nowrap">${qtyFmt(num(l.Stock))} ${esc(l.SaleUom || '')}${kind === 'return' ? '' : packs(l)}</span>`;
                case 'reorder': return `<span class="text-muted">${qtyFmt(num(l.ReorderLevel))}</span>`;
                case 'qty': return n(i, 'Qty', l.Qty);
                case 'rqty': return editable ? `<div class="input-group input-group-sm justify-content-end">${inp(i, 'Qty', l.Qty || '', `type="number" min="0" step="1" max="${num(l.Stock)}" style="max-width:80px"`)}<span class="input-group-text">${esc(l.SaleUom || '')}</span></div>` : `${qtyFmt(num(l.Qty))} ${esc(l.SaleUom || '')}`;
                case 'free': return n(i, 'FreeQty', l.FreeQty, '1', 64) + (l._scheme && num(l.FreeQty) > 0 ? `<div class="small text-success text-end" title="Supplier scheme">${esc(l._scheme)}</div>` : '');
                case 'rate': return n(i, 'Rate', l.Rate, '0.0001', 92);
                case 'urate': return money(num(l.Rate));
                case 'disc': return n(i, 'DiscPercent', l.DiscPercent, '0.01', 64);
                case 'gst':
                    if (!editable || kind === 'return') return `${num(l.GstPercent)}%`;
                    return `<select class="form-select" data-i="${i}" data-f="GstPercent" style="width:68px;margin-left:auto">${[0, 5, 12, 18, 28].map(g => `<option value="${g}" ${num(l.GstPercent) === g ? 'selected' : ''}>${g}%</option>`).join('')}</select>`;
                case 'taxable': return money(num(l.TaxableAmount));
                case 'total': {
                    let m = '';
                    if (grnLike && num(l.Mrp) > 0 && num(l.Qty) > 0) {   // margin on MRP, both before GST, free goods spread
                        const landed = num(l.TaxableAmount) / (num(l.Qty) + num(l.FreeQty)), mrpEx = num(l.Mrp) / (1 + num(l.GstPercent) / 100);
                        const pct = (mrpEx - landed) / mrpEx * 100;
                        m = `<div class="small ${pct < 10 ? 'text-danger' : 'text-success'}" title="Landed cost ${(window.emrMoney ?? (v => '\u20B9' + Number(v).toFixed(2)))(landed)} / pack before GST">Margin ${pct.toFixed(1)}%</div>`;
                    }
                    return `<b>${money(num(l.TaxableAmount) + num(l.GstAmount))}</b>${m}`;
                }
                case 'batch': return editable ? inp(i, 'BatchNo', l.BatchNo || '', 'maxlength="30" style="width:104px" placeholder="Batch"', 'text-uppercase') : `<span class="font-monospace">${esc(l.BatchNo)}</span>`;
                case 'expiry':
                    if (grnLike && editable) return inp(i, 'ExpiryDate', mmYY(l.ExpiryDate), 'maxlength="5" inputmode="numeric" placeholder="MM/YY" autocomplete="off" title="Expiry month: type 0627 or 627 for 06/27; ↑ ↓ change the month" style="width:70px"', 'text-center exp');
                    return fmtMonth(l.ExpiryDate);
                case 'mrp': return grnLike ? n(i, 'Mrp', l.Mrp, '0.01', 86) : money(num(l.Mrp));
                case 'remarks': return editable ? inp(i, 'Remarks', l.Remarks || '', 'maxlength="200"', '') : esc(l.Remarks || '');
            }
            return '';
        }

        function render() {
            tbody.innerHTML = lines.map((l, i) => {
                price(l);
                const w = rowWarn(l);
                return `<tr class="${w.length ? 'warn' : ''}" title="${esc(w.join('; '))}"><td class="text-muted small">${i + 1}${w.length ? ' <i class="bi bi-exclamation-triangle-fill text-warning"></i>' : ''}</td>`
                    + cols.map(c => `<td class="${HEAD[c][1]}">${cell(c, l, i)}</td>`).join('')
                    + (editable ? `<td><button type="button" class="del" data-del="${i}" title="Remove line"><i class="bi bi-x-circle-fill"></i></button></td>` : '') + '</tr>';
            }).join('') + (editable ? `<tr class="newrow"><td class="text-muted small">${lines.length + 1}</td><td colspan="${cols.length + 1}"><div class="phd-pick">
                <i class="bi ${kind === 'return' ? 'bi-upc-scan' : 'bi-plus-lg'}"></i>
                <input id="phPick" class="form-control" placeholder="${kind === 'return' ? 'Add batch: type item, batch or scan barcode (F2)' : 'Add item: type brand, generic or scan barcode (F2)'}" autocomplete="off">
                <div id="phPickList" class="list-group shadow d-none" style="position:fixed;z-index:1080;overflow-y:auto"></div></div></td></tr>` : '');
            totals();
            if (editable) bindPicker();
            aiMark();
        }

        // Bill amount follows the net total until the user types their own (clearing it goes back to automatic)
        const billBox = $('InvoiceAmount');
        let billAuto = !!billBox && (!num(billBox.value) || num(billBox.value) === num(doc.NetAmount));
        if (billBox && editable) billBox.addEventListener('input', () => { billAuto = billBox.value.trim() === ''; totals(); });

        function totals() {
            let taxable = 0, gst = 0;
            lines.forEach(l => { taxable += num(l.TaxableAmount); gst += num(l.GstAmount); });
            const other = $('OtherCharges') ? num($('OtherCharges').value) : 0;
            const exact = taxable + gst + other, net = kind === 'po' && !cfg.direct ? r2(exact) : Math.round(exact);
            const set = (id, v) => { if ($(id)) $(id).textContent = v; };
            set('tTaxable', money(taxable));
            set('tCgst', inter() ? '—' : money(r2(gst / 2)));
            set('tSgst', inter() ? '—' : money(gst - r2(gst / 2)));
            set('tIgst', inter() ? money(gst) : '—');
            set('tRound', money(net - exact));
            set('tNet', '' + (window.emrCurrency?.symbol ?? '\u20B9') + ' ' + money(net));
            set('tLines', `${lines.length} item(s)`);
            if (billBox && billAuto && editable) billBox.value = lines.length ? net.toFixed(2) : '';
            if ($('InvoiceAmount') && $('tDiff')) {
                const diff = r2(num($('InvoiceAmount').value) - net);
                $('tDiff').innerHTML = Math.abs(diff) <= 1 ? '<span class="text-success"><i class="bi bi-check-circle-fill me-1"></i>Matches the supplier bill</span>'
                    : `<span class="text-danger"><i class="bi bi-x-circle-fill me-1"></i>Differs from the bill by ${(window.emrMoneyText ?? (v => '\u20B9' + v))(money(diff))}</span>`;
            }
        }

        // ── edits ──
        tbody.addEventListener('input', e => {
            const t = e.target; if (!t.dataset.f) return;
            const l = lines[t.dataset.i];
            if (l._ai) { l._ai.conf[t.dataset.f] = 1; t.classList.remove('ai-low'); }   // checked by the user
            if (t.dataset.f === 'ExpiryDate') {
                const x = expTyped(t.value);
                t.value = x.text; l.ExpiryDate = x.value; t.classList.toggle('bad', x.bad);
            }
            else l[t.dataset.f] = t.dataset.f === 'BatchNo' ? t.value.toUpperCase() : t.dataset.f === 'Remarks' ? t.value : num(t.value);
            price(l);
            const tr = t.closest('tr'), w = rowWarn(l);
            tr.classList.toggle('warn', w.length > 0); tr.title = w.join('; ');
            const ti = cols.indexOf('taxable'), to = cols.indexOf('total');
            if (ti >= 0) tr.children[ti + 1].innerHTML = cell('taxable', l, t.dataset.i);
            if (to >= 0) tr.children[to + 1].innerHTML = cell('total', l, t.dataset.i);
            totals();
        });
        // supplier scheme (SQLScripts/2403): a running "buy X get Y free" fills the free quantity when the quantity changes,
        // unless the free quantity was typed by hand on that line
        const schemeTimers = {};
        if (editable && cfg.urls.schemeFree && (kind === 'po' || kind === 'grn')) tbody.addEventListener('input', e => {
            const t = e.target; if (!t.dataset.f) return;
            const i = t.dataset.i, l = lines[i];
            if (t.dataset.f === 'FreeQty') { l._freeManual = true; return; }
            if (t.dataset.f !== 'Qty' || l._freeManual) return;
            clearTimeout(schemeTimers[i]);
            schemeTimers[i] = setTimeout(async () => {
                const sup = $('SupplierId') ? $('SupplierId').value : '';
                if (!sup || !l.ItemId || !(num(l.Qty) > 0)) return;
                const f = await fetch(cfg.urls.schemeFree + '?' + new URLSearchParams({ supplierId: sup, itemId: l.ItemId, qty: num(l.Qty) })).then(r => r.json()).catch(() => null);
                if (!f || !f.autoApply || l._freeManual || num(l.FreeQty) === num(f.freeQty)) return;
                l.FreeQty = num(f.freeQty); l._scheme = f.schemeText; price(l); render();
            }, 400);
        });
        tbody.addEventListener('change', e => { if (e.target.dataset.f === 'GstPercent') { lines[e.target.dataset.i].GstPercent = num(e.target.value); render(); } });
        tbody.addEventListener('click', e => { const b = e.target.closest('[data-del]'); if (b) { lines.splice(+b.dataset.del, 1); render(); focusPicker(); } });
        tbody.addEventListener('click', async e => {
            const h = e.target.closest('[data-hist]'); if (!h) return;
            const rows = await fetch(cfg.urls.rateHistory + '?itemId=' + h.dataset.hist).then(r => r.json()).catch(() => []);
            const d = v => new Date(v).toLocaleDateString('en-GB', { day: '2-digit', month: 'short', year: '2-digit' });
            Swal.fire({ title: h.dataset.name, width: 820, html: rows.length
                ? `<table class="table table-sm small text-start mb-0"><thead><tr><th>Date</th><th>Supplier</th><th>Batch</th><th class="text-end">Qty+Free</th><th class="text-end">Rate</th><th class="text-end">Disc</th><th class="text-end">Net rate</th><th class="text-end">MRP</th></tr></thead><tbody>`
                  + rows.map(r => `<tr><td>${d(r.grnDate)}</td><td>${esc(r.supplierName)}</td><td>${esc(r.batchNo)}</td><td class="text-end">${qtyFmt(r.qty)}+${qtyFmt(r.freeQty)}</td><td class="text-end">${money(r.rate)}</td><td class="text-end">${r.discPercent}%</td><td class="text-end fw-bold">${money(r.netRate)}</td><td class="text-end">${money(r.mrp)}</td></tr>`).join('')
                  + '</tbody></table><div class="small text-muted text-start mt-1">Net rate = rate after discount, spread over free goods.</div>'
                : 'No earlier purchase of this item.' });
        });
        tbody.addEventListener('keydown', e => {   // expiry: ↑ / ↓ next / previous month
            const t = e.target;
            if (t.dataset.f !== 'ExpiryDate' || (e.key !== 'ArrowUp' && e.key !== 'ArrowDown')) return;
            e.preventDefault();
            const l = lines[t.dataset.i];
            l.ExpiryDate = expStep(l.ExpiryDate, e.key === 'ArrowUp' ? 1 : -1);
            t.value = mmYY(l.ExpiryDate); t.classList.remove('bad');
            t.dispatchEvent(new Event('input', { bubbles: true }));
        });
        tbody.addEventListener('keydown', e => {   // Enter moves along the row, then to the picker
            if (e.key !== 'Enter' || !e.target.dataset.f) return;
            if (e.target.dataset.f === 'ExpiryDate' && e.target.value && !lines[e.target.dataset.i].ExpiryDate) {
                e.preventDefault(); e.target.classList.add('bad'); e.target.select(); flash('Expiry as MM/YY, for example 06/27.'); return;
            }
            e.preventDefault();
            const ins = [...e.target.closest('tr').querySelectorAll('input,select')];
            const k = ins.indexOf(e.target);
            if (k < ins.length - 1) { ins[k + 1].focus(); ins[k + 1].select && ins[k + 1].select(); } else focusPicker();
        });
        ['IsInterState', 'OtherCharges'].forEach(id => $(id) && $(id).addEventListener('input', totals));
        $('IsInterState') && $('IsInterState').addEventListener('change', totals);

        // ── picker ──
        let scan = null;   // the GS1 pack code being added (bindPicker -> addItem)
        function focusPicker() { const p = $('phPick'); p && p.focus(); }
        function addItem(it) {
            it = pascal(it);
            if (kind === 'return') {
                if (lines.some(l => l.BatchId === it.BatchId)) { flash('This batch is already on the return.'); return; }
                lines.push({ BatchId: it.BatchId, ItemId: it.ItemId, ItemName: it.ItemName, FormShort: it.FormShort, BatchNo: it.BatchNo, ExpiryDate: it.ExpiryDate, Mrp: it.Mrp,
                    Rate: it.RatePerUnit, GstPercent: it.GstPercent, Stock: it.Stock, SaleUom: it.SaleUom, ConversionQty: it.ConversionQty, Qty: null });
            } else {
                if (!grnLike && lines.some(l => l.ItemId === it.ItemId)) { flash('This item is already on the list.'); return; }
                const l = { ItemId: it.ItemId, ItemName: it.ItemName, ItemCode: it.ItemCode, FormShort: it.FormShort, PurchaseUom: it.PurchaseUom, SaleUom: it.SaleUom,
                    ConversionQty: it.ConversionQty, Stock: it.Stock, ReorderLevel: it.ReorderLevel, GstPercent: it.GstPercent, Rate: it.LastRate || 0, Mrp: it.LastMrp || 0, LastMrp: it.LastMrp || 0,
                    Qty: kind === 'indent' ? suggest(it) : null, FreeQty: 0, DiscPercent: 0 };
                if (scan && grnLike) {   // scanned GS1 pack code: batch and expiry come from the pack
                    if (scan.batch) l.BatchNo = scan.batch.slice(0, 30);
                    if (scan.expiry) l.ExpiryDate = scan.expiry.slice(0, 8) + '01';
                    const dup = scan.batch && lines.find(x => x.ItemId === l.ItemId && (x.BatchNo || '').toUpperCase() === scan.batch);
                    scan = null;
                    if (dup) { dup.Qty = num(dup.Qty) + 1; price(dup); render(); flash(`${l.ItemName} batch ${dup.BatchNo}: ${dup.Qty}`); return; }
                }
                scan = null;
                lines.push(l);
            }
            render();
            const tr = tbody.querySelectorAll('tr')[lines.length - 1];
            const first = tr && tr.querySelector('input,select'); first && (first.focus(), first.select && first.select());
        }
        function suggest(it) {
            const have = num(it.Stock) / Math.max(1, it.ConversionQty) + num(it.PendingPoQty);
            const target = num(it.MaxQty) > 0 ? num(it.MaxQty) : num(it.ReorderLevel) * 2;
            return Math.max(1, Math.ceil(target - have));
        }
        function flash(msg) { if (window.Swal) Swal.fire({ toast: true, position: 'top-end', icon: 'info', title: msg, timer: 2200, showConfirmButton: false }); }
        let timer, results = [], active = -1;
        function bindPicker() {
            const p = $('phPick'), list = $('phPickList');
            if (!p) return;
            // GS1 DataMatrix (SQLScripts/2404): GTIN finds the item; batch and expiry are filled from the pack code
            const gs1 = q => cfg.gs1 && window.PhGs1 ? PhGs1.parse(q) : null;
            p.addEventListener('input', () => {
                clearTimeout(timer);
                const q = p.value.trim();
                if (q.length < 2) { list.classList.add('d-none'); return; }
                timer = setTimeout(async () => {
                    const g = gs1(q); scan = g;
                    const key = g ? (kind === 'return' ? (g.batch || g.gtin) : g.gtin) : q;
                    const sup = $('SupplierId') ? $('SupplierId').value : '';
                    const url = (kind === 'return' ? cfg.urls.batchSearch + '?supplierId=' + encodeURIComponent(sup) + '&storeId=' + encodeURIComponent($('StoreId') ? $('StoreId').value : '') + '&q=' : cfg.urls.itemSearch + '?q=') + encodeURIComponent(key);
                    results = await fetch(url).then(r => r.ok ? r.json() : []).catch(() => []);
                    active = results.length ? 0 : -1;
                    draw();
                    if (g && !results.length) flash(`No item has the GTIN ${g.gtin}: add it to the item's Barcode in Item Master.`);
                    if (results.length === 1 && (g || /^\d{8,14}$/.test(q))) { addItem(results[0]); p.value = ''; }   // scanned barcode / pack code
                }, 250);
            });
            p.addEventListener('keydown', e => {
                if (list.classList.contains('d-none')) return;
                if (e.key === 'ArrowDown') { e.preventDefault(); active = Math.min(results.length - 1, active + 1); draw(); }
                else if (e.key === 'ArrowUp') { e.preventDefault(); active = Math.max(0, active - 1); draw(); }
                else if (e.key === 'Enter') { e.preventDefault(); if (results[active]) addItem(results[active]); }
                else if (e.key === 'Escape') list.classList.add('d-none');
            });
            list.addEventListener('mousedown', e => { const a = e.target.closest('[data-k]'); if (a) { e.preventDefault(); addItem(results[a.dataset.k]); } });
            p.addEventListener('blur', () => setTimeout(() => list.classList.add('d-none'), 150));
            // the list floats above the page (fixed, under the box - or above it when there is no room), so the table's
            // scroll area never clips it
            function place() {
                if (list.classList.contains('d-none')) return;
                const r = p.getBoundingClientRect(), below = window.innerHeight - r.bottom - 8, above = r.top - 8;
                const up = below < 260 && above > below, room = Math.max(160, Math.min(420, up ? above : below));
                list.style.left = r.left + 'px'; list.style.width = r.width + 'px'; list.style.maxHeight = room + 'px';
                if (up) { list.style.top = ''; list.style.bottom = (window.innerHeight - r.top + 2) + 'px'; }
                else { list.style.bottom = ''; list.style.top = (r.bottom + 2) + 'px'; }
            }
            window.addEventListener('scroll', place, true);
            window.addEventListener('resize', place);
            function draw() {
                if (!results.length) {
                    list.innerHTML = '<div class="list-group-item small text-muted">Nothing found.' + (cfg.urls.newItem && kind !== 'return'
                        ? ` <a href="${cfg.urls.newItem}" target="_blank" class="ms-1"><i class="bi bi-plus-circle"></i> Create a new item</a> (then search again)` : '') + '</div>';
                    list.classList.remove('d-none'); place(); return;
                }
                list.innerHTML = results.map((r, k) => kind === 'return'
                    ? `<a href="#" class="list-group-item list-group-item-action py-1 ${k === active ? 'active' : ''}" data-k="${k}"><div class="d-flex justify-content-between"><span class="fw-semibold">${r.formShort ? esc(r.formShort) + ' ' : ''}${esc(r.itemName)}</span><span class="small">Stock ${qtyFmt(r.stock)} ${esc(r.saleUom)}</span></div>
                       <div class="small ${k === active ? '' : 'text-muted'}">Batch ${esc(r.batchNo)} · Exp ${fmtMonth(r.expiryDate)} · MRP ${(window.emrMoneyText ?? (v => '\u20B9' + v))(money(r.mrp))} · ${esc(r.supplierName || '')}</div></a>`
                    : `<a href="#" class="list-group-item list-group-item-action py-1 ${k === active ? 'active' : ''}" data-k="${k}"><div class="d-flex justify-content-between"><span class="fw-semibold">${r.formShort ? esc(r.formShort) + ' ' : ''}${esc(r.itemName)} <span class="badge sch sch-${esc(r.scheduleCode)}">${esc(r.scheduleCode)}</span></span><span class="small">Stock ${qtyFmt(r.stock)} ${esc(r.saleUom)}</span></div>
                       <div class="small ${k === active ? '' : 'text-muted'}">${esc(r.genericName || '')} · ${esc(r.manufacturerName || '')} · 1 ${esc(r.purchaseUom)} = ${r.conversionQty} ${esc(r.saleUom)}${r.lastRate ? ` · last rate ${(window.emrMoneyText ?? (v => '\u20B9' + v))(money(r.lastRate))} (${esc(r.lastSupplier || '')})` : ''}</div></a>`).join('');
                list.classList.remove('d-none'); place();
                const a = list.querySelector('.active'); a && a.scrollIntoView({ block: 'nearest' });
            }
        }
        document.addEventListener('keydown', e => { if (e.key === 'F2' && editable) { e.preventDefault(); focusPicker(); } });

        // ── header helpers ──
        async function supplierChanged() {
            const id = $('SupplierId') && $('SupplierId').value;
            if (!id) return;
            const s = await fetch(cfg.urls.supplierInfo + '?id=' + id).then(r => r.json()).catch(() => null);
            if (!s) return;
            if ($('IsInterState')) { $('IsInterState').checked = !!s.isInterState; totals(); }
            if ($('supWarn')) $('supWarn').innerHTML = s.warning ? `<i class="bi bi-exclamation-triangle-fill text-warning me-1"></i>${esc(s.warning)}` : (s.creditDays ? `Credit ${s.creditDays} days${s.gstin ? ' · GSTIN ' + esc(s.gstin) : ''}` : '');
            if (kind === 'grn' && $('RefId')) {
                const pos = await fetch(cfg.urls.openPos + '?supplierId=' + id).then(r => r.json()).catch(() => []);
                $('RefId').innerHTML = '<option value="">— direct purchase (no PO) —</option>' + pos.map(p => `<option value="${p.value}">${esc(p.text)}</option>`).join('');
            }
        }
        if (editable && $('SupplierId')) {
            if (window.TomSelect && !$('SupplierId').tomselect) new TomSelect($('SupplierId'), { maxOptions: 500, onChange: supplierChanged });
            else $('SupplierId').addEventListener('change', supplierChanged);
        }
        if (editable && kind === 'grn' && $('RefId')) $('RefId').addEventListener('change', async () => {
            const po = $('RefId').value;
            if (!po) { lines.filter(l => l.PoDtlId).forEach(l => l.PoDtlId = null); render(); return; }
            if (lines.length && !confirm('Replace the lines with the items pending on this order?')) return;
            const got = await fetch(cfg.urls.poLines + '?poId=' + po).then(r => r.json()).catch(() => []);
            lines.length = 0; got.map(pascal).forEach(l => lines.push(l)); render();
        });
        const reorder = $('btnReorder');
        reorder && reorder.addEventListener('click', async () => {
            const got = await fetch(cfg.urls.reorder).then(r => r.json()).catch(() => []);
            let added = 0;
            got.forEach(it => { if (!lines.some(l => l.ItemId === it.itemId)) { const p = pascal(it); lines.push({ ItemId: p.ItemId, ItemName: p.ItemName, ItemCode: p.ItemCode, FormShort: p.FormShort, PurchaseUom: p.PurchaseUom, SaleUom: p.SaleUom, ConversionQty: p.ConversionQty, Stock: p.Stock, ReorderLevel: p.ReorderLevel, Qty: suggest(it) }); added++; } });
            render();
            flash(added ? `${added} item(s) at or below reorder level added.` : 'No other item is at or below its reorder level.');
        });

        // ── lines from Excel / CSV. GRN / direct PO: the distributor's bill (batch, expiry, MRP); plain PO: items, qty and rates.
        //    Columns are found by their heading, so either template works; without known headings the template's order is used ──
        const COLS_IMPORT = grnLike
            ? ['Item Code / Barcode / Name', 'Batch', 'Expiry (MM/YYYY)', 'MRP', 'Qty', 'Free', 'Rate', 'Disc %', 'GST %']
            : ['Item Code / Barcode / Name', 'Qty', 'Free', 'Rate', 'Disc %', 'GST %'];
        const COL_KEYS = grnLike ? ['item', 'batch', 'expiry', 'mrp', 'qty', 'free', 'rate', 'disc', 'gst'] : ['item', 'qty', 'free', 'rate', 'disc', 'gst'];
        const headKey = h => {
            const s = String(h ?? '').toLowerCase().replace(/[^a-z%]/g, '');
            if (!s) return null;
            if (/^(item|itemcode|code|barcode|name|product|itemname|itemcodebarcodename)/.test(s)) return 'item';
            if (s.startsWith('batch')) return 'batch';
            if (s.startsWith('exp')) return 'expiry';
            if (s.startsWith('mrp')) return 'mrp';
            if (s.startsWith('free')) return 'free';
            if (s.startsWith('qty') || s.startsWith('quantity')) return 'qty';
            if (s.startsWith('rate') || s.startsWith('price')) return 'rate';
            if (s.startsWith('disc')) return 'disc';
            if (s.startsWith('gst') || s.startsWith('tax')) return 'gst';
            return null;
        };
        const tpl = $('btnTemplate');
        tpl && tpl.addEventListener('click', () => {
            const sample = grnLike ? ['PH00001', 'DL2401', '06/2027', 32.5, 10, 1, 21.5, 0, 5] : ['PH00001', 10, 1, 21.5, 0, 5];
            const ws = XLSX.utils.aoa_to_sheet([COLS_IMPORT, sample]);
            const wb = XLSX.utils.book_new(); XLSX.utils.book_append_sheet(wb, ws, grnLike ? 'GRN lines' : 'PO lines');
            XLSX.writeFile(wb, grnLike ? 'GRN_import_template.xlsx' : 'PO_import_template.xlsx');
        });
        const imp = $('importFile');
        imp && imp.addEventListener('change', async () => {
            const file = imp.files[0]; if (!file) return;
            const wb = XLSX.read(await file.arrayBuffer(), { type: 'array', cellDates: true });
            const all = XLSX.utils.sheet_to_json(wb.Sheets[wb.SheetNames[0]], { header: 1, raw: true });
            // column positions from the heading row (else the template's order)
            const head = (all[0] || []).map(headKey), at = {};
            head.forEach((k, i) => { if (k && at[k] === undefined) at[k] = i; });
            if (at.item === undefined) COL_KEYS.forEach((k, i) => at[k] = i);
            const cell = (r, k) => at[k] === undefined ? undefined : r[at[k]];
            const rows = all.slice(1).filter(r => r && r.length && cell(r, 'item') !== undefined && String(cell(r, 'item')).trim() !== '');
            const missed = []; let added = 0, merged = 0;
            for (const r of rows) {
                const key = String(cell(r, 'item')).trim();
                const found = await fetch(cfg.urls.itemSearch + '?q=' + encodeURIComponent(key)).then(x => x.json()).catch(() => []);
                const it = found.find(f => [f.itemCode, f.itemName].some(v => String(v || '').toLowerCase() === key.toLowerCase())) || (found.length === 1 ? found[0] : null);
                if (!it) { missed.push(key); continue; }
                const p = pascal(it);
                const gst = cell(r, 'gst'), rate = num(cell(r, 'rate'));
                const line = { ItemId: p.ItemId, ItemName: p.ItemName, ItemCode: p.ItemCode, FormShort: p.FormShort, PurchaseUom: p.PurchaseUom, SaleUom: p.SaleUom, ConversionQty: p.ConversionQty,
                    Stock: p.Stock, ReorderLevel: p.ReorderLevel, LastMrp: p.LastMrp || 0, Qty: num(cell(r, 'qty')), FreeQty: num(cell(r, 'free')),
                    Rate: rate || num(p.LastRate), DiscPercent: num(cell(r, 'disc')), GstPercent: gst === undefined || gst === '' ? p.GstPercent : num(gst) };
                if (grnLike) {
                    let exp = cell(r, 'expiry');
                    if (exp instanceof Date) exp = exp.toISOString().substring(0, 7) + '-01';
                    else { const m = String(exp || '').match(/^(\d{1,2})[\/\-](\d{2,4})$/); exp = m ? `${m[2].length === 2 ? '20' + m[2] : m[2]}-${m[1].padStart(2, '0')}-01` : null; }
                    line.BatchNo = String(cell(r, 'batch') || '').toUpperCase(); line.ExpiryDate = exp; line.Mrp = num(cell(r, 'mrp'));
                    lines.push(line);
                } else {
                    // a plain order has one line per item: the same item again adds to its quantity
                    const same = lines.find(l => l.ItemId === line.ItemId);
                    if (same) { same.Qty = num(same.Qty) + line.Qty; same.FreeQty = num(same.FreeQty) + line.FreeQty; merged++; }
                    else lines.push(line);
                }
                added++;
            }
            imp.value = '';
            render();
            const note = grnLike ? 'Check batch, expiry and rates before saving.' : 'Check quantities and rates before saving' + (merged ? ` (${merged} repeated item(s) added to the existing line).` : '.');
            Swal.fire({ icon: missed.length ? 'warning' : 'success', title: `${added} line(s) imported`,
                html: (missed.length ? `Not found in the Item Master (add them by hand):<br><b>${missed.map(esc).join(', ')}</b><br>` : '') + note });
        });

        // ── "Read bill": the supplier's bill (PDF / photo) read on the server; every value lands in the form for the user to check ──
        const AI_LOW = 0.75;
        const FIELD = { BatchNo: 'batchNo', ExpiryDate: 'expiryDate', Mrp: 'mrp', Qty: 'qty', FreeQty: 'freeQty', Rate: 'rate', DiscPercent: 'discPercent', GstPercent: 'gstPercent' };
        const aiPanel = $('aiPanel');
        let aiRead = null, aiUnmatched = [], aiFileUrl = null, aiOpenStep = null;
        const fv = f => f && f.value !== null && f.value !== undefined ? f.value : null;
        const token = () => (document.querySelector('input[name="__RequestVerificationToken"]') || {}).value || '';

        function aiMark() {
            lines.forEach((l, i) => {
                if (!l._ai) return;
                const tr = tbody.querySelectorAll('tr')[i]; if (!tr) return;
                Object.keys(FIELD).forEach(f => { const el = tr.querySelector(`[data-f="${f}"]`); if (el && (l._ai.conf[f] ?? 1) < AI_LOW) { el.classList.add('ai-low'); el.title = 'Read from the bill: please check'; } });
                const first = tr.children[0];
                if (first && !first.querySelector('.ai-tag')) {
                    const weak = l._ai.match < AI_LOW;
                    first.insertAdjacentHTML('beforeend', `<span class="ai-tag ${weak ? 'weak' : ''}" title="Bill: ${esc(l._ai.text)}\nMatched ${Math.round(l._ai.match * 100)}% (${esc(l._ai.by)})${l._ai.alts ? '\nOr: ' + esc(l._ai.alts) : ''}${l._ai.notes ? '\n' + esc(l._ai.notes) : ''}"><i class="bi bi-magic"></i>${weak ? ' check item' : ''}</span>`);
                }
            });
        }

        function fillHeader(r) {
            const setVal = (id, v, conf) => {
                const el = $(id); if (!el || v === null || v === undefined || v === '') return;
                el.value = v; el.dispatchEvent(new Event('input', { bubbles: true }));
                el.classList.toggle('ai-low', conf < AI_LOW); if (conf < AI_LOW) el.title = 'Read from the bill: please check';
            };
            const sup = fv(r.supplierId), sel = $('SupplierId');
            if (sup && sel) {
                if (sel.tomselect) sel.tomselect.setValue(String(sup)); else { sel.value = String(sup); sel.dispatchEvent(new Event('change')); }
                (sel.tomselect ? sel.tomselect.wrapper : sel).classList.toggle('ai-low', r.supplierId.confidence < AI_LOW);
            }
            setVal('InvoiceNo', fv(r.invoiceNo), r.invoiceNo.confidence);
            if (fv(r.invoiceDate)) setVal('InvoiceDate', String(fv(r.invoiceDate)).substring(0, 10), r.invoiceDate.confidence);
            if (fv(r.otherCharges) !== null) setVal('OtherCharges', num(fv(r.otherCharges)).toFixed(2), r.otherCharges.confidence);
            if (fv(r.invoiceAmount) !== null && billBox) { billAuto = false; setVal('InvoiceAmount', num(fv(r.invoiceAmount)).toFixed(2), r.invoiceAmount.confidence); }
            if (fv(r.isInterState) !== null && $('IsInterState') && $('IsInterState').type === 'checkbox') { $('IsInterState').checked = !!fv(r.isInterState); $('IsInterState').dispatchEvent(new Event('change')); }
        }

        function lineFrom(bl, it) {
            const p = pascal(it), conf = {};
            Object.entries(FIELD).forEach(([f, k]) => conf[f] = bl[k] ? bl[k].confidence : 0);
            const l = { ItemId: p.ItemId, ItemName: p.ItemName, ItemCode: p.ItemCode, FormShort: p.FormShort, PurchaseUom: p.PurchaseUom, SaleUom: p.SaleUom,
                ConversionQty: p.ConversionQty, Stock: p.Stock, ReorderLevel: p.ReorderLevel, LastMrp: p.LastMrp || 0,
                Qty: num(fv(bl.qty)), FreeQty: num(fv(bl.freeQty)), Rate: num(fv(bl.rate)) || num(p.LastRate), DiscPercent: num(fv(bl.discPercent)),
                GstPercent: fv(bl.gstPercent) !== null ? num(fv(bl.gstPercent)) : num(p.GstPercent),
                _ai: { text: bl.billText, match: bl.matchScore, by: bl.matchedBy, alts: (bl.alternatives || []).map(a => a.itemName).join(', '), conf, notes: (bl.notes || []).join('\n') } };
            // the bill counted pieces and this line was not converted on the server (an item picked by hand): pieces -> packs
            const conv = num(p.ConversionQty);
            if (aiRead && aiRead.qtyInPieces && bl.billQty == null && conv > 1 && l.Qty > 0) {
                l._ai.notes = (l._ai.notes ? l._ai.notes + '\n' : '') + `Bill: ${l.Qty} pieces x ${l.Rate} = ${+(l.Qty / conv).toFixed(3)} pack(s) of ${conv}`;
                l.Qty = +(l.Qty / conv).toFixed(3); l.Rate = +(l.Rate * conv).toFixed(2); l.FreeQty = +(l.FreeQty / conv).toFixed(3);
                if (l.Qty !== Math.round(l.Qty)) conf.Qty = 0;
            }
            if (grnLike) {
                l.BatchNo = fv(bl.batchNo) || ''; l.ExpiryDate = fv(bl.expiryDate) ? String(fv(bl.expiryDate)).substring(0, 7) + '-01' : null;
                l.Mrp = num(fv(bl.mrp)) || num(p.LastMrp);
            }
            if (!fv(bl.rate)) conf.Rate = 0;          // last purchase rate used: check it
            return l;
        }

        function aiRenderPanel() {
            if (!aiPanel || !aiRead) return;
            const r = aiRead, read = r.lines.length, matched = lines.filter(l => l._ai).length;
            const notes = (r.notes || []).filter(n => !/^Supplier GSTIN/.test(n));
            aiPanel.classList.remove('d-none');
            const steps = r.steps || [];
            const icon = { OK: 'bi-check-circle-fill', WARN: 'bi-exclamation-circle-fill', FAIL: 'bi-x-circle-fill', INFO: 'bi-info-circle-fill' };
            aiPanel.innerHTML = `<div class="d-flex flex-wrap align-items-center gap-2">
                    <span class="fw-semibold"><i class="bi bi-magic me-1"></i>Read from the bill</span>
                    <span class="ai-chip">${r.source === 'PDF_TEXT' ? 'PDF text' : 'OCR'} · ${r.pages} page${r.pages === 1 ? '' : 's'}</span>
                    <span class="ai-chip ok">${matched} of ${read} line${read === 1 ? '' : 's'} in the form</span>
                    ${aiUnmatched.length ? `<span class="ai-chip bad">${aiUnmatched.length} left out</span>` : ''}
                    ${r.supplierGstin ? `<span class="ai-chip ${r.gstinConfirmed ? 'ok' : ''}">GSTIN ${esc(r.supplierGstin)}</span>` : ''}
                    ${aiFileUrl ? `<a class="btn btn-sm btn-outline-secondary py-0" href="${aiFileUrl}" target="_blank" rel="noopener"><i class="bi bi-file-earmark-image me-1"></i>View bill</a>` : ''}
                    <span class="small text-muted ms-auto"><span class="ai-low-sample"></span> = please check · values you change are taken as checked</span>
                    <button type="button" class="btn-close btn-sm" id="aiClose" title="Hide"></button></div>
                ${steps.length ? `<div class="ai-steps">${steps.map((st, k) => `<button type="button" class="ai-step ${st.status.toLowerCase()} ${aiOpenStep === k ? 'open' : ''}" data-step="${k}" title="${esc(st.summary)}">
                        <span class="n">${k + 1}</span><i class="bi ${icon[st.status] || icon.INFO}"></i>${esc(st.title)}</button>`).join('<i class="bi bi-chevron-right ai-step-sep"></i>')}</div>
                    ${aiOpenStep !== null && steps[aiOpenStep] ? `<div class="ai-step-detail ${steps[aiOpenStep].status.toLowerCase()}"><div class="fw-semibold">${esc(steps[aiOpenStep].title)}: ${esc(steps[aiOpenStep].summary)}</div>
                        ${(steps[aiOpenStep].details || []).length ? `<ul class="mb-0 ps-3">${steps[aiOpenStep].details.map(d => `<li>${esc(d)}</li>`).join('')}</ul>` : ''}</div>`
                      : '<div class="small text-muted mt-1">Click a step to see what was found and corrected.</div>'}` : (notes.length ? `<div class="small text-muted mt-1">${notes.map(esc).join(' · ')}</div>` : '')}
                <div class="d-flex flex-wrap align-items-center gap-2 mt-2">
                    <button type="button" class="btn btn-sm btn-outline-primary py-0" id="aiReviewMap"><i class="bi bi-arrow-left-right me-1"></i>Review item mapping</button>
                    ${aiUnmatched.length ? `<span class="small text-danger">Left out (no Item Master item): ${aiUnmatched.map(u => esc(u.billText || '?')).join(', ')} - add them to the Item Master, then map them.</span>` : ''}
                </div>`;
            $('aiClose').onclick = () => aiPanel.classList.add('d-none');
        }

        aiPanel && aiPanel.addEventListener('click', e => {
            const st = e.target.closest('[data-step]'); if (st) { const k = +st.dataset.step; aiOpenStep = aiOpenStep === k ? null : k; aiRenderPanel(); return; }
            if (e.target.closest('#aiReviewMap') && aiRead) openMap(aiRead, aiItems, false);
        });

        // ── item mapping popup: every bill line against the Item Master; the user confirms, changes or leaves it out; the
        //    mapping is saved (PhBillItemAlias, per supplier) and the next bill is matched from it first ──
        let aiItems = {}, mapRows = [], mapModal = null;
        function mapEnsure() {
            if (mapModal) return;
            document.body.insertAdjacentHTML('beforeend', `<div class="modal fade" id="aiMapModal" tabindex="-1" aria-hidden="true" data-bs-backdrop="static">
                <div class="modal-dialog modal-xl modal-dialog-scrollable"><div class="modal-content">
                <div class="modal-header py-2"><h6 class="modal-title fw-bold"><i class="bi bi-arrow-left-right me-2 text-primary"></i>Match bill items with the Item Master</h6>
                    <button type="button" class="btn-close" data-bs-dismiss="modal" aria-label="Close"></button></div>
                <div class="modal-body p-0">
                    <div class="px-3 py-2 small text-muted border-bottom">Check each item of the bill against the Item Master item. Change it if it is wrong, pick one where none was found,
                        or tick <b>Not needed</b>. The mapping is saved for this supplier: the next bill is matched from it first.</div>
                    <div class="table-responsive"><table class="table table-sm align-middle mb-0 ai-map">
                        <thead><tr><th>#</th><th>On the bill</th><th></th><th style="width:38%">Item Master item</th><th>Found by</th><th class="text-center">Not needed</th></tr></thead>
                        <tbody id="aiMapRows"></tbody></table></div>
                </div>
                <div class="modal-footer py-2 justify-content-between">
                    <div class="small" id="aiMapCount"></div>
                    <div class="d-flex gap-2"><button type="button" class="btn btn-outline-secondary" data-bs-dismiss="modal">Cancel</button>
                        <button type="button" class="btn btn-primary" id="aiMapSave"><i class="bi bi-check2-circle me-1"></i>Save mapping &amp; fill the lines</button></div>
                </div></div></div></div>`);
            mapModal = new bootstrap.Modal($('aiMapModal'));
            const body = $('aiMapRows');
            let timer;
            body.addEventListener('input', e => {
                const inp = e.target.closest('.map-find'); if (!inp) return;
                clearTimeout(timer);
                timer = setTimeout(async () => {
                    const list = inp.parentElement.querySelector('.map-list');
                    if (inp.value.trim().length < 2) { list.classList.add('d-none'); return; }
                    const found = await fetch(cfg.urls.itemSearch + '?q=' + encodeURIComponent(inp.value.trim())).then(x => x.json()).catch(() => []);
                    list.innerHTML = found.slice(0, 8).map((f, j) => `<a href="#" class="list-group-item list-group-item-action py-1 small" data-j="${j}">${esc(f.itemName)} <span class="text-muted">${esc(f.itemCode)}</span></a>`).join('')
                        || '<div class="list-group-item small text-muted">Nothing found in the Item Master.</div>';
                    list._found = found; list.classList.remove('d-none');
                }, 250);
            });
            body.addEventListener('mousedown', async e => {
                const a = e.target.closest('[data-j]');
                if (a) { e.preventDefault(); const k = +a.closest('tr').dataset.k; mapPick(k, a.closest('.map-list')._found[+a.dataset.j]); return; }
                const sug = e.target.closest('[data-alt]');
                if (sug) {
                    e.preventDefault();
                    const k = +sug.closest('tr').dataset.k, id = +sug.dataset.alt;
                    const found = await fetch(cfg.urls.itemSearch + '?q=' + encodeURIComponent(sug.dataset.name)).then(x => x.json()).catch(() => []);
                    const it = found.find(f => +pascal(f).ItemId === id) || found[0];
                    if (it) mapPick(k, it);
                }
            });
            body.addEventListener('focusout', e => { const inp = e.target.closest('.map-find'); if (inp) setTimeout(() => inp.parentElement.querySelector('.map-list')?.classList.add('d-none'), 200); });
            body.addEventListener('change', e => { const c = e.target.closest('.map-skip'); if (c) { mapRows[+c.closest('tr').dataset.k].skip = c.checked; mapRender(); } });
            body.addEventListener('click', e => { const c = e.target.closest('.map-clear'); if (c) { const r = mapRows[+c.closest('tr').dataset.k]; r.item = null; r.how = 'NONE'; mapRender(); } });
            $('aiMapSave').addEventListener('click', mapSave);
        }
        function mapPick(k, it) { const r = mapRows[k]; r.item = it; r.how = 'USER'; r.skip = false; mapRender(); }
        function mapRender() {
            const how = r => r.skip ? '<span class="badge text-bg-secondary">Not needed</span>'
                : !r.item ? '<span class="badge text-bg-danger">Not in Item Master</span>'
                : r.how === 'USER' ? '<span class="badge text-bg-primary">Chosen by you</span>'
                : r.how === 'LEARNT' ? '<span class="badge text-bg-success">Mapped before</span>'
                : r.how === 'CODE' ? '<span class="badge text-bg-success">By code</span>'
                : r.score >= AI_LOW ? `<span class="badge text-bg-success">Auto ${Math.round(r.score * 100)}%</span>` : `<span class="badge text-bg-warning">Check · ${Math.round(r.score * 100)}%</span>`;
            $('aiMapRows').innerHTML = mapRows.map((r, k) => {
                const bl = r.bl, p = r.item ? pascal(r.item) : null;
                const alts = (bl.alternatives || []).filter(a => !p || a.itemId !== +p.ItemId).slice(0, 3);
                return `<tr data-k="${k}" class="${r.skip ? 'text-muted' : ''}">
                    <td class="small text-muted">${k + 1}</td>
                    <td><div class="fw-semibold">${esc(bl.billText || '(no name read)')}</div>
                        <div class="small text-muted">qty ${num(fv(bl.billQty) ?? fv(bl.qty))}${fv(bl.batchNo) ? ' · batch ' + esc(fv(bl.batchNo)) : ''} · rate ${money(num(fv(bl.billRate) ?? fv(bl.rate)))}</div></td>
                    <td class="text-muted"><i class="bi bi-arrow-right"></i></td>
                    <td>${r.skip ? '<span class="small">Left out of the order</span>' : `
                        ${p ? `<div class="d-flex align-items-center gap-2 mb-1"><span class="fw-semibold">${esc(p.ItemName)}</span><span class="small text-muted">${esc(p.ItemCode || '')}</span>
                            <button type="button" class="btn btn-sm btn-link p-0 map-clear" title="Choose another">change</button></div>` : ''}
                        <div class="position-relative ${p ? 'd-none' : ''}"><input class="form-control form-control-sm map-find" placeholder="Search the Item Master" value="${p ? '' : esc((bl.billText || '').split(' ').slice(0, 2).join(' '))}">
                            <div class="list-group position-absolute w-100 shadow d-none map-list" style="z-index:1080"></div></div>
                        ${!p && alts.length ? `<div class="mt-1 small">Maybe: ${alts.map(a => `<a href="#" class="badge rounded-pill text-bg-light border text-decoration-none" data-alt="${a.itemId}" data-name="${esc(a.itemName)}">${esc(a.itemName)}</a>`).join(' ')}</div>` : ''}`}</td>
                    <td>${how(r)}</td>
                    <td class="text-center"><input type="checkbox" class="form-check-input map-skip" ${r.skip ? 'checked' : ''} title="Not needed in this order"></td></tr>`;
            }).join('');
            const ok = mapRows.filter(r => r.item && !r.skip).length, open = mapRows.filter(r => !r.item && !r.skip).length;
            $('aiMapCount').innerHTML = `<b>${ok}</b> of ${mapRows.length} mapped` + (open ? ` · <span class="text-danger"><b>${open}</b> without an item (will be left out)</span>` : '');
        }
        function openMap(r, items, fresh) {
            mapEnsure();
            if (fresh || !mapRows.length) mapRows = r.lines.map(bl => ({ bl, item: bl.itemId && items[bl.itemId] ? items[bl.itemId] : null, how: bl.matchedBy, score: bl.matchScore || 0, skip: false }));
            mapRender();
            mapModal.show();
        }
        async function mapSave() {
            const open = mapRows.filter(r => !r.item && !r.skip);
            if (open.length) {
                const q = await Swal.fire({ icon: 'warning', title: `${open.length} item(s) without an Item Master item`, html: open.map(r => esc(r.bl.billText)).join('<br>') + '<br><br>They will be left out of the order. Add them to the Item Master first to map them.',
                    showCancelButton: true, confirmButtonText: 'Leave them out', cancelButtonText: 'Go back' });
                if (!q.isConfirmed) return;
            }
            const pairs = mapRows.filter(r => r.item && !r.skip && r.bl.billText).map(r => ({ BillText: r.bl.billText, ItemId: +pascal(r.item).ItemId }));
            const btn = $('aiMapSave'); btn.disabled = true;
            let saved = 0;
            try {
                if (pairs.length && cfg.urls.learnBill) {
                    const sid = $('SupplierId') && $('SupplierId').value ? +$('SupplierId').value : null;
                    const res = await fetch(cfg.urls.learnBill, { method: 'POST', headers: { 'Content-Type': 'application/json', 'RequestVerificationToken': token() }, body: JSON.stringify({ SupplierId: sid, Pairs: pairs }) }).then(x => x.json()).catch(() => null);
                    saved = res && res.ok ? res.learnt : 0;
                    if (!res || !res.ok) flash('The item mapping could not be saved; the lines are filled anyway.');
                }
            } finally { btn.disabled = false; }
            // the bill's lines (from an earlier mapping too) are replaced by the confirmed ones
            for (let i = lines.length - 1; i >= 0; i--) if (lines[i]._ai) lines.splice(i, 1);
            mapRows.filter(r => r.item && !r.skip).forEach(r => {
                const l = lineFrom(r.bl, r.item);
                if (r.how === 'USER') { l._ai.match = 1; l._ai.by = 'USER'; }
                lines.push(l);
            });
            aiUnmatched = mapRows.filter(r => !r.item && !r.skip).map(r => r.bl);
            mapModal.hide();
            render(); aiRenderPanel();
            const low = lines.reduce((n, l) => n + Object.values(l._ai ? l._ai.conf : {}).filter(c => c < AI_LOW).length, 0);
            Swal.fire({ icon: low || aiUnmatched.length ? 'warning' : 'success', title: `${mapRows.filter(r => r.item && !r.skip).length} line(s) filled from the bill`,
                html: (saved ? `Item mapping saved for ${saved} item(s): the next bill of this supplier is matched from it.<br>` : '')
                    + (aiUnmatched.length ? `<b>${aiUnmatched.length}</b> line(s) left out (not in the Item Master).<br>` : '')
                    + (low ? `<b>${low}</b> value(s) are highlighted for you to check.<br>` : '') + 'Check the form against the bill, then save.' });
        }

        const rb = $('readBillFile');
        rb && rb.addEventListener('change', async () => {
            const file = rb.files[0]; if (!file) return;
            rb.value = '';
            if (aiFileUrl) URL.revokeObjectURL(aiFileUrl);
            aiFileUrl = URL.createObjectURL(file); aiOpenStep = null;
            let replace = true;
            if (lines.length) {
                const q = await Swal.fire({ icon: 'question', title: 'The form already has lines', text: 'Replace them with the lines read from the bill, or add the bill\'s lines to them?',
                    showDenyButton: true, showCancelButton: true, confirmButtonText: 'Replace', denyButtonText: 'Add' });
                if (q.isDismissed) return; replace = q.isConfirmed;
            }
            Swal.fire({ title: 'Reading the bill…', html: 'Text, columns and items are being recognised. A photo takes a few seconds.', allowOutsideClick: false, didOpen: () => Swal.showLoading() });
            const fd = new FormData(); fd.append('file', file); fd.append('__RequestVerificationToken', token());
            let res;
            try { res = await fetch(cfg.urls.readBill, { method: 'POST', body: fd, headers: { 'X-Requested-With': 'XMLHttpRequest' } }).then(x => x.json()); }
            catch { res = { error: 'The bill could not be sent to the server.' }; }
            if (!res || res.error || !res.data) { Swal.fire({ icon: 'error', title: 'Bill not read', text: (res && res.error) || 'Try a clearer photo or the supplier\'s PDF.' }); return; }
            const r = res.data, items = {};
            (r.items || []).forEach(it => { const p = pascal(it); items[p.ItemId] = it; });
            if (replace) lines.length = 0;
            aiUnmatched = [];
            aiRead = r; aiItems = items;
            // open the first step that needs a look
            const firstBad = (r.steps || []).findIndex(st => st.status === 'FAIL' || st.status === 'WARN');
            aiOpenStep = firstBad >= 0 ? firstBad : null;
            fillHeader(r);
            render(); aiRenderPanel();
            Swal.close();
            if (!r.lines.length) { Swal.fire({ icon: 'warning', title: 'No item lines read', text: 'Open the steps above to see why, or try a clearer photo / the supplier\'s PDF.' }); return; }
            openMap(r, items, true);         // the user confirms the items before the lines are filled
        });

        // ── save ──
        const form = $('phDocForm');
        // the item mapping is saved when the user confirms it in the mapping popup (not silently on save)
        form && form.addEventListener('submit', e => {
            const val = id => $(id) ? $(id).value || null : undefined;
            const d = {
                Id: doc.Id, DocDate: val('DocDate'), SupplierId: val('SupplierId') ? +val('SupplierId') : null, RefId: val('RefId') ? +val('RefId') : (doc.RefId || null),
                ExpectedDate: val('ExpectedDate'), Priority: val('Priority'), IsInterState: inter(), InvoiceNo: val('InvoiceNo'), InvoiceDate: val('InvoiceDate'),
                InvoiceAmount: num(val('InvoiceAmount')), OtherCharges: num(val('OtherCharges')), ReasonId: val('ReasonId') ? +val('ReasonId') : null, StoreId: val('StoreId') ? +val('StoreId') : null,
                Terms: val('Terms'), Remarks: val('Remarks'), Lines: lines
            };
            if (!lines.length) { e.preventDefault(); flash('Add at least one line.'); focusPicker(); return; }
            $('phJson').value = JSON.stringify(d);
        });
        window.addEventListener('keydown', e => { if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 's' && editable && form) { e.preventDefault(); form.requestSubmit(); } });

        render();
        if (editable && !lines.length) setTimeout(focusPicker, 100);
    };
})();
