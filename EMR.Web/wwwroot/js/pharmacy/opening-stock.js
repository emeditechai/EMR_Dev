/* Pharmacy > Inventory > Opening Stock form (SQLScripts/2649).
   Each line is a batch brought in: item, batch no, mfg / expiry (month), MRP and purchase rate per pack, packs + loose units.
   Lines can be added by search or read from a CSV file (Excel "Save as CSV"); codes are matched on the server.
   Save is a fetch call: a refused line is marked on the form (red + reason + focus) and nothing typed is lost. */
(function () {
    'use strict';
    const cfgEl = document.getElementById('opConfig');
    if (!cfgEl) return;
    const cfg = JSON.parse(cfgEl.textContent || '{}');
    const editable = !!cfg.editable;
    const $ = id => document.getElementById(id);
    const esc = v => String(v ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]);
    const cur = window.emrCurrency || {};
    const dec = Number.isInteger(cur.decimals) ? cur.decimals : 2;
    const money = v => (Number(v) || 0).toLocaleString(cur.culture || undefined, { minimumFractionDigits: dec, maximumFractionDigits: dec });
    const num = v => { const n = parseFloat(String(v ?? '').replace(/,/g, '')); return isFinite(n) ? n : 0; };
    const round3 = v => Math.round(v * 1000) / 1000;
    const today = new Date(); const todayYm = today.getFullYear() + '-' + String(today.getMonth() + 1).padStart(2, '0');
    const todayIso = todayYm + '-' + String(today.getDate()).padStart(2, '0');

    // ── month helpers: inputs hold yyyy-mm; the server gets the first (mfg) / last (expiry) day ─────────────
    const ymOf = d => (d || '').slice(0, 7);
    const lastDay = ym => { if (!/^\d{4}-\d{2}$/.test(ym || '')) return null; const [y, m] = ym.split('-').map(Number); return ym + '-' + String(new Date(y, m, 0).getDate()).padStart(2, '0'); };
    const firstDay = ym => /^\d{4}-\d{2}$/.test(ym || '') ? ym + '-01' : null;
    const MON = { jan: 1, feb: 2, mar: 3, apr: 4, may: 5, jun: 6, jul: 7, aug: 8, sep: 9, oct: 10, nov: 11, dec: 12 };
    /** A date as people type it in a file -> yyyy-mm (or '' when it cannot be read). */
    function parseYm(s) {
        s = String(s ?? '').trim(); if (!s) return '';
        let m, y, mo;
        const yy = v => { v = +v; return v < 100 ? 2000 + v : v; };
        if ((m = s.match(/^(\d{4})[-/.](\d{1,2})(?:[-/.]\d{1,2})?$/))) { y = +m[1]; mo = +m[2]; }                  // 2028-06, 2028-06-30
        else if ((m = s.match(/^\d{1,2}[-/.](\d{1,2})[-/.](\d{2}|\d{4})$/))) { mo = +m[1]; y = yy(m[2]); }         // 30-06-2028, 30/06/28
        else if ((m = s.match(/^(\d{1,2})[-/.](\d{2}|\d{4})$/))) { mo = +m[1]; y = yy(m[2]); }                     // 06/28, 06/2028
        else if ((m = s.match(/^(?:\d{1,2}[-/ ])?([a-z]{3})[a-z]*[-/ ,.]*(\d{2}|\d{4})$/i)) && MON[m[1].toLowerCase()]) { mo = MON[m[1].toLowerCase()]; y = yy(m[2]); }   // Jun-28, 30 Jun 2028
        else return '';
        if (!(mo >= 1 && mo <= 12) || y < 2000 || y > 2100) return '';
        return y + '-' + String(mo).padStart(2, '0');
    }

    // ── lines ───────────────────────────────────────────────────────────────────────────────────────────
    const conv = l => Math.max(1, parseInt(l.ConversionQty, 10) || 1);
    const qtyOf = l => round3(num(l.Packs) * conv(l) + num(l.Loose));
    const costOf = l => num(l.PurchaseRate) / conv(l);
    const valueOf = l => qtyOf(l) * costOf(l);
    const lines = (cfg.lines || []).map(l => {
        const c = Math.max(1, parseInt(l.ConversionQty, 10) || 1), q = num(l.Qty), packs = Math.floor(q / c + 1e-9);
        return Object.assign({}, l, { MfgYm: ymOf(l.MfgDate), ExpYm: ymOf(l.ExpiryDate), Packs: packs, Loose: round3(q - packs * c) });
    });
    let dirty = false;
    const setDirty = () => { dirty = true; };

    const body = $('lines');
    const cell = (i, f, val, cls, attrs) => `<input class="form-control ${cls || ''}" data-i="${i}" data-f="${f}" value="${esc(val ?? '')}" ${attrs || ''}>`;
    function rowHtml(l, i) {
        const expired = l.ExpYm && l.ExpYm < todayYm;
        const item = `<div class="fw-semibold">${esc(l.FormShort ? l.FormShort + ' ' : '')}${esc(l.ItemName)}${expired ? '<span class="op-badge-exp">expired</span>' : ''}</div>
            <small>${esc(l.ItemCode || '')}${l.PackSize ? ' · ' + esc(l.PackSize) : ''} · 1 ${esc(l.PurchaseUom || 'pack')} = ${conv(l)} ${esc(l.SaleUom || '')}</small><div class="op-msg"></div>`;
        if (!editable)
            return `<tr data-row="${i}"><td class="op-n">${i + 1}</td><td class="op-item">${item}</td><td>${esc(l.BatchNo)}</td><td>${esc(fmtYm(l.MfgYm))}</td><td>${esc(fmtYm(l.ExpYm))}</td>
                <td class="text-end">${money(l.Mrp)}</td><td class="text-end">${money(l.PurchaseRate)}</td><td class="text-end">${l.Packs}</td><td class="text-end">${l.Loose || ''}</td>
                <td class="op-calc">${qtyOf(l)} ${esc(l.SaleUom || '')}</td><td class="op-calc">${money(valueOf(l))}</td><td class="small">${esc(l.Remarks || '')}</td><td></td></tr>`;
        return `<tr data-row="${i}"><td class="op-n">${i + 1}</td><td class="op-item">${item}</td>
            <td class="w-batch">${cell(i, 'BatchNo', l.BatchNo, 'text-uppercase', 'maxlength="30" autocomplete="off"')}</td>
            <td class="w-month">${cell(i, 'MfgYm', l.MfgYm, '', `type="month" max="${todayYm}"`)}</td>
            <td class="w-month">${cell(i, 'ExpYm', l.ExpYm, '', 'type="month"')}</td>
            <td class="w-money">${cell(i, 'Mrp', l.Mrp || '', 'text-end', 'type="number" min="0" step="0.01"')}</td>
            <td class="w-money">${cell(i, 'PurchaseRate', l.PurchaseRate ?? '', 'text-end', 'type="number" min="0" step="0.0001"')}</td>
            <td class="w-qty">${cell(i, 'Packs', l.Packs || '', 'text-end', 'type="number" min="0" step="1"')}</td>
            <td class="w-qty">${cell(i, 'Loose', l.Loose || '', 'text-end', `type="number" min="0" step="1" title="Loose ${esc(l.SaleUom || 'units')} (less than one pack)"`)}</td>
            <td class="op-calc" data-calc="qty">${qtyOf(l)} ${esc(l.SaleUom || '')}</td><td class="op-calc" data-calc="val">${money(valueOf(l))}</td>
            <td>${cell(i, 'Remarks', l.Remarks, '', 'maxlength="200"')}</td>
            <td><button type="button" class="btn btn-sm btn-link text-danger p-0" data-del="${i}" title="Remove line"><i class="bi bi-x-circle"></i></button></td></tr>`;
    }
    function fmtYm(ym) { if (!ym) return ''; const [y, m] = ym.split('-'); return m + '/' + y; }
    function totals() {
        let t = 0; lines.forEach(l => { t += valueOf(l); });
        $('tot').textContent = money(t);
        $('kLines').textContent = lines.length;
        $('kItems').textContent = new Set(lines.map(l => l.ItemId)).size;
        $('kValue').textContent = (window.emrCurrency?.symbol ?? '₹') + ' ' + money(t);
    }
    function render() {
        body.innerHTML = lines.length ? lines.map(rowHtml).join('')
            : `<tr><td colspan="13" class="op-empty"><i class="bi bi-box-seam"></i>${editable ? 'Add items with the search above, or read a file of the opening stock.' : 'No lines.'}</td></tr>`;
        totals();
    }

    if (editable) {
        body.addEventListener('input', e => {
            const t = e.target, i = t.dataset.i; if (i === undefined) return;
            const l = lines[+i], f = t.dataset.f;
            l[f] = f === 'BatchNo' ? t.value.toUpperCase() : t.value;
            clearMark(t);
            setDirty();
            if (['Packs', 'Loose', 'PurchaseRate', 'Mrp'].includes(f)) {
                const tr = t.closest('tr');
                tr.querySelector('[data-calc="qty"]').textContent = qtyOf(l) + ' ' + (l.SaleUom || '');
                tr.querySelector('[data-calc="val"]').textContent = money(valueOf(l));
                totals();
            }
        });
        body.addEventListener('change', e => {
            const t = e.target;
            if (t.dataset.f === 'BatchNo') { t.value = t.value.trim().toUpperCase(); lines[+t.dataset.i].BatchNo = t.value; }
            if (t.dataset.f === 'ExpYm') render();      // the expired tag
        });
        body.addEventListener('click', e => {
            const b = e.target.closest('[data-del]'); if (!b) return;
            lines.splice(+b.dataset.del, 1); setDirty(); render();
        });
    }

    // ── inline marks (Ipd.form standard: red + reason + focus, no popup) ────────────────────────────────────
    function clearMark(input) {
        input.classList.remove('is-invalid');
        const fb = input.parentElement.querySelector('.invalid-feedback'); if (fb) fb.remove();
        const tr = input.closest('tr');
        if (tr && !tr.querySelector('.is-invalid')) { tr.classList.remove('op-err'); const m = tr.querySelector('.op-msg'); if (m) m.innerHTML = ''; }
    }
    function clearAll() {
        body.querySelectorAll('.is-invalid').forEach(x => x.classList.remove('is-invalid'));
        body.querySelectorAll('.invalid-feedback').forEach(x => x.remove());
        body.querySelectorAll('tr.op-err').forEach(x => x.classList.remove('op-err'));
        body.querySelectorAll('.op-msg').forEach(x => { x.innerHTML = ''; });
        document.querySelectorAll('.op-head .is-invalid').forEach(x => x.classList.remove('is-invalid'));
        document.querySelectorAll('.op-head .invalid-feedback').forEach(x => x.remove());
    }
    function markField(input, msg) {
        input.classList.add('is-invalid');
        const fb = document.createElement('div'); fb.className = 'invalid-feedback'; fb.textContent = msg;
        input.insertAdjacentElement('afterend', fb);
    }
    function markRow(i, field, msg) {
        const tr = body.querySelector(`tr[data-row="${i}"]`); if (!tr) return null;
        tr.classList.add('op-err');
        const input = field ? tr.querySelector(`[data-f="${field}"]`) : null;
        if (input) markField(input, msg);
        else tr.querySelector('.op-msg').innerHTML = `<span class="text-danger small"><i class="bi bi-exclamation-circle me-1"></i>${esc(msg)}</span>`;
        return input || tr.querySelector('input') || tr;
    }
    function focusFirst(el) {
        if (!el) return;
        el.scrollIntoView?.({ block: 'center' });
        if (el.focus) el.focus({ preventScroll: true });
    }

    /** Checks every line; marks all problems, focuses the first. True when the form is fine. */
    function validate() {
        clearAll();
        let first = null, invalid = false;
        const note = (el) => { invalid = true; if (!first && el) first = el; };
        const docDate = $('docDate');
        if (docDate && (!docDate.value || docDate.value > todayIso)) { markField(docDate, docDate.value ? 'Cannot be in the future.' : 'Enter the opening date.'); note(docDate); }
        if (!lines.length) {
            const p = $('pick'); if (p) markField(p, 'Add at least one item.'); note(p);
            focusFirst(first); return false;
        }
        const seen = new Map();
        lines.forEach((l, i) => {
            const bad = (f, m) => note(markRow(i, f, m));
            const batch = (l.BatchNo || '').trim();
            if (!batch) bad('BatchNo', 'Enter the batch no.');
            if (!l.ExpYm) bad('ExpYm', 'Enter the expiry.');
            if (l.MfgYm && l.ExpYm && l.MfgYm >= l.ExpYm) bad('MfgYm', 'Must be before the expiry.');
            if (l.MfgYm && l.MfgYm > todayYm) bad('MfgYm', 'Cannot be in the future.');
            if (!(num(l.Mrp) > 0)) bad('Mrp', 'Enter the MRP.');
            if (String(l.PurchaseRate ?? '').trim() === '' || num(l.PurchaseRate) < 0) bad('PurchaseRate', 'Enter the rate (0 or more).');
            else if (num(l.Mrp) > 0 && num(l.PurchaseRate) > num(l.Mrp)) bad('PurchaseRate', 'More than the MRP.');
            if (num(l.Packs) < 0 || num(l.Loose) < 0) bad('Packs', 'Cannot be negative.');
            else if (!(qtyOf(l) > 0)) bad('Packs', 'Enter the quantity.');
            if (batch && num(l.Mrp) > 0) {
                const k = l.ItemId + '|' + batch.toUpperCase() + '|' + num(l.Mrp).toFixed(2);
                if (seen.has(k)) bad('BatchNo', `Same batch and MRP as line ${seen.get(k) + 1}.`); else seen.set(k, i);
            }
        });
        focusFirst(first);
        return !invalid;
    }

    function payload() {
        const v = id => $(id)?.value || null;
        return {
            Id: cfg.id, StoreId: +v('store') || null, DocDate: v('docDate'), Remarks: v('remarks'),
            Lines: lines.map(l => ({
                ItemId: l.ItemId, BatchNo: (l.BatchNo || '').trim().toUpperCase(), MfgDate: firstDay(l.MfgYm), ExpiryDate: lastDay(l.ExpYm),
                Mrp: num(l.Mrp), PurchaseRate: num(l.PurchaseRate), Qty: qtyOf(l), Remarks: l.Remarks || null
            }))
        };
    }
    const token = () => document.querySelector('#opForm input[name="__RequestVerificationToken"]')?.value || '';

    async function save() {
        if (!validate()) return;
        const btn = $('btnSave'); btn.disabled = true;
        const old = btn.innerHTML; btn.innerHTML = '<span class="spinner-border spinner-border-sm me-1"></span>Saving…';
        try {
            const fd = new FormData(); fd.append('json', JSON.stringify(payload())); fd.append('__RequestVerificationToken', token());
            const res = await fetch(cfg.saveUrl, { method: 'POST', body: fd, headers: { 'X-Requested-With': 'XMLHttpRequest' } });
            const r = res.ok ? await res.json() : { error: res.status === 403 ? 'You do not have permission to save opening stock.' : 'Could not save (' + res.status + ').' };
            if (r.error) { showServerError(r.error); return; }
            dirty = false;
            window.location.href = r.url;
        } catch (e) {
            showServerError('Could not reach the server. Your lines are still here; try again.');
        } finally { btn.disabled = false; btn.innerHTML = old; }
    }
    /** "Line 3 (Dolo 650): enter the MRP." -> marks line 3; anything else is shown above the table. */
    function showServerError(msg) {
        clearAll();
        const m = /^Line (\d+)/.exec(msg || '');
        if (m && lines[+m[1] - 1]) {
            const i = +m[1] - 1, text = msg.replace(/^Line \d+ \([^)]*\):\s*/, '');
            const field = /batch number|already|batch .* is/i.test(text) ? 'BatchNo' : /expiry/i.test(text) ? 'ExpYm' : /manufactur/i.test(text) ? 'MfgYm'
                : /purchase rate/i.test(text) ? 'PurchaseRate' : /MRP/.test(text) ? 'Mrp' : /quantity/i.test(text) ? 'Packs' : null;
            focusFirst(markRow(i, field, text));
            return;
        }
        const rep = $('importReport');
        rep.className = 'alert alert-danger small m-2 py-2'; rep.innerHTML = `<i class="bi bi-exclamation-triangle me-1"></i>${esc(msg)}`;
        rep.scrollIntoView?.({ block: 'center' });
    }

    // ── add by search ───────────────────────────────────────────────────────────────────────────────────
    function addItem(it, extra) {
        lines.push(Object.assign({
            ItemId: it.itemId, ItemName: it.itemName, ItemCode: it.itemCode, FormShort: it.formShort, PackSize: it.packSize, SaleUom: it.saleUom, PurchaseUom: it.purchaseUom,
            ConversionQty: it.conversionQty, GstPercent: it.gstPercent, BatchNo: '', MfgYm: '', ExpYm: '', Mrp: it.lastMrp ?? '', PurchaseRate: it.lastRate ?? '', Packs: '', Loose: '', Remarks: ''
        }, extra || {}));
        setDirty();
    }
    const pick = $('pick');
    if (pick) {
        const list = $('pickList'); let timer, res = [], active = 0, seq = 0;
        const close = () => { list.classList.add('d-none'); list.innerHTML = ''; res = []; };
        const draw = () => {
            list.innerHTML = res.map((r, k) => `<a href="#" class="list-group-item list-group-item-action py-1 ${k === active ? 'active' : ''}" data-k="${k}">
                <b>${esc(r.formShort ? r.formShort + ' ' : '')}${esc(r.itemName)}</b> <span class="small text-muted">${esc(r.itemCode)}${r.packSize ? ' · ' + esc(r.packSize) : ''}${r.genericName ? ' · ' + esc(r.genericName) : ''}</span>
                ${r.stock > 0 ? `<span class="badge bg-light text-dark border ms-1">in stock ${r.stock}</span>` : ''}</a>`).join('')
                || '<div class="list-group-item small text-muted">No active item matches. Add it in Master > Pharmacy Master > Items first.</div>';
            list.classList.remove('d-none');
        };
        const choose = k => {
            const r = res[k]; if (!r) return;
            addItem(r); close(); pick.value = ''; render();
            const tr = body.querySelector(`tr[data-row="${lines.length - 1}"]`);
            tr?.querySelector('[data-f="BatchNo"]')?.focus();
        };
        pick.addEventListener('input', () => {
            clearMark(pick);
            clearTimeout(timer);
            const q = pick.value.trim(); if (q.length < 2) { close(); return; }
            timer = setTimeout(async () => {
                const my = ++seq;
                try {
                    const r = await fetch(cfg.searchUrl + '?q=' + encodeURIComponent(q)).then(x => x.json());
                    if (my !== seq) return;               // an older answer arriving late
                    res = r || []; active = 0; draw();
                } catch { /* keep typing */ }
            }, 220);
        });
        pick.addEventListener('keydown', e => {
            if (e.key === 'ArrowDown' && res.length) { e.preventDefault(); active = (active + 1) % res.length; draw(); }
            else if (e.key === 'ArrowUp' && res.length) { e.preventDefault(); active = (active - 1 + res.length) % res.length; draw(); }
            else if (e.key === 'Enter') { e.preventDefault(); if (res.length) choose(active); }
            else if (e.key === 'Escape') close();
        });
        list.addEventListener('mousedown', e => { const a = e.target.closest('[data-k]'); if (!a) return; e.preventDefault(); choose(+a.dataset.k); });
        pick.addEventListener('blur', () => setTimeout(close, 150));
    }

    // ── read a file (CSV) ───────────────────────────────────────────────────────────────────────────────
    /** CSV text -> rows of cells. Handles quotes, and comma / semicolon / tab separators. */
    function parseCsv(text) {
        text = text.replace(/^﻿/, '');
        const firstLine = text.split(/\r?\n/, 1)[0] || '';
        const sep = [',', ';', '\t'].sort((a, b) => firstLine.split(b).length - firstLine.split(a).length)[0];
        const rows = []; let row = [], f = '', q = false;
        for (let i = 0; i < text.length; i++) {
            const c = text[i];
            if (q) { if (c === '"') { if (text[i + 1] === '"') { f += '"'; i++; } else q = false; } else f += c; }
            else if (c === '"') q = true;
            else if (c === sep) { row.push(f); f = ''; }
            else if (c === '\n' || c === '\r') { if (c === '\r' && text[i + 1] === '\n') i++; row.push(f); rows.push(row); row = []; f = ''; }
            else f += c;
        }
        if (f !== '' || row.length) { row.push(f); rows.push(row); }
        return rows.filter(r => r.some(x => String(x).trim() !== ''));
    }
    const COLS = {
        code: /^(item ?code|code|barcode|sku|item ?no)/i, name: /^(item ?name|name|item|product|description)$/i, batch: /batch/i, mfg: /^(mfg|manuf)/i, exp: /^exp/i,
        mrp: /mrp/i, rate: /(rate|cost|ptr|purchase)/i, packs: /^(packs?|qty|quantity|strips?|boxes|no\.? of packs)$/i, loose: /(loose|units?)$/i, remarks: /(remark|note)/i
    };
    function mapHeader(h) {
        const idx = {};
        h.forEach((c, i) => { const t = String(c).trim(); for (const k in COLS) if (idx[k] === undefined && COLS[k].test(t)) { idx[k] = i; break; } });
        return idx;
    }
    async function readFile(file) {
        const rep = $('importReport');
        const show = (cls, html) => { rep.className = 'alert ' + cls + ' small m-2 py-2 op-import-report'; rep.innerHTML = html; };
        let rows;
        try { rows = parseCsv(await file.text()); } catch { show('alert-danger', 'The file could not be read. Save it from Excel as "CSV (Comma delimited)".'); return; }
        if (rows.length < 2) { show('alert-warning', 'The file has no rows under the header.'); return; }
        const idx = mapHeader(rows[0]);
        const missing = ['code', 'batch', 'exp', 'mrp', 'rate', 'packs'].filter(k => idx[k] === undefined);
        if (missing.length) {
            show('alert-danger', 'The header must have columns: Item Code, Batch No, Expiry, MRP, Rate, Packs (Mfg, Loose and Remarks are optional). Missing: '
                + esc(missing.map(k => ({ code: 'Item Code', batch: 'Batch No', exp: 'Expiry', mrp: 'MRP', rate: 'Rate', packs: 'Packs' })[k]).join(', ')) + '. Use "File template".');
            return;
        }
        const data = rows.slice(1);
        if (data.length + lines.length > 2000) { show('alert-danger', `At most 2000 lines on one document (the file has ${data.length}). Split the file, for example rack by rack.`); return; }
        const get = (r, k) => idx[k] === undefined ? '' : String(r[idx[k]] ?? '').trim();
        const codes = [...new Set(data.map(r => get(r, 'code')).filter(Boolean))];
        let items = [];
        try {
            const fd = new FormData(); fd.append('codes', JSON.stringify(codes)); fd.append('__RequestVerificationToken', token());
            const res = await fetch(cfg.resolveUrl, { method: 'POST', body: fd, headers: { 'X-Requested-With': 'XMLHttpRequest' } });
            if (!res.ok) throw new Error(String(res.status));
            items = await res.json();
        } catch { show('alert-danger', 'The item codes could not be checked. Try again.'); return; }
        const byCode = new Map(items.map(x => [String(x.code).toLowerCase(), x]));
        const problems = []; let added = 0;
        data.forEach((r, n) => {
            const rowNo = n + 2, code = get(r, 'code');
            const it = byCode.get(code.toLowerCase());
            if (!code) { problems.push(`Row ${rowNo}: no item code.`); return; }
            if (!it) { problems.push(`Row ${rowNo}: item code "${code}"${get(r, 'name') ? ' (' + get(r, 'name') + ')' : ''} not found or inactive.`); return; }
            const expRaw = get(r, 'exp'), exp = parseYm(expRaw), mfgRaw = get(r, 'mfg'), mfg = parseYm(mfgRaw);
            if (expRaw && !exp) problems.push(`Row ${rowNo}: expiry "${expRaw}" not understood (use MM/YYYY); left empty.`);
            if (mfgRaw && !mfg) problems.push(`Row ${rowNo}: mfg "${mfgRaw}" not understood; left empty.`);
            addItem(it, {
                BatchNo: get(r, 'batch').toUpperCase().slice(0, 30), ExpYm: exp, MfgYm: mfg,
                Mrp: get(r, 'mrp') !== '' ? num(get(r, 'mrp')) : (it.lastMrp ?? ''), PurchaseRate: get(r, 'rate') !== '' ? num(get(r, 'rate')) : (it.lastRate ?? ''),
                Packs: num(get(r, 'packs')) || '', Loose: num(get(r, 'loose')) || '', Remarks: get(r, 'remarks').slice(0, 200)
            });
            added++;
        });
        render();
        const head = `<b>${added} line(s) added from ${esc(file.name)}.</b> Check them, then Save draft.`;
        if (problems.length) show('alert-warning', head + ` ${problems.length} row(s) need attention:<ul class="mb-0 mt-1">` + problems.slice(0, 200).map(p => `<li>${esc(p)}</li>`).join('') + '</ul>');
        else show('alert-success', head);
        if (added) validate();
    }
    $('btnFile')?.addEventListener('click', () => $('file').click());
    $('file')?.addEventListener('change', e => { const f = e.target.files[0]; e.target.value = ''; if (f) readFile(f); });
    $('btnTemplate')?.addEventListener('click', () => {
        const csv = 'Item Code,Item Name,Batch No,Mfg,Expiry,MRP,Rate,Packs,Loose,Remarks\r\nPH00001,Example tablet 10s,AB1234,01/2026,12/2027,35.50,24.00,10,4,Rack A1\r\n';
        const a = document.createElement('a');
        a.href = URL.createObjectURL(new Blob([csv], { type: 'text/csv' })); a.download = 'opening-stock-template.csv';
        document.body.appendChild(a); a.click(); a.remove();
    });

    $('btnSave')?.addEventListener('click', save);
    $('docDate')?.addEventListener('input', setDirty);
    $('remarks')?.addEventListener('input', setDirty);
    // lines belong to the store; changing it keeps them (they are new batches) but the server re-checks the store
    $('store')?.addEventListener('change', setDirty);
    window.addEventListener('beforeunload', e => { if (dirty && editable) { e.preventDefault(); e.returnValue = ''; } });

    // ── submit / approve / reject / cancel (confirm, remarks) ───────────────────────────────────────────────
    document.querySelectorAll('form[data-confirm], form[data-remarks]').forEach(f => f.addEventListener('submit', async e => {
        if (f.dataset.ok) return;
        e.preventDefault();
        if (f.dataset.dirtyCheck && dirty) { showServerError('Save the draft first: the changes on this page are not saved yet.'); return; }
        if (typeof Swal === 'undefined') { if (!f.dataset.remarks && !confirm(f.dataset.confirm)) return; f.dataset.ok = '1'; dirty = false; f.submit(); return; }
        const r = f.dataset.remarks
            ? await Swal.fire({ title: f.querySelector('button').innerText.trim(), input: 'text', inputLabel: f.dataset.remarks, showCancelButton: true, inputValidator: x => f.dataset.required && !x.trim() ? 'Required.' : null })
            : await Swal.fire({ title: 'Please confirm', text: f.dataset.confirm, icon: 'question', showCancelButton: true });
        if (!r.isConfirmed) return;
        if (f.dataset.remarks) { const h = document.createElement('input'); h.type = 'hidden'; h.name = 'remarks'; h.value = r.value || ''; f.appendChild(h); }
        f.dataset.ok = '1'; dirty = false; f.submit();
    }));

    render();
    if (typeof window.__opTestHook === 'function') window.__opTestHook({ lines, parseYm, parseCsv, mapHeader, validate, payload, qtyOf, showServerError, readFile, save, isDirty: () => dirty });
})();
