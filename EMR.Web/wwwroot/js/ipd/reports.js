/* Reports > IPD (SQLScripts/2586-2587): one page per report, as Reports > Pharmacy. Config window.IpdRpt = { action, code, dateMode, base,
   tiles, cols }. Data from <base>Data, export from <base>Export. Row links come from the server, encrypted ("_lnk_<Field>"). */
(function () {
    'use strict';
    const def = window.IpdRpt; if (!def) return;
    const base = def.base;
    const form = document.getElementById('flt');
    const grid = document.getElementById('grid');
    let page = 1, totalRows = 0;
    const pageSize = () => +document.getElementById('pgSize').value;

    const inr = new Intl.NumberFormat((window.emrCurrency?.culture ?? 'en-IN'), { minimumFractionDigits: 2, maximumFractionDigits: 2 });
    const int = new Intl.NumberFormat((window.emrCurrency?.culture ?? 'en-IN'), { maximumFractionDigits: 0 });
    const qty = new Intl.NumberFormat((window.emrCurrency?.culture ?? 'en-IN'), { maximumFractionDigits: 2 });
    const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
    const isNum = f => ['money', 'int', 'qty', 'num', 'pct'].includes(f);
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    function fmt(v, f) {
        if (v === null || v === undefined || v === '') return '';
        switch (f) {
            case 'money': return '' + (window.emrCurrency?.symbol ?? '\u20B9') + '' + inr.format(v);
            case 'int': return int.format(v);
            case 'qty': case 'num': return qty.format(v);
            case 'pct': return qty.format(v) + '%';
            case 'date': case 'datetime': {
                const d = new Date(v); if (isNaN(d)) return esc(v);
                let s = String(d.getDate()).padStart(2, '0') + ' ' + months[d.getMonth()] + ' ' + d.getFullYear();
                if (f === 'datetime') { let h = d.getHours(); const ap = h >= 12 ? 'PM' : 'AM'; h = h % 12 || 12;
                    s += ', ' + String(h).padStart(2, '0') + ':' + String(d.getMinutes()).padStart(2, '0') + ' ' + ap; }
                return s;
            }
            default: return esc(v);
        }
    }
    const pick = (o, k) => o ? (o[k] ?? o[k.charAt(0).toLowerCase() + k.slice(1)]) : undefined;

    // ── period presets: registers of the day open on today, analysis reports on this month ──
    const iso = d => d.getFullYear() + '-' + String(d.getMonth() + 1).padStart(2, '0') + '-' + String(d.getDate()).padStart(2, '0');
    function preset(p) {
        const t = new Date(); let f = new Date(t), e = new Date(t);
        if (p === 'yday') { f.setDate(t.getDate() - 1); e = new Date(f); }
        if (p === '7d') f.setDate(t.getDate() - 6);
        if (p === 'month') f = new Date(t.getFullYear(), t.getMonth(), 1);
        if (p === 'lmonth') { f = new Date(t.getFullYear(), t.getMonth() - 1, 1); e = new Date(t.getFullYear(), t.getMonth(), 0); }
        form.from.value = iso(f); form.to.value = iso(e);
        form.querySelectorAll('.btn-pre').forEach(b => b.classList.toggle('active', b.dataset.pre === p));
    }
    if (def.dateMode === 'range') {
        form.querySelectorAll('.btn-pre').forEach(b => b.addEventListener('click', () => { preset(b.dataset.pre); page = 1; load(); }));
        ['from', 'to'].forEach(n => form[n].addEventListener('change', () => form.querySelectorAll('.btn-pre').forEach(b => b.classList.remove('active'))));
        const MONTH = ['AdvanceRegister', 'HeadRevenue', 'ItemRevenue', 'PackageUtilisation', 'GstSummary', 'CreditDischarges', 'BillAdjustments', 'BillCancellations',
            'BedOccupancy', 'ReadmissionRegister', 'LamaRegister', 'MlcRegister', 'DeathRegister', 'ReferralRegister', 'DepartmentStats'];
        preset(MONTH.includes(def.action) ? 'month' : def.action === 'DailyCensus' ? '7d' : 'today');
    }

    function query(extra) {
        const p = new URLSearchParams();
        new FormData(form).forEach((v, k) => { if (v !== '') p.append(k, v); });
        Object.entries(extra || {}).forEach(([k, v]) => p.set(k, v));
        return p.toString();
    }

    grid.tHead.innerHTML = '<tr><th class="num">#</th>' + def.cols.map(c => `<th class="${isNum(c.fmt) ? 'num' : ''}">${esc(c.label)}</th>`).join('') + '</tr>';

    const WARN = ['Above limit', 'Cancelled', '90+ days', '61-90 days', 'Held', 'Collect deposit', 'Near approved amount', 'After discharge (over-paid)', 'Admission cancelled',
        'Over target', 'Form not recorded', 'Police not informed', 'MLC details not entered', 'Death not intimated', 'Past expected discharge', 'Within 48 h', 'Readmission'];
    const WRAP = ['Alerts', 'Reason', 'CancelReason', 'Pending', 'Diagnosis', 'PrevDiagnosis', 'RisksExplained', 'CauseImmediate', 'CauseAntecedent', 'CauseUnderlying'];
    function cell(c, r) {
        const v = pick(r, c.field);
        let s = fmt(v, c.fmt);
        const href = c.link ? pick(r, '_lnk_' + c.field) : null;
        if (href && s) s = `<a href="${esc(href)}" target="_blank">${s}</a>`;
        let cls = isNum(c.fmt) ? 'num' : (WRAP.includes(c.field) ? 'wrap' : '');
        if (isNum(c.fmt) && v < 0) cls += ' neg';
        if (typeof v === 'string' && WARN.some(w => v.indexOf(w) === 0)) cls += ' flag';
        return `<td class="${cls}">${s}</td>`;
    }

    async function load() {
        grid.tBodies[0].innerHTML = `<tr><td colspan="${def.cols.length + 1}" class="text-center text-muted py-4"><span class="spinner-border spinner-border-sm me-2"></span>Loading…</td></tr>`;
        let res;
        try { res = await (await fetch(base + 'Data?' + query({ page, pageSize: pageSize() }), { headers: { 'X-Requested-With': 'XMLHttpRequest' } })).json(); }
        catch { res = { success: false, message: 'The report could not be loaded.' }; }
        if (!res.success) {
            grid.tBodies[0].innerHTML = `<tr><td colspan="${def.cols.length + 1}" class="text-center text-danger py-4">${esc(res.message || res.error || 'You do not have permission to view this report.')}</td></tr>`;
            grid.tFoot.innerHTML = ''; document.getElementById('tiles').innerHTML = ''; return;
        }
        totalRows = res.totalRows || 0;
        document.getElementById('tiles').innerHTML = def.tiles.map(t =>
            `<div class="col-6 col-md-4 col-xl-2"><div class="card-x tile h-100"><div class="t-label">${esc(t.label)}</div>
             <div class="t-val">${fmt(pick(res.tiles, t.field), t.fmt) || (t.fmt === 'text' ? '—' : fmt(0, t.fmt))}</div></div></div>`).join('');

        const start = (page - 1) * pageSize();
        grid.tBodies[0].innerHTML = res.rows.length === 0
            ? `<tr><td colspan="${def.cols.length + 1}" class="text-center text-muted py-4">No records for the selected filters.</td></tr>`
            : res.rows.map((r, i) => '<tr><td class="num text-muted">' + (start + i + 1) + '</td>' + def.cols.map(c => cell(c, r)).join('') + '</tr>').join('');
        grid.tFoot.innerHTML = res.rows.length === 0 ? '' : '<tr><td></td>' + def.cols.map((c, i) =>
            i === 0 ? `<td>Total (${int.format(totalRows)})</td>` : `<td class="${isNum(c.fmt) ? 'num' : ''}">${c.total ? fmt(pick(res.totals, c.field), c.fmt) : ''}</td>`).join('') + '</tr>';

        const pages = Math.max(1, Math.ceil(totalRows / pageSize()));
        document.getElementById('pgInfo').textContent = totalRows === 0 ? 'No rows' :
            `Showing ${int.format(start + 1)}–${int.format(Math.min(start + pageSize(), totalRows))} of ${int.format(totalRows)} · totals and tiles cover every row`;
        document.getElementById('pgNo').textContent = `${page} / ${pages}`;
        document.getElementById('pgFirst').disabled = document.getElementById('pgPrev').disabled = page <= 1;
        document.getElementById('pgNext').disabled = document.getElementById('pgLast').disabled = page >= pages;
    }

    const pages = () => Math.max(1, Math.ceil(totalRows / pageSize()));
    document.getElementById('pgFirst').onclick = () => { page = 1; load(); };
    document.getElementById('pgPrev').onclick = () => { if (page > 1) { page--; load(); } };
    document.getElementById('pgNext').onclick = () => { if (page < pages()) { page++; load(); } };
    document.getElementById('pgLast').onclick = () => { page = pages(); load(); };
    document.getElementById('pgSize').onchange = () => { page = 1; load(); };
    form.addEventListener('submit', e => { e.preventDefault(); page = 1; load(); });
    form.querySelectorAll('select').forEach(s => s.addEventListener('change', () => { page = 1; load(); }));
    document.getElementById('btnXls').onclick = () => { window.location = base + 'Export?' + query({ format: 'excel' }); };
    document.getElementById('btnPdf').onclick = () => { window.location = base + 'Export?' + query({ format: 'pdf' }); };
    load();
})();
