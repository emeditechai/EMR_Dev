/* Reports > Consolidated Collection Register (Views/Reports/ConsolidatedCollection.cshtml, SQLScripts/2597).
 * The collection of every billing entity (OPD, LAB B2C / B2B, Pharmacy, IPD): an Administrator sees every user's or
 * one user's (#selUser, SQLScripts/2599), anyone else only their own. The server returns named sets (PascalCase keys):
 *   entities (catalogue + totals), receipts, refunds, petty (common), counters, handover (by entity), total, people
 *   (the hand-over of each person), users (whom an Administrator can choose), meta.
 * The entity chips reload from the server (the hand-over is worked out there, the petty cash once); payment mode and
 * search only narrow the receipts list and its figures. A new entity (Pharmacy, IPD) needs nothing here. */
(function () {
    const root = document.getElementById('ccRoot');
    if (!root) return;
    const dataUrl = root.dataset.url;
    const branchName = root.dataset.branch || '';
    const me = root.dataset.me || '';
    const seeAll = root.dataset.seeAll === '1';
    EmrExportLibs.guard('#btnExcel', 'excel'); EmrExportLibs.guard('#btnPdf', 'pdf');

    const COLORS = ['#0f766e', '#2563eb', '#7c3aed', '#db2777', '#d97706', '#0891b2', '#65a30d', '#b91c1c'];
    const money = n => '' + (window.emrCurrency?.symbol ?? '\u20B9') + '' + (Number(n) || 0).toLocaleString((window.emrCurrency?.culture ?? 'en-IN'), { minimumFractionDigits: (window.emrCurrency?.decimals ?? 2), maximumFractionDigits: (window.emrCurrency?.decimals ?? 2) });
    const n2 = v => Number(v) || 0;
    const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
    const fmtDT = s => { const d = new Date(s); return isNaN(d) ? '' : d.toLocaleDateString('en-GB', { day: '2-digit', month: 'short', year: 'numeric' }) + ', ' + d.toLocaleTimeString('en-US', { hour: '2-digit', minute: '2-digit' }); };
    const fmtD = s => { const d = new Date(s); return isNaN(d) ? '' : d.toLocaleDateString('en-GB', { day: '2-digit', month: 'short', year: 'numeric' }); };
    const iso = d => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
    const sum = (arr, f) => arr.reduce((a, r) => a + n2(typeof f === 'function' ? f(r) : r[f]), 0);
    const statusText = s => s === 'P' ? 'Paid' : (s === 'R' ? 'Partial' : 'Unpaid');
    const cancelText = r => r.CancelState === 'FULL' ? 'Bill cancelled' : r.CancelState === 'PARTIAL' ? 'Partly cancelled' : '';

    let data = null, selected = null, view = [], chDay = null;
    const colorOf = code => { const i = (data?.entities || []).findIndex(e => e.EntityCode === code); return COLORS[(i < 0 ? 0 : i) % COLORS.length]; };

    // ── period ──
    function setRange(range) {
        const t = new Date(); let f = new Date(t), to = new Date(t);
        if (range === 'yesterday') { f.setDate(t.getDate() - 1); to = new Date(f); }
        else if (range === 'week') { f.setDate(t.getDate() - 6); }
        else if (range === 'month') { f = new Date(t.getFullYear(), t.getMonth(), 1); }
        else if (range === 'lastmonth') { f = new Date(t.getFullYear(), t.getMonth() - 1, 1); to = new Date(t.getFullYear(), t.getMonth(), 0); }
        $('#txtFrom').val(iso(f)); $('#txtTo').val(iso(to));
        $('.btn-quick').removeClass('active'); $(`.btn-quick[data-range="${range}"]`).addClass('active');
    }

    // ── load ──
    function load() {
        $('#stateError').addClass('d-none');
        $('#btnExcel, #btnPdf, #btnPrint').prop('disabled', true);
        const q = { fromDate: $('#txtFrom').val(), toDate: $('#txtTo').val() };
        if (selected) q.entities = [...selected].join(',');
        if (seeAll && $('#selUser').val()) q.collectedBy = $('#selUser').val();
        $.getJSON(dataUrl, q).done(res => {
            if (!res || !res.success) { showError(res && res.message || 'Unable to load the report.'); return; }
            data = res.data || {};
            if (!selected) selected = new Set((data.entities || []).filter(e => e.IsSelected).map(e => e.EntityCode));
            const f = new Date($('#txtFrom').val()), t = new Date($('#txtTo').val());
            $('#lblRange').text(iso(f) === iso(t) ? fmtD(f) : `${fmtD(f)} to ${fmtD(t)}`);
            fillUsers(); fillModes(); renderChips(); applyFilters();
            renderEntities(); renderCash(); renderPeople(); renderPetty(); renderRefunds();
            $('#btnExcel, #btnPdf, #btnPrint').prop('disabled', false);
        }).fail(xhr => showError(xhr.status === 403 ? 'You do not have access to this report.' : 'Unable to load the report.'));
    }
    function showError(m) { $('#stateError').text(m).removeClass('d-none'); }

    // ── filters ──
    const allOn = () => (data.entities || []).every(e => selected.has(e.EntityCode));
    function renderChips() {
        const total = sum(data.entities || [], 'Amount');
        $('#entityChips').html(`<span class="cc-chip ${allOn() ? 'on' : ''}" data-code="*" role="checkbox" aria-checked="${allOn()}" tabindex="0" title="Every entity">
            <i class="bi bi-check2-all"></i>All <span class="n">${money(total)}</span></span>` + (data.entities || []).map(e => `<span class="cc-chip ${selected.has(e.EntityCode) ? 'on' : ''}" data-code="${esc(e.EntityCode)}" role="checkbox"
            aria-checked="${selected.has(e.EntityCode)}" tabindex="0" title="${selected.has(e.EntityCode) ? 'Leave out' : 'Include'} ${esc(e.Title)}">
            <span class="dot" style="background:${colorOf(e.EntityCode)}"></span>${esc(e.Title)} <span class="n">${money(e.Amount)}</span></span>`).join(''));
    }
    function toggleEntity(code) {
        if (code === '*') { selected = new Set((data.entities || []).map(e => e.EntityCode)); load(); return; }
        // with All on, a chip picks that entity alone; after that chips add / leave out
        if (allOn()) { selected = new Set([code]); load(); return; }
        if (selected.has(code)) { if (selected.size === 1) return; selected.delete(code); } else selected.add(code);
        load();
    }
    function fillUsers() {
        if (!seeAll) return;
        const cur = $('#selUser').val();
        $('#selUser').html('<option value="">All users</option>' + (data.users || []).map(u => `<option value="${u.UserId}">${esc(u.UserName)}</option>`).join(''));
        $('#selUser').val(cur && (data.users || []).some(u => String(u.UserId) === cur) ? cur : '');
        $('#lblWho').text(((data.meta || [])[0] || {}).UserName || 'all users');
    }
    function fillModes() {
        const cur = $('#selMode').val();
        const modes = [...new Set((data.receipts || []).map(r => r.PaymentMode))].sort();
        $('#selMode').html('<option value="">All modes</option>' + modes.map(m => `<option>${esc(m)}</option>`).join(''));
        if (modes.includes(cur)) $('#selMode').val(cur);
    }
    function applyFilters() {
        const mode = $('#selMode').val(), s = ($('#txtSearch').val() || '').trim().toLowerCase();
        view = (data.receipts || []).filter(r => (!mode || r.PaymentMode === mode) &&
            (!s || [r.ReceiptNo, r.BillNo, r.TokenNo, r.PatientCode, r.PatientName, r.PhoneNumber, r.DoctorName, r.PartnerName, r.PersonName]
                .some(v => String(v || '').toLowerCase().includes(s))));
        renderKpis(); renderModes(); renderDays(); renderTable();
    }

    // ── KPIs and breakdowns ──
    function renderKpis() {
        const total = sum(view, 'PaidAmount');
        $('#kTotal').text(money(total));
        const n = (data.handover || []).length;
        $('#kTotalSub').text(n > 1 ? `amount received · ${n} entities` : n === 1 ? data.handover[0].Title : 'amount received');
        $('#kReceipts').text(view.length);
        $('#kBills').text(new Set(view.map(r => r.ModuleCode + ':' + r.ModuleRefId)).size);
        $('#kPatients').text(new Set(view.map(r => r.PatientCode).filter(Boolean)).size);
        const refunds = data.refunds || [];
        $('#kRefunds').text(money(sum(refunds, 'RefundAmount'))); $('#kRefundsSub').text(`${refunds.length} refund(s) paid`);
        const t = (data.total || [])[0] || {};
        $('#kNet').text(money(t.NetCash)).toggleClass('text-danger', n2(t.NetCash) < 0);
    }
    function barRows(items, total, off) {
        return items.map(x => `<div class="bar-row ${off && off(x) ? 'off' : ''}"><span class="dot" style="background:${x.color}"></span>
            <div class="flex-grow-1"><div class="d-flex justify-content-between"><span class="fw-semibold">${esc(x.label)}</span><span class="amt fw-semibold">${money(x.amount)}</span></div>
            <div class="d-flex justify-content-between text-muted fs-9"><span>${x.sub}</span><span>${total ? (x.amount * 100 / total).toFixed(1) : '0.0'}%</span></div>
            <div class="bar"><span style="width:${total ? x.amount * 100 / total : 0}%;background:${x.color}"></span></div></div></div>`).join('');
    }
    function renderEntities() {
        const list = (data.entities || []).map(e => ({ code: e.EntityCode, label: e.Title, amount: n2(e.Amount), color: colorOf(e.EntityCode),
            sub: `${e.Receipts} receipt(s) · cash ${money(e.CashAmount)}${n2(e.Refunds) ? ' · refunds ' + money(e.Refunds) : ''}` }));
        $('#entityList').html(barRows(list, sum(list, 'amount'), x => !selected.has(x.code)) +
            '<div class="text-muted fs-9 mt-1">Every entity of the period; the faded ones are left out by the filter.</div>');
    }
    function renderModes() {
        const map = new Map();
        view.forEach(r => { const g = map.get(r.PaymentMode) || { label: r.PaymentMode, amount: 0, n: 0 }; g.amount += n2(r.PaidAmount); g.n++; map.set(r.PaymentMode, g); });
        const list = [...map.values()].sort((a, b) => b.amount - a.amount).map((g, i) => ({ ...g, color: COLORS[(i + 1) % COLORS.length], sub: `${g.n} receipt(s)` }));
        $('#modeList').html(list.length ? barRows(list, sum(list, 'amount')) : '<div class="text-muted">No receipt.</div>');
    }
    function renderDays() {
        const map = new Map();
        view.forEach(r => { const k = iso(new Date(r.ReceiptDate)); map.set(k, (map.get(k) || 0) + n2(r.PaidAmount)); });
        const keys = [...map.keys()].sort();
        if (chDay) chDay.destroy();
        if (!window.Chart) return;
        chDay = new Chart(document.getElementById('chDay'), {
            type: 'bar',
            data: { labels: keys.map(k => fmtD(k).slice(0, 6)), datasets: [{ data: keys.map(k => map.get(k)), backgroundColor: '#5eead4', borderRadius: 4, maxBarThickness: 46 }] },
            options: { maintainAspectRatio: false, plugins: { legend: { display: false }, tooltip: { callbacks: { label: c => money(c.parsed.y) } } },
                       scales: { y: { beginAtZero: true, ticks: { callback: v => '' + (window.emrCurrency?.symbol ?? '\u20B9') + '' + Number(v).toLocaleString((window.emrCurrency?.culture ?? 'en-IN')) } }, x: { grid: { display: false } } } }
        });
    }

    // ── cash hand-over (from the server: the chosen entities' cash, then the petty cash once) ──
    function renderCash() {
        const rows = data.handover || [], t = (data.total || [])[0] || {};
        const neg = v => n2(v) ? `<span class="text-danger">&minus; ${money(v)}</span>` : '<span class="text-muted">&mdash;</span>';
        $('#tblCash tbody').html(rows.map(h => `<tr><td><span class="d-inline-block rounded me-1" style="width:9px;height:9px;background:${colorOf(h.EntityCode)}"></span>${esc(h.Title)}</td>
            <td class="text-end amt">${money(h.CashCollected)}</td><td class="text-end amt">${neg(h.CashRefunds)}</td><td class="text-end amt fw-semibold">${money(h.NetCash)}</td></tr>`).join(''));
        const line = (label, v, sign) => `<tr class="petty"><td colspan="3">${label}</td><td class="text-end amt">${n2(v) ? sign + ' ' + money(v) : '<span class="text-muted">&mdash;</span>'}</td></tr>`;
        $('#tblCash tfoot').html(`<tr class="fw-bold"><td>Cash of the entities</td><td class="text-end amt">${money(t.CashCollected)}</td><td class="text-end amt">${neg(t.CashRefunds)}</td>
                <td class="text-end amt">${money(n2(t.CashCollected) - n2(t.CashRefunds))}</td></tr>` +
            line('<i class="bi bi-plus-circle me-1"></i>Petty cash replenished (float issued / replenished)', t.PettyReplenished, '+') +
            line('<i class="bi bi-dash-circle me-1"></i>Petty expenses', t.PettyExpenses, '&minus;') +
            line('<i class="bi bi-dash-circle me-1"></i>Float returned', t.FloatReturned, '&minus;') +
            `<tr class="grand"><td colspan="3">Net cash to hand over</td><td class="text-end amt ${n2(t.NetCash) < 0 ? 'text-danger' : 'text-success'}">${money(t.NetCash)}</td></tr>`);
    }

    // ── the hand-over of each person (all users, or more than one person) ──
    function renderPeople() {
        const list = data.people || [];
        $('#peopleBox').toggleClass('d-none', !(seeAll && !$('#selUser').val() && list.length));
        const neg = v => n2(v) ? `&minus; ${money(v)}` : '<span class="text-muted">&mdash;</span>';
        $('#tblPeople tbody').html(list.map(p => `<tr><td class="fw-semibold">${esc(p.PersonName)}</td><td class="text-end amt">${money(p.CashCollected)}</td>
            <td class="text-end amt">${neg(p.CashRefunds)}</td><td class="text-end amt">${n2(p.PettyReplenished) ? '+ ' + money(p.PettyReplenished) : '<span class="text-muted">&mdash;</span>'}</td>
            <td class="text-end amt">${neg(p.PettyExpenses)}</td><td class="text-end amt">${neg(p.FloatReturned)}</td>
            <td class="text-end amt fw-bold ${n2(p.NetCash) < 0 ? 'text-danger' : 'text-success'}">${money(p.NetCash)}</td></tr>`).join(''));
        const f = k => money(sum(list, k));
        $('#tblPeople tfoot').html(list.length > 1 ? `<tr class="fw-bold"><td>Total</td><td class="text-end amt">${f('CashCollected')}</td><td class="text-end amt">${f('CashRefunds')}</td>
            <td class="text-end amt">${f('PettyReplenished')}</td><td class="text-end amt">${f('PettyExpenses')}</td><td class="text-end amt">${f('FloatReturned')}</td><td class="text-end amt">${f('NetCash')}</td></tr>` : '');
    }

    // ── petty cash (common) ──
    function renderPetty() {
        const counters = data.counters || [], moves = data.petty || [];
        $('#pettyCounters').html(counters.length ? counters.map(c => {
            const pct = n2(c.FloatAmount) ? Math.max(0, Math.min(100, n2(c.Balance) * 100 / n2(c.FloatAmount))) : 0;
            return `<div class="mb-2"><div class="d-flex justify-content-between fs-8"><span class="fw-semibold">${esc(c.CounterName)}</span>
                    <span>${money(c.Balance)} <span class="text-muted">of ${money(c.FloatAmount)}</span></span></div>
                <div class="progress" style="height:5px;"><div class="progress-bar ${c.IsLow ? 'bg-danger' : 'bg-success'}" style="width:${pct.toFixed(0)}%"></div></div>
                <div class="text-muted fs-9 text-end">${n2(c.ToReplenish) ? money(c.ToReplenish) + ' to replenish' : 'full'}${c.IsLow ? ' · <span class="text-danger">low balance</span>' : ''}</div></div>`;
        }).join('') : '<div class="text-muted fs-8">No petty cash counter at this branch.</div>');
        $('#pettyMoves').html(moves.length ? '<div class="text-muted fs-9 mb-1">Movements in this period</div>' + moves.map(m => {
            const eff = n2(m.CashEffect);
            return `<div class="d-flex justify-content-between border-top py-1 gap-2">
                <div><span class="fw-semibold">${esc(m.Movement)}</span> <span class="text-muted">${esc(m.CounterName || '')} · ${fmtD(m.TxnDate)}${m.VoucherNo ? ' · ' + esc(m.VoucherNo) : ''}</span>
                    ${m.PayeeName || m.Detail ? `<div class="text-muted fs-9">${esc([m.PayeeName, m.Detail].filter(Boolean).join(' · '))}</div>` : ''}
                    ${seeAll ? `<div class="text-muted fs-9">by ${esc(m.PersonName || '')}</div>` : ''}</div>
                <div class="text-end text-nowrap">${money(m.Amount)}<div class="fs-9 ${eff < 0 ? 'text-danger' : 'text-success'}">${eff < 0 ? '&minus;' : '+'} cash to hand over</div></div></div>`;
        }).join('') : '<div class="text-muted fs-9">No petty cash movement in this period.</div>');
    }

    // ── tables ──
    const printCell = r => `<td class="text-center no-print">${r.PrintUrl ? `<a class="btn btn-sm btn-outline-primary py-0 px-2" target="_blank" title="Print bill" href="${esc(r.PrintUrl)}"><i class="bi bi-printer"></i></a>` : ''}</td>`;
    const entityBadge = r => `<span class="badge border" style="color:${colorOf(r.EntityCode)};border-color:${colorOf(r.EntityCode)} !important;background:#fff">${esc(r.EntityTitle || r.EntityCode)}</span>`;
    function renderTable() {
        $('#lblCount').text(view.length);
        $('#lblShown').text(view.length < (data.receipts || []).length ? `${view.length} of ${(data.receipts || []).length} shown (payment mode / search)` : '');
        $('#tblReceipts tbody').html(view.length ? view.map((r, i) => {
            const ct = cancelText(r);
            return `<tr class="${ct === 'Bill cancelled' ? 'row-cancelled' : ''}">
            <td class="ps-3 text-muted">${i + 1}</td><td class="rcpt-no">${esc(r.ReceiptNo || '')}</td><td class="text-nowrap">${fmtDT(r.ReceiptDate)}</td>
            <td>${entityBadge(r)}</td>
            <td><span class="fw-semibold">${esc(r.BillNo)}</span><div class="text-muted fs-9">${esc(r.TokenNo || '')}${r.BillDate ? ' · ' + fmtD(r.BillDate) : ''}</div></td>
            <td>${esc(r.PatientName)}<div class="text-muted fs-9">${esc(r.PatientCode || '')}${r.PhoneNumber ? ' · ' + esc(r.PhoneNumber) : ''}</div></td>
            <td>${esc(r.DoctorName || r.PartnerName || '—')}</td>
            <td>${esc(r.PaymentMode)}${r.PaymentReference ? `<div class="text-muted fs-9">${esc(r.PaymentReference)}</div>` : ''}</td>
            <td class="text-end amt fw-semibold text-success">${money(r.PaidAmount)}</td>
            <td class="text-end amt">${money(r.BillNetAmount)}</td><td class="text-end amt">${money(r.BillBalanceDue)}</td>
            <td><span class="badge ${r.PaymentStatus === 'P' ? 'bg-success-subtle text-success' : 'bg-warning-subtle text-warning-emphasis'} border">${statusText(r.PaymentStatus)}</span>
                ${ct ? `<div><span class="badge ${ct === 'Bill cancelled' ? 'bg-danger' : 'bg-warning-subtle text-warning-emphasis border'}">${ct}</span></div>` : ''}</td>
            ${seeAll ? `<td>${esc(r.PersonName || '')}</td>` : ''}${printCell(r)}</tr>`;
        }).join('') : `<tr><td colspan="${seeAll ? 14 : 13}" class="text-muted text-center py-4">No money receipt in this period.</td></tr>`);
        $('#tblReceipts tfoot').html(view.length ? `<tr><td colspan="8" class="text-end">Total (${view.length} receipts)</td><td class="text-end amt text-success">${money(sum(view, 'PaidAmount'))}</td><td colspan="${seeAll ? 5 : 4}"></td></tr>` : '');
    }
    function renderRefunds() {
        const list = data.refunds || [];
        $('#refundCard').toggleClass('d-none', !list.length);
        $('#lblRefundCount').text(list.length);
        $('#tblRefunds tbody').html(list.map((r, i) => `<tr><td class="ps-3 text-muted">${i + 1}</td><td class="text-nowrap">${fmtDT(r.RefundDate)}</td><td>${entityBadge(r)}</td>
            <td class="fw-semibold">${esc(r.BillNo)}</td><td>${esc(r.PatientName || '')}<div class="text-muted fs-9">${esc(r.PatientCode || '')}</div></td>
            <td>${esc(r.RefundMode)}${r.IsCash ? ' <span class="badge bg-danger-subtle text-danger border">cash</span>' : ''}</td><td>${esc(r.Reference || '')}</td>
            <td class="text-end amt text-danger">&minus; ${money(r.RefundAmount)}</td>${seeAll ? `<td>${esc(r.PersonName || '')}</td>` : ''}${printCell(r)}</tr>`).join(''));
        $('#tblRefunds tfoot').html(list.length ? `<tr><td colspan="7" class="text-end">Total</td><td class="text-end amt text-danger">&minus; ${money(sum(list, 'RefundAmount'))}</td><td colspan="${seeAll ? 2 : 1}"></td></tr>` : '');
    }

    // ── exports ──
    const fileBase = () => `Consolidated_Collection_${$('#txtFrom').val()}_to_${$('#txtTo').val()}`;
    const receiptRows = () => view.map((r, i) => ({ '#': i + 1, 'Receipt No': r.ReceiptNo, 'Receipt Date': fmtDT(r.ReceiptDate), 'Entity': r.EntityTitle,
        'Bill No': r.BillNo, 'Token': r.TokenNo || '', 'Patient': r.PatientName, 'Patient ID': r.PatientCode || '', 'Mobile': r.PhoneNumber || '',
        'Doctor / Partner': r.DoctorName || r.PartnerName || '', 'Payment Mode': r.PaymentMode, 'Reference': r.PaymentReference || '',
        'Amount Collected': n2(r.PaidAmount), 'Bill Net': n2(r.BillNetAmount), 'Balance': n2(r.BillBalanceDue), 'Status': statusText(r.PaymentStatus) + (cancelText(r) ? ' (' + cancelText(r) + ')' : ''),
        'Collected By': r.PersonName || '' }));
    const peopleRows = () => (data.people || []).map(p => ({ 'Person': p.PersonName, 'Cash Collected': n2(p.CashCollected), 'Cash Refunds': n2(p.CashRefunds),
        'Petty Replenished': n2(p.PettyReplenished), 'Petty Expenses': n2(p.PettyExpenses), 'Float Returned': n2(p.FloatReturned), 'Net Cash to Hand Over': n2(p.NetCash) }));
    const entityRows = () => (data.entities || []).filter(e => selected.has(e.EntityCode)).map(e => ({ 'Entity': e.Title, 'Receipts': e.Receipts, 'Amount': n2(e.Amount), 'Cash': n2(e.CashAmount), 'Refunds': n2(e.Refunds) }));
    function handoverRows() {
        const t = (data.total || [])[0] || {};
        return (data.handover || []).map(h => ({ 'Line': h.Title, 'Cash Collected': n2(h.CashCollected), 'Cash Refunds Paid': n2(h.CashRefunds), 'Amount': n2(h.NetCash) }))
            .concat([{ 'Line': 'Cash of the entities', 'Cash Collected': n2(t.CashCollected), 'Cash Refunds Paid': n2(t.CashRefunds), 'Amount': n2(t.CashCollected) - n2(t.CashRefunds) },
                     { 'Line': '+ Petty cash replenished', 'Amount': n2(t.PettyReplenished) }, { 'Line': '- Petty expenses', 'Amount': -n2(t.PettyExpenses) },
                     { 'Line': '- Float returned', 'Amount': -n2(t.FloatReturned) }, { 'Line': 'Net cash to hand over', 'Amount': n2(t.NetCash) }]);
    }
    const pettyRows = () => (data.petty || []).map(m => ({ 'Date': fmtD(m.TxnDate), 'Movement': m.Movement, 'Counter': m.CounterName || '', 'Voucher No': m.VoucherNo || '',
        'Amount': n2(m.Amount), 'Cash to Hand Over': n2(m.CashEffect) < 0 ? 'Less' : 'Add', 'Payee / Detail': [m.PayeeName, m.Detail].filter(Boolean).join(' · '), 'By': m.PersonName || '' }));
    const refundRows = () => (data.refunds || []).map((r, i) => ({ '#': i + 1, 'Refund Date': fmtDT(r.RefundDate), 'Entity': r.EntityTitle, 'Bill No': r.BillNo,
        'Patient': r.PatientName || '', 'Mode': r.RefundMode, 'Reference': r.Reference || '', 'Refund': n2(r.RefundAmount), 'Paid By': r.PersonName || '' }));

    $('#btnExcel').on('click', function () {
        const wb = XLSX.utils.book_new();
        const add = (name, rows, total) => { if (rows.length) XLSX.utils.book_append_sheet(wb, XLSX.utils.json_to_sheet(total ? rows.concat([total]) : rows), name); };
        const rc = receiptRows();
        add('Receipts', rc, { 'Payment Mode': 'TOTAL', 'Amount Collected': sum(rc, 'Amount Collected') });
        add('By Entity', entityRows(), null);
        add('Cash Hand-over', handoverRows(), null);
        if (seeAll && !$('#selUser').val()) add('By Person', peopleRows(), null);
        add('Petty Cash', pettyRows(), null);
        const rf = refundRows(); add('Refunds', rf, { 'Reference': 'TOTAL', 'Refund': sum(rf, 'Refund') });
        if (!wb.SheetNames.length) return;
        XLSX.writeFile(wb, fileBase() + '.xlsx');
    });

    $('#btnPdf').on('click', function () {
        const { jsPDF } = window.jspdf; const doc = new jsPDF({ orientation: 'landscape', unit: 'pt', format: 'a4' });
        const rs = v => (window.emrPdfSymbol ?? 'Rs. ') + n2(v).toLocaleString((window.emrCurrency?.culture ?? 'en-IN'), { minimumFractionDigits: (window.emrCurrency?.decimals ?? 2), maximumFractionDigits: (window.emrCurrency?.decimals ?? 2) });
        const base = { styles: { fontSize: 7.5, cellPadding: 3 }, headStyles: { fillColor: [15, 118, 110] },
                       footStyles: { fillColor: [241, 245, 249], textColor: 20, fontStyle: 'bold' }, margin: { left: 40, right: 40 } };
        let y = 66;
        const section = (title, head, body, foot, right) => {
            if (!body.length) return;
            if (y > doc.internal.pageSize.getHeight() - 80) { doc.addPage(); y = 40; }
            doc.setFontSize(10.5); doc.setTextColor(15, 118, 110); doc.text(title, 40, y); doc.setTextColor(20);
            const cs = {}; (right || []).forEach(c => cs[c] = { halign: 'right' });
            doc.autoTable(Object.assign({}, base, { startY: y + 6, head: [head], body, foot: foot ? [foot] : undefined, columnStyles: cs }));
            y = doc.lastAutoTable.finalY + 24;
        };
        const t = (data.total || [])[0] || {};
        doc.setFontSize(13); doc.text('Consolidated Collection Register', 40, 36);
        doc.setFontSize(9);
        doc.text(`${((data.meta || [])[0] || {}).UserName || me}${branchName ? '   Branch: ' + branchName : ''}   Period: ${$('#lblRange').text()}   Entities: ${(data.handover || []).map(h => h.Title).join(', ')}`, 40, 52);
        section('Cash hand-over', ['Line', 'Cash Collected', 'Cash Refunds Paid', 'Amount'],
            handoverRows().map(r => [r['Line'], r['Cash Collected'] === undefined ? '' : rs(r['Cash Collected']), r['Cash Refunds Paid'] === undefined ? '' : rs(r['Cash Refunds Paid']), rs(r['Amount'])]),
            null, [1, 2, 3]);
        if (seeAll && !$('#selUser').val())
            section('Cash hand-over by person', ['Person', 'Cash Collected', 'Cash Refunds', 'Petty Replenished', 'Petty Expenses', 'Float Returned', 'Net Cash'],
                peopleRows().map(r => [r['Person'], rs(r['Cash Collected']), rs(r['Cash Refunds']), rs(r['Petty Replenished']), rs(r['Petty Expenses']), rs(r['Float Returned']), rs(r['Net Cash to Hand Over'])]),
                null, [1, 2, 3, 4, 5, 6]);
        section('Money receipts', ['#', 'Receipt No', 'Receipt Date', 'Entity', 'Bill No', 'Patient', 'Mode', 'Collected', 'Bill Net', 'Balance', 'Status'],
            view.map((r, i) => [i + 1, r.ReceiptNo || '', fmtDT(r.ReceiptDate), r.EntityTitle, (r.BillNo || '') + (r.TokenNo ? '\n' + r.TokenNo : ''),
                (r.PatientName || '') + '\n' + (r.PatientCode || ''), r.PaymentMode + (r.PaymentReference ? '\n' + r.PaymentReference : ''),
                rs(r.PaidAmount), rs(r.BillNetAmount), rs(r.BillBalanceDue), statusText(r.PaymentStatus) + (cancelText(r) ? ' (' + cancelText(r) + ')' : '')]),
            ['', '', '', '', '', '', 'TOTAL', rs(sum(view, 'PaidAmount')), '', '', ''], [7, 8, 9]);
        section('Petty cash (common to all entities)', ['Date', 'Movement', 'Counter', 'Voucher No', 'Amount', 'Cash to Hand Over', 'Payee / Detail'],
            pettyRows().map(r => [r['Date'], r['Movement'], r['Counter'], r['Voucher No'], rs(r['Amount']), r['Cash to Hand Over'], r['Payee / Detail']]), null, [4]);
        const rf = data.refunds || [];
        section('Refunds paid', ['#', 'Refund Date', 'Entity', 'Bill No', 'Patient', 'Mode', 'Reference', 'Refund'],
            rf.map((r, i) => [i + 1, fmtDT(r.RefundDate), r.EntityTitle, r.BillNo, r.PatientName || '', r.RefundMode, r.Reference || '', rs(r.RefundAmount)]),
            ['', '', '', '', '', '', 'TOTAL', rs(sum(rf, 'RefundAmount'))], [7]);
        doc.setFontSize(9); doc.text(`Net cash to hand over: ${rs(t.NetCash)}`, 40, Math.min(y, doc.internal.pageSize.getHeight() - 30));
        doc.save(fileBase() + '.pdf');
    });

    $('#btnPrint').on('click', () => window.print());

    // ── events ──
    $('.btn-quick').on('click', function () { setRange($(this).data('range')); load(); });
    $('#txtFrom, #txtTo').on('change', function () {
        $('.btn-quick').removeClass('active');
        if ($('#txtFrom').val() && $('#txtTo').val() && $('#txtTo').val() < $('#txtFrom').val()) $('#txtTo').val($('#txtFrom').val());
        load();
    });
    $('#entityChips').on('click', '.cc-chip', function () { toggleEntity(this.dataset.code); })
                     .on('keydown', '.cc-chip', function (e) { if (e.key === ' ' || e.key === 'Enter') { e.preventDefault(); toggleEntity(this.dataset.code); } });
    $('#selMode').on('change', applyFilters);
    $('#selUser').on('change', load);
    $('#txtSearch').on('input', applyFilters);
    $('#btnApply').on('click', load);
    $('#btnReset').on('click', function () { selected = null; $('#selMode').val(''); $('#selUser').val(''); $('#txtSearch').val(''); setRange('today'); load(); });

    setRange('today');
    load();
})();
