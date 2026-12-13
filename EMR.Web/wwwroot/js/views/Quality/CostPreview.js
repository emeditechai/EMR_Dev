/* Quality & Compliance > Bill of Material > BOM Cost Preview (SQLScripts/2247). Moved out of Views/Quality/CostPreview.cshtml.
   Server values: window.QcCostPreviewPage { lookups, listUrl }.
   A test without a BOM has no material cost: its margin is not known, so it is shown as "Not costed" and left out of the
   average and of the margin filters. A package where only some tests lack a BOM shows its margin as an upper limit (≤). */
(function () {
    const P = window.QcCostPreviewPage || {}, L = P.lookups || {};
    const $ = id => document.getElementById(id);
    let data = [], shown = [];
    $('fDept').innerHTML = QC.options(L.departments, '', 'All departments');
    $('fKind').addEventListener('change', () => { $('fDept').disabled = $('fKind').value === 'Package'; });

    // costing state of a row: full = every test has a BOM; partial = a package with some tests missing; none = no material cost at all
    const state = r => !(r.MissingBom > 0) ? 'full' : (r.Kind === 'Package' && r.MissingBom < r.Tests ? 'partial' : 'none');
    const kpi = (label, value, cls, icon, title) => `<div class="col-6 col-md-3"><div class="card border-0 shadow-sm h-100"${title ? ` title="${QC.esc(title)}"` : ''}><div class="card-body py-2">
        <div class="small text-muted"><i class="bi ${icon} me-1"></i>${label}</div><div class="fs-5 fw-bold ${cls}">${value}</div></div></div></div>`;
    const filterRow = r => {
        switch ($('fShow').value) {
            case 'loss': return r.Margin != null && r.Margin < 0;            // cost already above the rate, even without the missing material
            case 'low': return state(r) === 'full' && r.MarginPct != null && r.MarginPct < 30;
            case 'missing': return r.MissingBom > 0;
            case 'norate': return r.Rate == null;
            default: return true;
        }
    };
    function marginCells(r, neg) {
        const st = state(r);
        if (st === 'none' && !neg)
            return `<td class="text-end text-muted small">—</td><td class="text-end pe-3"><span class="badge bg-secondary-subtle text-secondary-emphasis border" title="No BOM: the material cost is not known, so the margin cannot be worked out. Configure the BOM to see it.">Not costed</span></td>`;
        const pctCls = neg ? 'text-danger fw-bold' : st !== 'full' ? 'text-muted' : (r.MarginPct != null && r.MarginPct < 30 ? 'text-warning-emphasis' : 'text-success');
        const pre = st === 'partial' && !neg ? '≤ ' : '';
        const tip = st === 'partial' && !neg ? ` title="At most: ${r.MissingBom} of ${r.Tests} tests have no BOM, so their material is not in the cost yet."` : '';
        return `<td class="text-end ${neg ? 'text-danger fw-bold' : st !== 'full' ? 'text-muted' : ''}"${tip}>${pre}${QC.money(r.Margin)}</td>
                <td class="text-end pe-3 ${pctCls}"${tip}>${r.MarginPct == null ? '—' : pre + QC.num(r.MarginPct, 1) + '%'}</td>`;
    }
    function render() {
        shown = data.filter(filterRow);
        const costed = data.filter(r => state(r) === 'full'), loss = data.filter(r => r.Margin != null && r.Margin < 0);
        const notCosted = data.length - costed.length;
        const withRate = costed.filter(r => r.MarginPct != null), avg = withRate.length ? withRate.reduce((s, r) => s + r.MarginPct, 0) / withRate.length : null;
        $('kpis').innerHTML = kpi('Items listed', data.length, '', 'bi-list-ul')
            + kpi('Fully costed', `${costed.length} <span class="fs-6 text-muted">/ ${data.length}</span>${notCosted ? ` <span class="fs-6 text-warning-emphasis fw-semibold">· ${notCosted} without BOM</span>` : ''}`, 'text-success', 'bi-check2-circle')
            + kpi('Cost above rate', loss.length, loss.length ? 'text-danger' : '', 'bi-exclamation-triangle')
            + kpi('Average margin (costed)', avg == null ? '—' : QC.num(avg, 1) + '%', '', 'bi-graph-up', `Average of the ${withRate.length} fully costed item(s) with a B2C rate; items without a BOM are left out.`);
        $('rows').innerHTML = shown.length ? shown.map(r => {
            const kindBadge = { Test: 'bg-light text-dark', Profile: 'bg-info-subtle text-info-emphasis', Package: 'bg-primary-subtle text-primary' }[r.Kind] || 'bg-light';
            const st = state(r);
            const miss = r.MissingBom > 0 ? (r.Kind === 'Package' ? `<span class="badge bg-warning-subtle text-warning-emphasis border ms-1">${r.MissingBom} of ${r.Tests} tests without BOM</span>`
                : '<span class="badge bg-warning-subtle text-warning-emphasis border ms-1">No BOM</span>') : '';
            const neg = r.Margin != null && r.Margin < 0;
            const costNote = st === 'none' ? `<div class="small text-muted fw-normal">${r.KitCost ? 'kit only' : 'no cost yet'}</div>` : st === 'partial' ? '<div class="small text-muted fw-normal">incomplete</div>' : '';
            return `<tr class="${neg ? 'table-danger' : ''}">
                <td class="ps-3"><span class="badge ${kindBadge} border">${r.Kind}</span></td><td class="font-monospace small">${QC.esc(r.Code || '')}</td>
                <td><span class="fw-semibold">${QC.esc(r.Name)}</span>${miss}${r.Kind === 'Package' ? `<div class="small text-muted">${r.Tests} tests</div>` : ''}</td>
                <td class="small">${QC.esc(r.DepartmentName || '—')}</td>
                <td class="text-end">${st === 'none' ? '<span class="text-muted small">not set</span>' : QC.money(r.MaterialCost)}</td><td class="text-end">${QC.money(r.KitCost)}</td>
                <td class="text-end fw-semibold">${QC.money(r.TotalCost)}${costNote}</td>
                <td class="text-end">${r.Rate == null ? '<span class="text-muted small">No rate</span>' : QC.money(r.Rate)}</td>
                ${marginCells(r, neg)}</tr>`;
        }).join('') : '<tr><td colspan="10" class="text-center text-muted py-4">Nothing matches.</td></tr>';
    }
    async function load() {
        $('rows').innerHTML = '<tr><td colspan="10" class="text-center text-muted py-4">Loading...</td></tr>';
        const kind = $('fKind').value;
        const r = await QC.get(P.listUrl, { kind, departmentId: kind === 'Package' ? '' : $('fDept').value, search: $('fSearch').value });
        if (!r.success) { $('rows').innerHTML = `<tr><td colspan="10" class="text-danger text-center py-4">${QC.esc(r.message)}</td></tr>`; return; }
        data = r.data || []; render();
    }
    $('btnCsv').addEventListener('click', () => {
        const head = ['Type', 'Code', 'Name', 'Department', 'Tests', 'Tests without BOM', 'Costing', 'Material cost', 'Kit cost', 'Total cost', 'B2C rate', 'Margin', 'Margin %'];
        const cell = v => { const s = v == null ? '' : String(v); return /[",\n]/.test(s) ? '"' + s.replace(/"/g, '""') + '"' : s; };
        const costing = r => ({ full: 'Complete', partial: 'Incomplete (margin is at most)', none: 'Not costed (no BOM)' })[state(r)];
        const known = r => state(r) !== 'none' || (r.Margin != null && r.Margin < 0);
        const csv = [head, ...shown.map(r => [r.Kind, r.Code, r.Name, r.DepartmentName, r.Tests, r.MissingBom, costing(r), state(r) === 'none' ? null : r.MaterialCost, r.KitCost, r.TotalCost, r.Rate,
                                              known(r) ? r.Margin : null, known(r) ? r.MarginPct : null])]
            .map(row => row.map(cell).join(',')).join('\r\n');
        const a = document.createElement('a');
        a.href = URL.createObjectURL(new Blob(['﻿' + csv], { type: 'text/csv;charset=utf-8' }));
        a.download = `BOM_Cost_Preview_${new Date().toISOString().slice(0, 10)}.csv`; a.click(); URL.revokeObjectURL(a.href);
    });
    $('btnFilter').addEventListener('click', load);
    $('fShow').addEventListener('change', render);
    $('fSearch').addEventListener('keydown', e => { if (e.key === 'Enter') load(); });
    load();
})();
