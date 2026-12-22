/*
 * Reports > LAB > Owner MIS & Test Revenue (LF-18). Moved out of Views/Reports/LabOwnerMis.cshtml.
 * The page frame (#misWrap) gives data-url (GetLabOwnerMisData) and data-branch; money uses window.emrCurrency (CLAUDE.md).
 * Each "Revenue by" tab has its own "at a glance" strip (#misGlance) worked out from the rows the table shows (filter included);
 * on a phone the table rows are drawn as cards (.mis-cards), on a tablet the table scrolls with its name column held.
 */
(function () {
    'use strict';
    const wrap = document.getElementById('misWrap');
    if (!wrap) return;
    // Excel / PDF libraries are fetched on the first export click, not with the page
    EmrExportLibs.guard('#btnExcel', 'excel'); EmrExportLibs.guard('#btnPdf', 'pdf');
    const dataUrl = wrap.dataset.url;
    const branchName = wrap.dataset.branch || '';
    const palette = ['#0f766e', '#2563eb', '#d97706', '#7c3aed', '#db2777', '#0891b2', '#65a30d', '#b91c1c', '#475569'];
    const TAB_KEY = 'labOwnerMis.tab';

    // the company's currency (CLAUDE.md): symbol, culture and decimals from _Layout
    const cur = window.emrCurrency || {};
    const SYM = (window.emrCurrency?.symbol ?? '₹');
    const CULTURE = cur.culture || undefined;
    const DEC = Number.isInteger(cur.decimals) ? cur.decimals : 2;
    const withSym = (neg, s) => (neg ? '−' : '') + (cur.symbolAfter ? s + ' ' + SYM : SYM + s);

    let data = null, scope = 'branch', loadSeq = 0, chTrend = null;
    const sortState = {};

    const pad = n => String(n).padStart(2, '0');
    const iso = d => d.getFullYear() + '-' + pad(d.getMonth() + 1) + '-' + pad(d.getDate());
    const N = v => Number(v) || 0;
    const money = n => withSym(N(n) < 0, Math.abs(N(n)).toLocaleString(CULTURE, { minimumFractionDigits: DEC, maximumFractionDigits: DEC }));
    const money0 = n => withSym(Math.round(N(n)) < 0, Math.abs(Math.round(N(n))).toLocaleString(CULTURE));
    const num = n => N(n).toLocaleString(CULTURE);
    const pct = (a, b) => N(b) > 0 ? (N(a) * 100 / N(b)) : null;
    const pctText = v => v === null || v === undefined || isNaN(v) ? '—' : v.toFixed(1) + '%';
    const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
    const fmtD = s => { if (!s) return ''; const d = new Date(s); return isNaN(d) ? '' : d.toLocaleDateString('en-GB', { day: '2-digit', month: 'short', year: 'numeric' }); };
    const sum = (list, k) => list.reduce((t, r) => t + N(r[k]), 0);
    const store = {
        get: k => { try { return sessionStorage.getItem(k); } catch { return null; } },
        set: (k, v) => { try { sessionStorage.setItem(k, v); } catch { /* private window: the page works without it */ } }
    };

    // growth against the previous period of the same length
    function chip(curV, prev) {
        if (N(prev) <= 0) return N(curV) > 0 ? '<span class="chip flat" title="Nothing in the previous period">new</span>' : '';
        const g = (N(curV) - N(prev)) * 100 / N(prev);
        const cls = g > 0.05 ? 'up' : (g < -0.05 ? 'down' : 'flat');
        const ico = g > 0.05 ? 'bi-arrow-up-short' : (g < -0.05 ? 'bi-arrow-down-short' : 'bi-dash');
        return `<span class="chip ${cls}" title="Previous period: ${esc(String(prev))}"><i class="bi ${ico}"></i>${Math.abs(g).toFixed(1)}%</span>`;
    }

    function setRange(range) {
        const t = new Date(); let f = new Date(t), to = new Date(t);
        if (range === 'week') { f.setDate(t.getDate() - 6); }
        else if (range === 'month') { f = new Date(t.getFullYear(), t.getMonth(), 1); }
        else if (range === 'lastmonth') { f = new Date(t.getFullYear(), t.getMonth() - 1, 1); to = new Date(t.getFullYear(), t.getMonth(), 0); }
        else if (range === 'quarter') { f = new Date(t.getFullYear(), t.getMonth() - 2, 1); }
        else if (range === 'fy') { f = new Date(t.getMonth() >= 3 ? t.getFullYear() : t.getFullYear() - 1, 3, 1); }
        $('#txtFrom').val(iso(f)); $('#txtTo').val(iso(to));
        $('.btn-quick').removeClass('active').filter(`[data-range="${range}"]`).addClass('active');
    }

    function load() {
        const seq = ++loadSeq;
        const from = $('#txtFrom').val(), to = $('#txtTo').val();
        if (!from || !to) return;
        $('#stateError').addClass('d-none');
        // the page frame shows at once with shimmer over its three zones: widgets, graphs, lists
        $('#misBody').removeClass('d-none');
        const sk = shimmerZones(); EmrShimmer.on(sk.kpis); EmrShimmer.on(sk.graphs); EmrShimmer.on(sk.lists);
        $('#btnExcel, #btnPdf, #btnPrint').prop('disabled', true);
        $('#lblRange').text(fmtD(from) + (from === to ? '' : ' – ' + fmtD(to)));
        $.get(dataUrl, { fromDate: from, toDate: to, scope: scope })
            .done(function (res) {
                if (seq !== loadSeq) return;
                if (!res || !res.success) { clearShimmer(sk); $('#stateError').text(res?.message || 'Unable to load the report.').removeClass('d-none'); return; }
                data = res.data || {};
                // one paint each, in reading order: widgets, then the graphs, then the lists
                EmrShimmer.stage([
                    () => { renderWidgets(); EmrShimmer.off(sk.kpis); },
                    () => { renderGraphs(); EmrShimmer.off(sk.graphs); },
                    () => { renderLists(); EmrShimmer.off(sk.lists); $('#btnExcel, #btnPdf, #btnPrint').prop('disabled', false); }
                ], () => seq === loadSeq);
            })
            .fail(function (xhr) {
                if (seq !== loadSeq) return;
                clearShimmer(sk);
                $('#stateError').text(xhr.status === 403 ? 'You do not have access to this report.' : 'Server error while loading the report. Please try again.').removeClass('d-none');
            });
    }

    const S = () => (data.summary && data.summary[0]) || {};

    function renderWidgets() {
        const s = S();
        $('#lblScope').text(scope === 'all' ? `All my branches (${num(s.BranchCount)})` : (branchName ? 'Branch ' + branchName : 'This branch'));
        $('#lblPrev').html(s.PrevFrom ? `<span class="fs-9">&middot; compared with ${esc(fmtD(s.PrevFrom))} – ${esc(fmtD(s.PrevTo))}</span>` : '');
        renderKpis(s);
    }
    function renderGraphs() { const s = S(); renderBridge(s); renderTrend(); renderModes(); renderQuality(s); renderCollection(s); renderAgeing(); }
    function renderLists() { Object.keys(tables).forEach(renderTable); renderTabCounts(); renderGlance(); }

    // the cards of the page by zone: KPI cards, the card holding the ranking tables, and everything else (graphs and panels)
    function shimmerZones() {
        const cards = Array.from(document.querySelectorAll('#misBody .cr-card'));
        const kpis = cards.filter(c => c.classList.contains('cr-kpi'));
        const lists = cards.filter(c => c.querySelector('table[data-section]'));
        return { kpis, lists, graphs: cards.filter(c => !kpis.includes(c) && !lists.includes(c)) };
    }
    function clearShimmer(sk) {
        EmrShimmer.off(sk.kpis); EmrShimmer.off(sk.graphs); EmrShimmer.off(sk.lists);
        if (!data) $('#misBody').addClass('d-none');   // nothing loaded yet: do not leave an empty frame behind an error
    }

    // 2252: cost of the bills of the period = BOM material (actual + not run yet) + collection kits
    const costOf = s => N(s.MaterialActual) + N(s.MaterialPending) + N(s.KitCost);
    const profitOf = s => N(s.NetRevenue) - costOf(s);
    function renderKpis(s) {
        $('#kNet').text(money0(s.NetRevenue)); $('#gNet').html(chip(s.NetRevenue, s.PrevNetRevenue));
        $('#kNetSplit').text(`B2C ${money0(s.B2CRevenue)} · B2B ${money0(s.B2BRevenue)}`);
        $('#kBills').text(num(s.BillCount)); $('#gBills').html(chip(s.BillCount, s.PrevBillCount));
        $('#kBillSplit').text(`${num(s.B2CBills)} B2C · ${num(s.B2BBills)} B2B`);
        $('#kPatients').text(num(s.PatientCount)); $('#gPatients').html(chip(s.PatientCount, s.PrevPatientCount));
        $('#kTests').text(`${num(s.TestCount)} tests billed`);
        $('#kAvg').text(money0(N(s.BillCount) ? N(s.NetRevenue) / N(s.BillCount) : 0));
        $('#kAvgSub').text(`${(N(s.BillCount) ? N(s.TestCount) / N(s.BillCount) : 0).toFixed(1)} tests per bill`);
        $('#kCollected').text(money0(s.Collected)); $('#gCollected').html(chip(s.Collected, s.PrevCollected));
        $('#kWallet').text(N(s.PaidFromWallet) > 0 ? `+ ${money0(s.PaidFromWallet)} from wallets` : 'receipts in the period');
        $('#kOutstanding').text(money0(s.OutstandingNow));
        const cost = costOf(s), profit = profitOf(s);
        $('#kProfit').text(money0(profit)).toggleClass('text-danger', profit < 0);
        $('#kProfitSub').text(`${pctText(pct(profit, s.NetRevenue))} margin · cost ${money0(cost)}`);
        const ag = data.ageing || [];
        $('#kOutSub').text(`${num(sum(ag, 'Bills'))} open bill(s)`);
    }

    function renderBridge(s) {
        const gross = N(s.GrossAmount), disc = N(s.DiscountAmount), margin = N(s.PartnerMargin);
        const lineNet = gross - disc - margin, max = Math.max(gross, 1);
        const rows = [
            { label: 'MRP value of tests', v: gross, color: '#94a3b8', sub: `${num(s.TestCount)} tests` },
            { label: 'Discount to patients', v: -disc, color: '#db2777', sub: pctText(pct(disc, gross)) + ' of MRP' },
            { label: 'Partner margin (B2B)', v: -margin, color: '#7c3aed', sub: pctText(pct(margin, gross)) + ' of MRP' },
            { label: 'Net revenue', v: lineNet, color: '#0f766e', sub: pctText(pct(lineNet, gross)) + ' realised' },
            // 2252: cost from BOM consumption
            { label: 'Material consumed (BOM)', v: -N(s.MaterialActual), color: '#b45309', sub: `${num(s.TestRuns)} run(s)` + (N(s.Reruns) ? ` · ${num(s.Reruns)} re-run(s)` : '') },
            { label: 'Material, tests not run yet', v: -N(s.MaterialPending), color: '#f59e0b', sub: `${num(s.PendingTests)} test(s) · estimated at current BOM` },
            { label: 'Collection kits', v: -N(s.KitCost), color: '#0e7490', sub: 'estimated · one kit per sample type' },
            { label: 'Gross profit', v: profitOf(s), color: '#15803d', sub: pctText(pct(profitOf(s), lineNet)) + ' of net revenue' }
        ];
        $('#bridge').html(rows.map(r => `<div class="bridge-row">
            <div><div class="fw-semibold">${r.label}</div><div class="fs-9 text-muted">${r.sub}</div></div>
            <div class="bridge-bar"><span style="width:${Math.min(100, Math.abs(r.v) * 100 / max).toFixed(1)}%;background:${r.color}"></span></div>
            <div class="text-end amt fw-bold ${r.v < 0 ? 'neg' : ''}">${r.v < 0 ? '− ' : ''}${money0(Math.abs(r.v))}</div></div>`).join(''));
        const notes = [];
        if (N(s.CancelledBills) > 0 || N(s.CancelledAmount) > 0) notes.push(`${num(s.CancelledBills)} bill(s) fully cancelled · ${money0(s.CancelledAmount)} cancelled in the period (not in revenue)`);
        if (N(s.Refunds) > 0) notes.push(`${money0(s.Refunds)} refunded`);
        if (N(s.NoBomTests) > 0) notes.push(`${num(s.NoBomTests)} in-house test(s) without a BOM carry no material cost`);
        $('#bridgeNote').html((notes.length ? '<i class="bi bi-info-circle me-1"></i>' + esc(notes.join(' · ')) + '<br>' : '')
            + 'Partner margin = MRP − the partner\'s contract rate. Cost follows the bill: consumption of these bills, wherever it was run; '
            + `consumption recorded in the period at ${esc(scope === 'all' ? 'these branches' : 'this branch')}: ${money0(s.ConsumedInPeriod)} (BOM Consumption Register).`);
    }

    function renderTrend() {
        const rows = data.trend || [];
        const byMonth = rows.length && rows[0].ByMonth;
        $('#lblTrend').html(`<i class="bi bi-bar-chart me-1"></i>Billed vs collected (${byMonth ? 'monthly' : 'daily'})`);
        const labels = rows.map(r => byMonth ? new Date(r.Bucket + '-01').toLocaleDateString('en-GB', { month: 'short', year: '2-digit' })
                                             : new Date(r.Bucket).toLocaleDateString('en-GB', { day: '2-digit', month: 'short' }));
        if (chTrend) chTrend.destroy();
        chTrend = new Chart(document.getElementById('chTrend'), {
            type: 'bar',
            data: { labels, datasets: [
                { type: 'bar', label: 'Billed', data: rows.map(r => N(r.Billed)), backgroundColor: '#0f766e', borderRadius: 3, maxBarThickness: 40, order: 2 },
                { type: 'line', label: 'Collected', data: rows.map(r => N(r.Collected)), borderColor: '#d97706', backgroundColor: '#d97706', pointRadius: 2, tension: .3, order: 1 }
            ] },
            options: { maintainAspectRatio: false, plugins: { legend: { display: false },
                       tooltip: { callbacks: { label: c => `${c.dataset.label}: ${money(c.parsed.y)}` } } },
                       scales: { x: { grid: { display: false }, ticks: { font: { size: 10 }, maxRotation: 0, autoSkip: true } },
                                 y: { ticks: { font: { size: 10 }, callback: v => withSym(v < 0, Math.abs(Number(v)).toLocaleString(CULTURE)) } } } }
        });
    }

    function renderModes() {
        const rows = data.modes || [], total = sum(rows, 'Amount');
        $('#modeList').html(rows.length ? rows.map((r, i) => `<div class="list-row"><span class="dot" style="background:${palette[i % palette.length]}"></span>
            <div class="flex-grow-1"><div class="d-flex justify-content-between gap-2"><span>${esc(r.Mode)} <span class="text-muted fs-9">(${num(r.Receipts)})</span></span>
            <span class="amt fw-semibold">${money0(r.Amount)}</span></div><div class="mini-bar"><span style="width:${(pct(r.Amount, total) || 0).toFixed(1)}%;background:${palette[i % palette.length]}"></span></div></div></div>`).join('')
            : '<div class="text-muted fs-8">No receipts in the period.</div>');
    }

    function renderQuality(s) {
        const tat = pct(s.TatWithin, s.TatTests);
        $('#qTat').text(pctText(tat)).toggleClass('text-danger', tat !== null && tat < 80).toggleClass('text-success', tat !== null && tat >= 95);
        $('#qTatSub').text(`${num(s.TatWithin)} of ${num(s.TatTests)} reports`);
        $('#qAvg').text(s.TatAvgHours == null ? '—' : N(s.TatAvgHours).toFixed(1) + ' h');
        const rej = pct(s.SpecimensRejected, s.SpecimensCollected);
        $('#qRej').text(pctText(rej));
        $('#qRejSub').text(`${num(s.SpecimensRejected)} rejected · ${num(s.SpecimensRecollect)} re-collect of ${num(s.SpecimensCollected)} specimens`);
        const rep = pct(s.Retests, s.ReportsApproved);
        $('#qRep').text(pctText(rep));
        $('#qRepSub').text(`${num(s.Retests)} retest(s) / ${num(s.ReportsApproved)} reports`);
        const rows = data.quality || [];
        $('#reasonList').html(rows.length ? rows.map(r => `<div class="list-row"><i class="bi bi-exclamation-triangle text-warning"></i>
            <span class="flex-grow-1">${esc(r.Reason)}</span>
            ${N(r.Rejected) ? `<span class="badge bg-danger-subtle text-danger border">${num(r.Rejected)} rejected</span>` : ''}
            ${N(r.Recollect) ? `<span class="badge bg-warning-subtle text-warning-emphasis border">${num(r.Recollect)} re-collect</span>` : ''}</div>`).join('')
            : '<div class="text-muted">No specimen rejected or sent for re-collection in the period.</div>');
    }

    function renderCollection(s) {
        const billed = N(s.NetRevenue), onBills = N(s.CollectedOnPeriodBills);
        const eff = pct(onBills, billed);
        const row = (label, v, sub, cls) => `<div class="list-row"><div class="flex-grow-1"><div>${label}</div>${sub ? `<div class="fs-9 text-muted">${sub}</div>` : ''}</div>
            <span class="amt fw-bold ${cls || ''}">${v}</span></div>`;
        $('#collList').html(
            `<div class="mb-2"><div class="d-flex justify-content-between fs-8"><span class="fw-semibold">Collection efficiency</span><span class="fw-bold">${pctText(eff)}</span></div>
             <div class="mini-bar" style="height:8px"><span style="width:${Math.min(100, eff || 0).toFixed(1)}%;background:${(eff || 0) >= 95 ? '#15803d' : '#d97706'}"></span></div>
             <div class="fs-9 text-muted mt-1">paid so far on the bills of the period</div></div>` +
            row('Billed (net)', money0(billed), `${num(s.BillCount)} bills`) +
            row('Paid on these bills', money0(onBills), 'any date, wallet included') +
            row('Still due on these bills', money0(s.PeriodBillsDue), '', N(s.PeriodBillsDue) > 0 ? 'text-danger' : '') +
            row('Receipts in the period', money0(s.Collected), 'cash, card, UPI… (old bills too)') +
            row('Paid from partner wallets', money0(s.PaidFromWallet), 'top-ups were received earlier') +
            row('Refunds paid out', money0(s.Refunds), '', N(s.Refunds) > 0 ? 'neg' : ''));
    }

    function renderAgeing() {
        const rows = data.ageing || [];
        const draw = (seg, buckets, colors) => {
            const list = rows.filter(r => r.Segment === seg);
            $('#age' + seg).html(buckets.map((b, i) => { const r = list.find(x => x.Bucket === b) || {};
                return `<div class="age-cell" style="border-top:3px solid ${colors[i]}"><div class="a-b">${b} days</div>
                    <div class="a-v amt">${money0(r.Due)}</div><div class="a-n">${num(r.Bills)} bill(s)</div></div>`; }).join(''));
            $('#age' + seg + 'Total').text(list.length ? `· ${money0(sum(list, 'Due'))} in ${num(sum(list, 'Bills'))} bill(s)` : '· nothing due');
        };
        draw('B2C', ['0-2', '3-7', '8-30', '30+'], ['#65a30d', '#d97706', '#ea580c', '#b91c1c']);
        draw('B2B', ['0-30', '31-60', '61-90', '90+'], ['#65a30d', '#d97706', '#ea580c', '#b91c1c']);
    }

    // ── sortable tables (and their phone cards) ─────────────────────────────
    // card: the row as a phone card - title, meta line, the main figure and the stats shown up front; every other column under "More"
    const m = (k, label) => ({ k, label, money: true });
    const n = (k, label) => ({ k, label, num: true });
    const tables = {
        tests: { sort: 'Net', share: 'Net', name: 'TestName', cols: [
            { k: 'TestCode', label: 'Code', code: true }, { k: 'TestName', label: 'Test / profile / package' }, { k: 'Kind', label: 'Type', badge: true },
            { k: 'Department', label: 'Department' }, n('Tests', 'Tests'), n('B2CTests', 'B2C'), n('B2BTests', 'B2B'),
            m('Gross', 'MRP value'), m('Discount', 'Discount'), m('PartnerMargin', 'Partner margin'), m('Net', 'Net revenue'), m('AvgRealised', 'Avg / test'),
            m('MaterialCost', 'Material cost'), m('Profit', 'Gross profit'), { k: '_gm', label: 'Margin %', calc: r => pct(r.Profit, r.Net), pct: true },
            n('PendingTests', 'Not run yet')],
            card: { meta: ['TestCode', 'Kind', 'Department'], main: 'Net', stats: ['Tests', 'Profit', '_gm', 'Discount', 'MaterialCost', 'AvgRealised'] } },
        departments: { sort: 'Net', share: 'Net', name: 'Department', cols: [
            { k: 'Department', label: 'Department' }, n('Tests', 'Tests'), m('Gross', 'MRP value'), m('Discount', 'Discount'),
            m('PartnerMargin', 'Partner margin'), m('Net', 'Net revenue'), m('MaterialCost', 'Material cost'), m('Profit', 'Gross profit'),
            { k: '_gm', label: 'Margin %', calc: r => pct(r.Profit, r.Net), pct: true }, n('Reported', 'Reports approved'),
            { k: '_tat', label: 'TAT met', calc: r => pct(r.TatWithin, r.TatTests), pct: true }, { k: 'AvgHours', label: 'Avg TAT (h)', dec: 1 }],
            card: { meta: [], main: 'Net', stats: ['Tests', 'Profit', '_gm', '_tat', 'AvgHours', 'Reported'] } },
        doctors: { sort: 'Net', share: 'Net', name: 'Doctor', cols: [
            { k: 'Doctor', label: 'Referring doctor' }, n('Bills', 'Bills'), n('B2CBills', 'B2C'), n('B2BBills', 'B2B'), n('Patients', 'Patients'), n('Tests', 'Tests'),
            m('Net', 'Net revenue'), { k: '_avg', label: 'Avg bill', calc: r => N(r.Bills) ? N(r.Net) / N(r.Bills) : 0, money: true }, m('Due', 'Due'),
            m('Cost', 'Cost'), m('Profit', 'Gross profit'), { k: '_gm', label: 'Margin %', calc: r => pct(r.Profit, r.Net), pct: true }],
            card: { meta: [], main: 'Net', stats: ['Bills', 'Patients', '_avg', 'Due', 'Profit', '_gm'] } },
        partners: { sort: 'Billed', share: 'Billed', name: 'Partner', cols: [
            { k: 'PartnerCode', label: 'Code', code: true }, { k: 'Partner', label: 'B2B partner' }, { k: 'PartnerType', label: 'Type', badge: true },
            n('Bills', 'Bills'), n('Tests', 'Tests'), m('Mrp', 'MRP value'), m('Billed', 'Billed at contract'), m('MarginGiven', 'Margin given'),
            { k: '_mp', label: 'Margin %', calc: r => pct(r.MarginGiven, r.Mrp), pct: true }, m('Collected', 'Collected'), m('Due', 'Due'),
            m('Cost', 'Cost'), m('Profit', 'Gross profit'), { k: '_gm', label: 'Profit %', calc: r => pct(r.Profit, r.Billed), pct: true }],
            card: { meta: ['PartnerCode', 'PartnerType'], main: 'Billed', stats: ['Bills', 'Collected', 'Due', '_mp', 'Profit', '_gm'] } },
        // 2449: by LAB marketing executive (executive on the bill); targets from LAB > Marketing Executive Sales Target, pro-rated
        executives: { sort: 'Net', share: 'Net', name: 'Executive', cols: [
            { k: 'ExecutiveCode', label: 'Code', code: true }, { k: 'Executive', label: 'Marketing executive' }, { k: 'Status', label: 'Status', badge: true },
            n('TaggedDoctors', 'Doctors tagged'), n('Doctors', 'Doctors referring'), n('Bills', 'Bills'), n('B2CBills', 'B2C'), n('B2BBills', 'B2B'),
            n('Patients', 'Patients'), n('Tests', 'Tests'), m('Net', 'Net revenue'),
            { k: '_gr', label: 'Growth', calc: r => N(r.PrevNet) ? (N(r.Net) - N(r.PrevNet)) * 100 / N(r.PrevNet) : null, pct: true },
            m('Target', 'Sales target'), { k: '_ach', label: 'Achieved', calc: r => N(r.Target) ? N(r.Net) * 100 / N(r.Target) : null, pct: true },
            m('Collected', 'Collected'), m('Due', 'Due'), m('Cost', 'Cost'), m('Profit', 'Gross profit'),
            { k: '_gm', label: 'Margin %', calc: r => pct(r.Profit, r.Net), pct: true },
            { k: 'VisitTarget', label: 'Visit target', dec: 0 }, n('Visits', 'Visits done'),
            { k: '_va', label: 'Visits achieved', calc: r => N(r.VisitTarget) ? N(r.Visits) * 100 / N(r.VisitTarget) : null, pct: true }],
            card: { meta: ['ExecutiveCode', 'Status'], main: 'Net', stats: ['Target', '_ach', '_gr', 'Collected', 'Due', 'Visits'] } },
        branches: { sort: 'Net', share: 'Net', name: 'Branch', cols: [
            { k: 'Branch', label: 'Branch' }, n('Bills', 'Bills'), m('Net', 'Net revenue'), m('Collected', 'Collected'), m('Due', 'Due on period bills'),
            m('Cost', 'Cost'), m('Profit', 'Gross profit'), { k: '_gm', label: 'Margin %', calc: r => pct(r.Profit, r.Net), pct: true }],
            card: { meta: [], main: 'Net', stats: ['Bills', 'Collected', 'Due', 'Cost', 'Profit', '_gm'] } },
        // 2252: items consumed for the tests billed in the period
        items: { sort: 'Cost', share: 'Cost', name: 'ItemName', cols: [
            { k: 'ItemCode', label: 'Code', code: true }, { k: 'ItemName', label: 'Item' }, { k: 'Category', label: 'Category', badge: true },
            { k: 'Unit', label: 'Unit' }, n('Runs', 'Test runs'), { k: 'Qty', label: 'Quantity', dec: 2 }, m('Cost', 'Cost')],
            card: { meta: ['ItemCode', 'Category', 'Unit'], main: 'Cost', stats: ['Runs', 'Qty'] } }
    };
    const TAB_SECTION = { tabTests: 'tests', tabDepts: 'departments', tabDoctors: 'doctors', tabPartners: 'partners', tabExecs: 'executives', tabBranches: 'branches', tabItems: 'items' };
    const val = (c, r) => c.calc ? c.calc(r) : r[c.k];
    const colOf = (sec, k) => tables[sec].cols.find(c => c.k === k);
    const isFigure = c => c.money || c.num || c.pct || c.dec !== undefined;
    const fmtVal = (c, v) => {
        if (c.money) return money(v);
        if (c.num) return num(v);
        if (c.pct) return pctText(v);
        if (c.dec !== undefined) return v == null ? '—' : N(v).toFixed(c.dec);
        return v == null || v === '' ? '—' : String(v);
    };

    // rows of a section as the table shows them: filtered by the search box and sorted
    function visibleRows(sec) {
        const def = tables[sec];
        const st = sortState[sec] || (sortState[sec] = { key: def.sort, dir: -1 });
        const q = $('#txtSearch').val().trim().toLowerCase();
        let rows = ((data && data[sec]) || []).filter(r => !q || def.cols.some(c => !c.money && !c.num && String(val(c, r) ?? '').toLowerCase().includes(q)));
        const col = colOf(sec, st.key);
        return rows.slice().sort((a, b) => {
            const x = col ? val(col, a) : a[st.key], y = col ? val(col, b) : b[st.key];
            return (typeof x === 'string' || typeof y === 'string') ? String(x ?? '').localeCompare(String(y ?? '')) * st.dir : (N(x) - N(y)) * st.dir;
        });
    }

    function renderTable(sec) {
        const def = tables[sec], $t = $(`table[data-section="${sec}"]`);
        const st = sortState[sec] || (sortState[sec] = { key: def.sort, dir: -1 });
        const rows = visibleRows(sec);
        const shareTotal = sum(data[sec] || [], def.share);
        const sticky = c => c.k === def.name ? ' sticky-col name-col' : '';
        $t.find('thead').html('<tr><th class="ps-3 no-sort">#</th>' + def.cols.map(c =>
            `<th class="${isFigure(c) ? 'text-end' : ''}${sticky(c)}" data-k="${c.k}">${c.label}${st.key === c.k ? `<span class="sort-ind">${st.dir < 0 ? '▼' : '▲'}</span>` : ''}</th>`).join('') +
            '<th class="no-sort pe-3">Share</th></tr>');
        const cell = (c, r) => {
            const v = val(c, r);
            if (c.money) return `<td class="text-end amt ${N(v) < 0 ? 'neg' : ''}">${money(v)}</td>`;
            if (c.num) return `<td class="text-end num">${num(v)}</td>`;
            if (c.pct) return `<td class="text-end num">${pctText(v)}</td>`;
            if (c.dec !== undefined) return `<td class="text-end num">${v == null ? '—' : N(v).toFixed(c.dec)}</td>`;
            if (c.code) return `<td><span class="code">${esc(v)}</span></td>`;
            if (c.badge) return `<td><span class="badge bg-light text-dark border">${esc(v)}</span></td>`;
            return `<td class="${sticky(c).trim()}">${esc(v)}</td>`;
        };
        $t.find('tbody').html(rows.length ? rows.map((r, i) => {
            const sh = pct(r[def.share], shareTotal) || 0;
            return `<tr><td class="ps-3 text-muted">${i + 1}</td>${def.cols.map(c => cell(c, r)).join('')}
                <td class="pe-3"><div class="share"><div class="mini-bar"><span style="width:${sh.toFixed(1)}%;background:#0f766e"></span></div><span class="fs-9 num">${sh.toFixed(1)}%</span></div></td></tr>`;
        }).join('') : `<tr><td colspan="${def.cols.length + 2}" class="text-center text-muted py-4">Nothing for the selected period.</td></tr>`);
        // totals of the visible rows
        $t.find('tfoot').html(rows.length ? '<tr><td class="ps-3"></td>' + def.cols.map((c, i) => {
            if (c.money && !c.calc && c.k !== 'AvgRealised') return `<td class="text-end amt">${money(sum(rows, c.k))}</td>`;
            if (c.num) return `<td class="text-end num">${num(sum(rows, c.k))}</td>`;
            return i === 0 ? `<td class="${sticky(c).trim()}">Total (${num(rows.length)})</td>` : `<td class="${sticky(c).trim()}"></td>`;
        }).join('') + '<td></td></tr>' : '');
        renderCards(sec, rows, shareTotal);
    }

    // phone: the same rows as cards, with a sort picker (the column headers are not there to tap)
    function renderCards(sec, rows, shareTotal) {
        const def = tables[sec], card = def.card, st = sortState[sec];
        const $box = $(`.mis-cards[data-section="${sec}"]`);
        if (!$box.length) return;
        const sortable = def.cols.filter(isFigure).concat(def.cols.filter(c => c.k === def.name));
        const sortBar = `<div class="mc-sortbar"><span>Sort</span>
            <select class="form-select form-select-sm mc-sort" data-section="${sec}" aria-label="Sort by">${sortable.map(c =>
                `<option value="${c.k}" ${c.k === st.key ? 'selected' : ''}>${esc(c.label)}</option>`).join('')}</select>
            <button type="button" class="btn btn-sm btn-outline-secondary mc-dir" data-section="${sec}" aria-label="Reverse the order">
                <i class="bi ${st.dir < 0 ? 'bi-sort-down' : 'bi-sort-up'}"></i></button>
            <span class="ms-auto">${num(rows.length)} row(s)</span></div>`;
        if (!rows.length) { $box.html(sortBar + '<div class="mc-empty">Nothing for the selected period.</div>'); return; }
        const shown = new Set([def.name, card.main].concat(card.meta, card.stats));
        const stat = (k, r) => { const c = colOf(sec, k); if (!c) return ''; const v = val(c, r);
            return `<div class="mc-stat"><div class="l">${esc(c.label)}</div><div class="v ${c.money && N(v) < 0 ? 'neg' : ''}">${esc(fmtVal(c, v))}</div></div>`; };
        const html = rows.map((r, i) => {
            const mainC = colOf(sec, card.main), sh = pct(r[def.share], shareTotal) || 0;
            const meta = card.meta.map(k => { const c = colOf(sec, k), v = val(c, r); if (v == null || v === '') return '';
                return c.code ? `<span class="code">${esc(v)}</span>` : esc(v); }).filter(Boolean).join(' · ');
            const more = def.cols.filter(c => !shown.has(c.k)).map(c => `<span class="l">${esc(c.label)}</span><span class="v">${esc(fmtVal(c, val(c, r)))}</span>`).join('');
            return `<div class="mc-card"><div class="mc-head"><span class="mc-rank">${i + 1}</span>
                <div class="min-w-0"><div class="mc-title">${esc(r[def.name] || '—')}</div>${meta ? `<div class="mc-meta">${meta}</div>` : ''}</div>
                <div class="mc-main"><div class="l">${esc(mainC.label)}</div><div class="v amt ${N(val(mainC, r)) < 0 ? 'neg' : ''}">${esc(fmtVal(mainC, val(mainC, r)))}</div></div></div>
                <div class="mc-stats">${card.stats.map(k => stat(k, r)).join('')}</div>
                <div class="mc-share"><span>Share</span><div class="mini-bar"><span style="width:${sh.toFixed(1)}%;background:#0f766e"></span></div><span class="num">${sh.toFixed(1)}%</span></div>
                ${more ? `<details><summary>More</summary><div class="mc-more">${more}</div></details>` : ''}</div>`;
        }).join('');
        const totals = [card.main].concat(card.stats).map(k => colOf(sec, k)).filter(c => c && (c.num || (c.money && !c.calc && c.k !== 'AvgRealised')))
            .map(c => `<div class="mc-stat"><div class="l">${esc(c.label)}</div><div class="v">${esc(c.money ? money(sum(rows, c.k)) : num(sum(rows, c.k)))}</div></div>`).join('');
        $box.html(sortBar + html + (totals ? `<div class="mc-total"><div class="fw-bold">Total (${num(rows.length)})</div><div class="mc-stats">${totals}</div></div>` : ''));
    }

    // ── at a glance: the summary of the tab that is open, from the rows its table shows ─────────────
    const activeSection = () => TAB_SECTION[$('.nav-mis .nav-link.active').data('bs-target')?.replace('#', '')] || 'tests';
    const glCard = (icon, color, label, value, sub, bar, isText) => `<div class="gl-card" style="--g:${color}">
        <div class="gl-lbl"><i class="bi ${icon}"></i>${esc(label)}</div>
        <div class="gl-val ${isText ? 'txt' : 'amt'}" title="${esc(value)}">${esc(value)}</div>
        ${sub ? `<div class="gl-sub">${sub}</div>` : ''}
        ${bar !== undefined && bar !== null ? `<div class="mini-bar"><span style="width:${Math.max(0, Math.min(100, bar)).toFixed(1)}%;background:${color}"></span></div>` : ''}</div>`;
    const topBy = (rows, k, fn) => rows.reduce((best, r) => { const v = fn ? fn(r) : N(r[k]); return best === null || v > best.v ? { r, v } : best; }, null);
    const lowBy = (rows, fn) => rows.reduce((best, r) => { const v = fn(r); if (v === null || v === undefined) return best; return best === null || v < best.v ? { r, v } : best; }, null);
    const topShare = (rows, k, count) => { const total = sum(rows, k); if (total <= 0) return null;
        return rows.map(r => N(r[k])).sort((a, b) => b - a).slice(0, count).reduce((t, v) => t + v, 0) * 100 / total; };
    const margin = r => N(r.Net) > 0 ? N(r.Profit) * 100 / N(r.Net) : null;

    const glance = {
        tests(rows) {
            const net = sum(rows, 'Net'), tests = sum(rows, 'Tests'), gross = sum(rows, 'Gross'), profit = sum(rows, 'Profit');
            const top = topBy(rows, 'Net'), t5 = topShare(rows, 'Net', 5);
            const low = rows.filter(r => N(r.Net) > 0 && margin(r) !== null && margin(r) < 50), loss = rows.filter(r => N(r.Profit) < 0);
            const worst = lowBy(rows.filter(r => N(r.Net) > 0), margin);
            return [
                glCard('bi-eyedropper', '#0f766e', 'Tests billed', num(tests), `${num(rows.length)} test(s) / profile(s) / package(s) · B2C ${num(sum(rows, 'B2CTests'))} · B2B ${num(sum(rows, 'B2BTests'))}`),
                glCard('bi-currency-exchange', '#2563eb', 'Net revenue', money0(net), `avg ${money0(tests ? net / tests : 0)} a test · discount ${pctText(pct(sum(rows, 'Discount'), gross))} of MRP`),
                glCard('bi-trophy', '#d97706', 'Top earner', top ? top.r.TestName : '—', top ? `${money0(top.v)} · ${pctText(pct(top.v, net))} of net` : '', top ? pct(top.v, net) : null, true),
                glCard('bi-graph-up-arrow', '#15803d', 'Gross profit', money0(profit), `${pctText(pct(profit, net))} margin · material ${money0(sum(rows, 'MaterialCost'))}`, pct(profit, net)),
                glCard('bi-bullseye', '#7c3aed', 'Top 5 share', pctText(t5), 'of net revenue comes from the five biggest earners', t5),
                glCard('bi-exclamation-triangle', low.length || loss.length ? '#b91c1c' : '#64748b', 'Low margin', `${num(low.length)} below 50%`,
                    (loss.length ? `${num(loss.length)} at a loss · ` : '') + (worst ? `lowest: ${esc(worst.r.TestName)} (${pctText(worst.v)})` : 'none') +
                    (sum(rows, 'PendingTests') ? ` · ${num(sum(rows, 'PendingTests'))} not run yet` : ''), null, true)
            ];
        },
        departments(rows) {
            const net = sum(rows, 'Net'), profit = sum(rows, 'Profit'), top = topBy(rows, 'Net');
            const tat = pct(sum(rows, 'TatWithin'), sum(rows, 'TatTests'));
            const slow = topBy(rows.filter(r => r.AvgHours != null), null, r => N(r.AvgHours));
            const worst = lowBy(rows.filter(r => N(r.Net) > 0), margin);
            return [
                glCard('bi-diagram-3', '#0f766e', 'Departments', num(rows.length), `${num(sum(rows, 'Tests'))} tests · ${num(sum(rows, 'Reported'))} reports approved`),
                glCard('bi-currency-exchange', '#2563eb', 'Net revenue', money0(net), `MRP ${money0(sum(rows, 'Gross'))} · discount ${money0(sum(rows, 'Discount'))}`),
                glCard('bi-trophy', '#d97706', 'Top department', top ? top.r.Department : '—', top ? `${money0(top.v)} · ${pctText(pct(top.v, net))} of net` : '', top ? pct(top.v, net) : null, true),
                glCard('bi-graph-up-arrow', '#15803d', 'Gross profit', money0(profit), `${pctText(pct(profit, net))} margin` + (worst ? ` · lowest ${esc(worst.r.Department)} ${pctText(worst.v)}` : ''), pct(profit, net)),
                glCard('bi-stopwatch', tat !== null && tat < 80 ? '#b91c1c' : '#0891b2', 'TAT met', pctText(tat), `${num(sum(rows, 'TatWithin'))} of ${num(sum(rows, 'TatTests'))} reports in time`, tat),
                glCard('bi-hourglass-split', '#7c3aed', 'Slowest', slow ? slow.r.Department : '—', slow ? `average ${N(slow.v).toFixed(1)} h collection → approval` : 'no turnaround yet', null, true)
            ];
        },
        doctors(rows) {
            const net = sum(rows, 'Net'), bills = sum(rows, 'Bills'), profit = sum(rows, 'Profit'), due = sum(rows, 'Due');
            const active = rows.filter(r => N(r.Bills) > 0), top = topBy(rows, 'Net'), t5 = topShare(rows, 'Net', 5);
            const mostDue = topBy(rows.filter(r => N(r.Due) > 0), 'Due');
            return [
                glCard('bi-person-badge', '#0f766e', 'Referring doctors', num(active.length), `${num(bills)} bills · ${num(sum(rows, 'Patients'))} patients · ${num(sum(rows, 'Tests'))} tests`),
                glCard('bi-currency-exchange', '#2563eb', 'Net revenue', money0(net), `avg bill ${money0(bills ? net / bills : 0)} · B2C ${num(sum(rows, 'B2CBills'))} / B2B ${num(sum(rows, 'B2BBills'))} bills`),
                glCard('bi-trophy', '#d97706', 'Top referrer', top ? top.r.Doctor : '—', top ? `${money0(top.v)} · ${pctText(pct(top.v, net))} of net · ${num(top.r.Bills)} bills` : '', top ? pct(top.v, net) : null, true),
                glCard('bi-bullseye', '#7c3aed', 'Top 5 share', pctText(t5), 'of net revenue comes from the five biggest referrers', t5),
                glCard('bi-graph-up-arrow', '#15803d', 'Gross profit', money0(profit), `${pctText(pct(profit, net))} margin · cost ${money0(sum(rows, 'Cost'))}`, pct(profit, net)),
                glCard('bi-hourglass-split', due > 0 ? '#b91c1c' : '#64748b', 'Due', money0(due), mostDue ? `most on ${esc(mostDue.r.Doctor)}: ${money0(mostDue.v)}` : 'nothing due', pct(due, net))
            ];
        },
        partners(rows) {
            const billed = sum(rows, 'Billed'), mrp = sum(rows, 'Mrp'), coll = sum(rows, 'Collected'), due = sum(rows, 'Due'), profit = sum(rows, 'Profit');
            const top = topBy(rows, 'Billed'), mostDue = topBy(rows.filter(r => N(r.Due) > 0), 'Due');
            return [
                glCard('bi-buildings', '#0f766e', 'B2B partners', num(rows.filter(r => N(r.Bills) > 0).length), `${num(sum(rows, 'Bills'))} bills · ${num(sum(rows, 'Tests'))} tests`),
                glCard('bi-receipt', '#2563eb', 'Billed at contract', money0(billed), `MRP ${money0(mrp)}`),
                glCard('bi-percent', '#7c3aed', 'Margin given', money0(sum(rows, 'MarginGiven')), `${pctText(pct(sum(rows, 'MarginGiven'), mrp))} of MRP`, pct(sum(rows, 'MarginGiven'), mrp)),
                glCard('bi-trophy', '#d97706', 'Top partner', top ? top.r.Partner : '—', top ? `${money0(top.v)} · ${pctText(pct(top.v, billed))} of B2B billing` : '', top ? pct(top.v, billed) : null, true),
                glCard('bi-cash-stack', '#0891b2', 'Collected', money0(coll), `${pctText(pct(coll, billed))} of billing` + (mostDue ? ` · most due: ${esc(mostDue.r.Partner)} ${money0(mostDue.v)}` : ''), pct(coll, billed)),
                glCard('bi-graph-up-arrow', '#15803d', 'Gross profit', money0(profit), `${pctText(pct(profit, billed))} of billing · due ${money0(due)}`, pct(profit, billed))
            ];
        },
        // 2449: the marketing executive strip, now this tab's glance
        executives(rows) {
            const tagged = rows.filter(r => r.Status !== 'Not tagged'), all = sum(data.executives || [], 'Net'), t = sum(tagged, 'Net'), tg = sum(tagged, 'Target');
            const vt = sum(tagged, 'VisitTarget'), vd = sum(tagged, 'Visits'), none = rows.find(r => r.Status === 'Not tagged');
            const top = topBy(tagged, 'Net');
            return [
                glCard('bi-person-workspace', '#0f766e', 'Executive business', money0(t), `${pctText(pct(t, all))} of LAB net · ${tagged.filter(r => N(r.Bills)).length} of ${tagged.length} executives billing`, pct(t, all)),
                glCard('bi-flag', '#2563eb', 'Sales target', tg ? money0(tg) : '—', tg ? `${pctText(pct(t, tg))} achieved` : 'no target set for the period', tg ? pct(t, tg) : null),
                glCard('bi-trophy', '#d97706', 'Top executive', top ? top.r.Executive : '—', top ? `${money0(top.v)} · ${pctText(pct(top.v, t))} of executive business` : '', top ? pct(top.v, t) : null, true),
                glCard('bi-geo-alt', '#7c3aed', 'Doctor visits', num(vd) + (vt ? ' / ' + num(Math.round(vt)) : ''), vt ? `${pctText(pct(vd, vt))} of visit target` : 'no visit target', vt ? pct(vd, vt) : null),
                glCard('bi-cash-stack', '#0891b2', 'Collected / due', money0(sum(tagged, 'Collected')), 'due ' + money0(sum(tagged, 'Due'))),
                glCard('bi-question-circle', '#64748b', 'Not tagged', money0(none ? none.Net : 0), `${num(none ? none.Bills : 0)} bills without an executive`)
            ];
        },
        branches(rows) {
            const net = sum(rows, 'Net'), coll = sum(rows, 'Collected'), due = sum(rows, 'Due'), profit = sum(rows, 'Profit');
            const top = topBy(rows, 'Net'), best = topBy(rows.filter(r => N(r.Net) > 0), null, margin), worst = lowBy(rows.filter(r => N(r.Net) > 0), margin);
            return [
                glCard('bi-geo-alt', '#0f766e', 'Branches', num(rows.length), `${num(sum(rows, 'Bills'))} bills`),
                glCard('bi-currency-exchange', '#2563eb', 'Net revenue', money0(net), `avg ${money0(rows.length ? net / rows.length : 0)} a branch`),
                glCard('bi-trophy', '#d97706', 'Top branch', top ? top.r.Branch : '—', top ? `${money0(top.v)} · ${pctText(pct(top.v, net))} of net` : '', top ? pct(top.v, net) : null, true),
                glCard('bi-cash-stack', '#0891b2', 'Collected', money0(coll), `due on period bills ${money0(due)}`, pct(coll, net)),
                glCard('bi-graph-up-arrow', '#15803d', 'Gross profit', money0(profit), `${pctText(pct(profit, net))} margin · cost ${money0(sum(rows, 'Cost'))}`, pct(profit, net)),
                glCard('bi-speedometer2', '#7c3aed', 'Best margin', best ? best.r.Branch : '—',
                    best ? `${pctText(best.v)}` + (worst && rows.length > 1 ? ` · lowest ${esc(worst.r.Branch)} ${pctText(worst.v)}` : '') : '', null, true)
            ];
        },
        items(rows) {
            const cost = sum(rows, 'Cost'), runs = N(S().TestRuns), top = topBy(rows, 'Cost'), t5 = topShare(rows, 'Cost', 5);
            const byCat = {}; rows.forEach(r => { const k = r.Category || 'Other'; byCat[k] = (byCat[k] || 0) + N(r.Cost); });
            const cats = Object.entries(byCat).sort((a, b) => b[1] - a[1]);
            return [
                glCard('bi-box-seam', '#0f766e', 'Items consumed', num(rows.length), `${num(cats.length)} categor${cats.length === 1 ? 'y' : 'ies'}`),
                glCard('bi-currency-exchange', '#b45309', 'Material cost', money(cost), runs ? `${money(cost / runs)} per test run (${num(runs)} runs)` : 'BOM consumption of these bills'),
                glCard('bi-trophy', '#d97706', 'Costliest item', top ? top.r.ItemName : '—', top ? `${money(top.v)} · ${pctText(pct(top.v, cost))} of material cost` : '', top ? pct(top.v, cost) : null, true),
                glCard('bi-bullseye', '#7c3aed', 'Top 5 share', pctText(t5), 'of material cost is in the five costliest items', t5),
                glCard('bi-tags', '#0891b2', 'Top category', cats.length ? cats[0][0] : '—', cats.length ? `${money(cats[0][1])} · ${pctText(pct(cats[0][1], cost))} of material cost` : '', cats.length ? pct(cats[0][1], cost) : null, true)
            ];
        }
    };

    function renderGlance() {
        if (!data) return;
        const sec = activeSection(), rows = visibleRows(sec), q = $('#txtSearch').val().trim();
        if (!(data[sec] || []).length) { $('#misGlance').html(''); return; }
        $('#misGlance').html(glance[sec](rows).join('') +
            (q ? `<div class="gl-note"><i class="bi bi-funnel me-1"></i>Figures for the ${num(rows.length)} row(s) matching “${esc(q)}”.</div>` : ''));
    }

    function renderTabCounts() {
        $('.nav-mis .nav-link').each(function () {
            const sec = TAB_SECTION[String($(this).data('bs-target') || '').replace('#', '')];
            const count = ((data && data[sec]) || []).length;
            let $c = $(this).find('.t-count');
            if (!$c.length) $c = $('<span class="t-count"></span>').appendTo(this);
            $c.text(num(count));
        });
    }

    // the tab row scrolls sideways on a narrow screen: fade the side that has more tabs, keep the open tab in view
    const tabsEl = document.querySelector('.nav-mis'), tabsWrap = document.querySelector('.mis-tabs-wrap');
    function syncTabFade() {
        if (!tabsEl || !tabsWrap) return;
        tabsWrap.classList.toggle('more-left', tabsEl.scrollLeft > 4);
        tabsWrap.classList.toggle('more-right', tabsEl.scrollLeft + tabsEl.clientWidth < tabsEl.scrollWidth - 4);
    }
    function revealTab(btn) {
        if (!tabsEl || !btn) return;
        const l = btn.offsetLeft, r = l + btn.offsetWidth;
        if (l < tabsEl.scrollLeft) tabsEl.scrollLeft = l - 16;
        else if (r > tabsEl.scrollLeft + tabsEl.clientWidth) tabsEl.scrollLeft = r - tabsEl.clientWidth + 16;
    }
    if (tabsEl) { tabsEl.addEventListener('scroll', syncTabFade, { passive: true }); window.addEventListener('resize', syncTabFade); }

    $(document).on('shown.bs.tab', '.nav-mis .nav-link', function () {
        store.set(TAB_KEY, $(this).data('bs-target'));
        revealTab(this); syncTabFade(); renderGlance();
    });
    // the last tab looked at, this session
    const lastTab = store.get(TAB_KEY);
    if (lastTab && document.querySelector(`.nav-mis [data-bs-target="${lastTab}"]`)) {
        const btn = document.querySelector(`.nav-mis [data-bs-target="${lastTab}"]`);
        bootstrap.Tab.getOrCreateInstance(btn).show();
    }
    setTimeout(() => { revealTab(document.querySelector('.nav-mis .nav-link.active')); syncTabFade(); }, 0);

    $(document).on('click', '.cr-table thead th:not(.no-sort)', function () {
        const sec = $(this).closest('table').data('section'), k = $(this).data('k');
        const st = sortState[sec];
        if (st.key === k) st.dir = -st.dir; else { st.key = k; st.dir = -1; }
        renderTable(sec);
    });
    $(document).on('change', '.mc-sort', function () {
        const sec = $(this).data('section'); sortState[sec] = { key: $(this).val(), dir: -1 }; renderTable(sec);
    });
    $(document).on('click', '.mc-dir', function () {
        const sec = $(this).data('section'); sortState[sec].dir = -sortState[sec].dir; renderTable(sec);
    });
    $('#txtSearch').on('input', function () { if (data) { Object.keys(tables).forEach(renderTable); renderGlance(); } });

    // ── exports ───────────────────────────────────────────────────────────
    const fileBase = () => `Owner_MIS_${$('#txtFrom').val()}_to_${$('#txtTo').val()}`;
    const exportRows = sec => (data[sec] || []).map(r => {
        const o = {}; tables[sec].cols.forEach(c => { const v = val(c, r); o[c.label] = c.pct ? (v === null ? '' : Number(v.toFixed(1))) : (c.money || c.num ? N(v) : (v ?? '')); }); return o;
    });
    function summaryPairs() {
        const s = S();
        return [
            ['Period', $('#lblRange').text()], ['Branches', $('#lblScope').text()],
            ['Previous period', s.PrevFrom ? `${fmtD(s.PrevFrom)} – ${fmtD(s.PrevTo)}` : ''],
            ['Bills', N(s.BillCount)], ['B2C bills', N(s.B2CBills)], ['B2B bills', N(s.B2BBills)], ['Patients', N(s.PatientCount)], ['Tests billed', N(s.TestCount)],
            ['MRP value', N(s.GrossAmount)], ['Discount to patients', N(s.DiscountAmount)], ['Partner margin (B2B)', N(s.PartnerMargin)],
            ['Net revenue', N(s.NetRevenue)], ['B2C revenue', N(s.B2CRevenue)], ['B2B revenue', N(s.B2BRevenue)],
            ['Material consumed (BOM)', N(s.MaterialActual)], ['Material, tests not run yet (estimated)', N(s.MaterialPending)],
            ['Collection kits (estimated)', N(s.KitCost)], ['Total cost', +costOf(s).toFixed(2)], ['Gross profit', +profitOf(s).toFixed(2)],
            ['Gross margin %', +(pct(profitOf(s), s.NetRevenue) || 0).toFixed(1)], ['Test runs consumed', N(s.TestRuns)], ['Re-runs', N(s.Reruns)],
            ['Tests not run yet', N(s.PendingTests)], ['In-house tests without BOM', N(s.NoBomTests)], ['Consumption recorded in the period', N(s.ConsumedInPeriod)],
            ['Net revenue, previous period', N(s.PrevNetRevenue)], ['Average bill', N(s.BillCount) ? +(N(s.NetRevenue) / N(s.BillCount)).toFixed(2) : 0],
            ['Bills fully cancelled', N(s.CancelledBills)], ['Amount cancelled', N(s.CancelledAmount)], ['Refunds paid out', N(s.Refunds)],
            ['Receipts in the period', N(s.Collected)], ['Paid from partner wallets', N(s.PaidFromWallet)],
            ['Paid on bills of the period', N(s.CollectedOnPeriodBills)], ['Still due on bills of the period', N(s.PeriodBillsDue)],
            ['Collection efficiency %', +(pct(s.CollectedOnPeriodBills, s.NetRevenue) || 0).toFixed(1)], ['Outstanding today', N(s.OutstandingNow)],
            ['Reports approved', N(s.ReportsApproved)], ['TAT met %', +(pct(s.TatWithin, s.TatTests) || 0).toFixed(1)], ['Average TAT (hours)', N(s.TatAvgHours)],
            ['Specimens collected', N(s.SpecimensCollected)], ['Specimens rejected', N(s.SpecimensRejected)], ['Sent for re-collection', N(s.SpecimensRecollect)],
            ['Rejection rate %', +(pct(s.SpecimensRejected, s.SpecimensCollected) || 0).toFixed(1)], ['Retests', N(s.Retests)],
            ['Repeat rate %', +(pct(s.Retests, s.ReportsApproved) || 0).toFixed(1)]
        ];
    }
    const SECTIONS = [['tests', 'By test', 'Revenue by test'], ['departments', 'By department', 'Revenue by department'], ['doctors', 'By doctor', 'Revenue by referring doctor'],
        ['partners', 'By partner', 'Revenue by B2B partner'], ['executives', 'By marketing executive', 'By marketing executive'], ['branches', 'By branch', 'By branch'],
        ['items', 'Material consumed', 'Material consumed']];

    $('#btnExcel').on('click', function () {
        const wb = XLSX.utils.book_new();
        XLSX.utils.book_append_sheet(wb, XLSX.utils.aoa_to_sheet([['Measure', 'Value']].concat(summaryPairs())), 'Summary');
        SECTIONS.forEach(([sec, name]) => XLSX.utils.book_append_sheet(wb, XLSX.utils.json_to_sheet(exportRows(sec)), name));
        XLSX.utils.book_append_sheet(wb, XLSX.utils.json_to_sheet((data.trend || []).map(r => ({ Period: r.Bucket, Bills: N(r.Bills), Billed: N(r.Billed), Collected: N(r.Collected) }))), 'Trend');
        XLSX.utils.book_append_sheet(wb, XLSX.utils.json_to_sheet((data.modes || []).map(r => ({ Mode: r.Mode, Receipts: N(r.Receipts), Amount: N(r.Amount) }))), 'Collection by mode');
        XLSX.utils.book_append_sheet(wb, XLSX.utils.json_to_sheet((data.ageing || []).map(r => ({ Segment: r.Segment, 'Age (days)': r.Bucket, Bills: N(r.Bills), Due: N(r.Due) }))), 'Ageing');
        XLSX.utils.book_append_sheet(wb, XLSX.utils.json_to_sheet((data.quality || []).map(r => ({ Reason: r.Reason, Rejected: N(r.Rejected), 'Re-collect': N(r.Recollect) }))), 'Rejection reasons');
        XLSX.writeFile(wb, fileBase() + '.xlsx');
    });

    $('#btnPdf').on('click', function () {
        const { jsPDF } = window.jspdf; const doc = new jsPDF({ orientation: 'landscape', unit: 'pt', format: 'a4' });
        const title = 'Owner MIS & Test Revenue';
        const head = () => { doc.setFontSize(14); doc.text(title, 40, 36); doc.setFontSize(9); doc.text(`${$('#lblScope').text()} · ${$('#lblRange').text()}`, 40, 50); };
        const opts = { styles: { fontSize: 7.5, cellPadding: 3 }, headStyles: { fillColor: [15, 118, 110] }, margin: { left: 40, right: 40 } };
        head();
        const pairs = summaryPairs().slice(3).map(([k, v]) => [k, typeof v === 'number' ? v.toLocaleString(CULTURE) : v]);
        const half = Math.ceil(pairs.length / 2);
        doc.autoTable({ ...opts, startY: 62, head: [['Measure', 'Value', 'Measure', 'Value']],
            body: pairs.slice(0, half).map((p, i) => p.concat(pairs[half + i] || ['', ''])) });
        SECTIONS.forEach(([sec, , name]) => {
            const rows = exportRows(sec); if (!rows.length) return;
            const cols = Object.keys(rows[0]);
            doc.addPage(); head(); doc.setFontSize(11); doc.text(name, 40, 70);
            doc.autoTable({ ...opts, startY: 78, head: [cols], body: rows.map(r => cols.map(c => typeof r[c] === 'number' ? r[c].toLocaleString(CULTURE) : r[c])) });
        });
        doc.save(fileBase() + '.pdf');
    });
    $('#btnPrint').on('click', () => window.print());

    // ── filters ───────────────────────────────────────────────────────────
    $('.btn-quick').on('click', function () { setRange($(this).data('range')); load(); });
    $('.btn-scope').on('click', function () { scope = $(this).data('scope'); $('.btn-scope').removeClass('active'); $(this).addClass('active'); load(); });
    $('#txtFrom, #txtTo').on('change', () => $('.btn-quick').removeClass('active'));
    $('#btnApply').on('click', load);

    setRange('month');
    load();
})();
