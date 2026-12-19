/* IPD > Insurance Desk (SQLScripts/2693-2696). Config: window.TpaDeskPage */
(function () {
    'use strict';
    const P = window.TpaDeskPage, $ = id => document.getElementById(id), esc = v => Ipd.esc(v), money = v => Ipd.money(v), T = window.TpaDesk;
    const TILES = [
        ['Intimation pending', 'INTIMATION_PENDING', '#b91c1c'],
        ['Pre-auth to send', 'ELIGIBILITY_PENDING,PREAUTH_PENDING,PREAUTH_DRAFT', '#b45309'],
        ['Pre-auth sent', 'PREAUTH_SENT', '#1d4ed8'],
        ['Query', 'PREAUTH_QUERY,CLAIM_QUERY', '#9333ea'],
        ['Approved', 'APPROVED,FINAL_APPROVED', '#15803d'],
        ['Enhancement sent', 'ENHANCE_SENT', '#0369a1'],
        ['Final auth sent', 'FINAL_SENT', '#4338ca'],
        ['Claim to submit', 'CLAIM_PENDING', '#a16207'],
        ['Awaiting settlement', 'CLAIM_SUBMITTED,PART_SETTLED', '#1e40af']
    ];
    let status = '', rows = [], links = {}, tpasLoaded = false, nearOnly = false;

    async function load() {
        const q = new URLSearchParams({ overdueOnly: $('fOver').checked, allBranches: !!$('fAll')?.checked });
        if (status) q.set('status', status);
        if ($('fTpa').value) q.set('insuranceTpaId', $('fTpa').value);
        if ($('fQ').value.trim()) q.set('search', $('fQ').value.trim());
        try {
            const d = await Ipd.get(P.base + 'DeskData?' + q);
            if (!tpasLoaded) { $('fTpa').insertAdjacentHTML('beforeend', (d.tpas || []).map(t => `<option value="${t.InsuranceTpaId}">${esc(t.Name)}</option>`).join('')); tpasLoaded = true; }
            rows = d.rows || []; links = d.links || {};
            tiles(d.counts || [], d.totals || {}); render();
        } catch (e) { $('rows').innerHTML = `<tr><td colspan="10" class="text-danger small p-3">${esc(e.message)}</td></tr>`; }
    }

    function tiles(counts, tot) {
        const n = codes => codes.split(',').reduce((s, c) => s + ((counts.find(x => x.Status === c) || {}).Cnt || 0), 0);
        const t = (label, codes, color, val, extra) => `<div class="ipdx-kpi ${status === codes && !nearOnly ? 'border-primary border-2' : ''}" role="button" data-st="${codes}" ${extra || ''}><small>${label}</small><b style="color:${color}">${val}</b></div>`;
        $('tiles').innerHTML = TILES.map(x => t(x[0], x[1], x[2], n(x[1]))).join('')
            + t('Overdue', '__over', '#dc2626', tot.Overdue || 0)
            + t('Near / over approval', '__near', '#ea580c', tot.NearLimit || 0)
            + t('All', '', '#334155', tot.Total || 0);
        document.querySelectorAll('#tiles [data-st]').forEach(x => x.addEventListener('click', () => {
            const st = x.dataset.st; nearOnly = false;
            if (st === '__over') { $('fOver').checked = true; status = ''; }
            else if (st === '__near') { nearOnly = true; status = ''; }
            else { status = st; if (!st) $('fOver').checked = false; }
            load();
        }));
    }

    function visible() {
        const w = $('fWard').value.trim().toLowerCase();
        return rows.filter(r => (!nearOnly || r.LimitLevel > 0) && (!w || `${r.WardName || ''} ${r.BedNumber || ''} ${r.DoctorName || ''}`.toLowerCase().includes(w)));
    }

    function render() {
        const list = visible();
        $('filterNote').innerHTML = status || nearOnly || $('fOver').checked
            ? `<span class="text-muted">Showing ${list.length}: ${nearOnly ? 'near / over approval' : status ? esc(status.split(',').map(T.label).join(', ')) : ''}${$('fOver').checked ? ' · overdue only' : ''}</span> <a href="#" id="clearF">show all</a>` : '';
        $('clearF')?.addEventListener('click', e => { e.preventDefault(); status = ''; nearOnly = false; $('fOver').checked = false; load(); });
        if (!list.length) { $('rows').innerHTML = '<tr><td colspan="10" class="text-muted small p-3">No insurance admissions here.</td></tr>'; return; }
        $('rows').innerHTML = list.map(r => {
            const l = links[r.AdmissionId] || {};
            const lim = r.LimitLevel === 2 ? 'text-danger fw-semibold' : r.LimitLevel === 1 ? 'text-warning fw-semibold' : '';
            return `<tr class="${r.Overdue ? 'table-danger' : ''}">
                <td><a href="${esc(l.c)}" class="fw-semibold">${esc(r.PatientName)}</a><div class="small text-muted">${esc(r.IpNo)} · ${esc(r.PatientCode || '')}${r.BranchName && $('fAll')?.checked ? ' · ' + esc(r.BranchName) : ''}</div></td>
                <td class="small">${esc(r.WardName || '')}${r.BedNumber ? ' / ' + esc(r.BedNumber) : ''}<div class="text-muted">${esc(r.DoctorName || '')}</div></td>
                <td class="small">${esc(r.PayerName || '-')}${r.TpaRefNo ? `<div class="text-muted">ref ${esc(r.TpaRefNo)}</div>` : ''}</td>
                <td>${T.chip(r.Status)}${r.RedFlags > 0 && /CLAIM|FINAL/.test(r.Status) ? ` <span class="badge text-bg-warning" title="Red flags before the claim">${r.RedFlags} flag${r.RedFlags > 1 ? 's' : ''}</span>` : ''}${r.OwnerName ? `<div class="small text-muted">${esc(r.OwnerName)}</div>` : ''}</td>
                <td class="small">${T.clock(r)}</td>
                <td role="button" data-tl="${r.AdmissionId}" title="Open the timeline">${T.stepBar(r.Step, true)}</td>
                <td class="text-end">${r.Approved > 0 ? money(r.Approved) : '<span class="text-muted">-</span>'}</td>
                <td class="text-end ${lim}">${money(r.BillSoFar)}${r.UsedPercent != null ? `<div class="small">${r.UsedPercent} %</div>` : ''}</td>
                <td class="text-end ${lim}">${r.Approved > 0 ? money(r.Balance) : ''}</td>
                <td class="no-print text-nowrap"><a class="btn btn-sm btn-outline-primary" href="${esc(l.c)}">Case</a> <a class="btn btn-sm btn-light border" href="${esc(l.p)}" title="IPD patient · Insurance tab"><i class="bi bi-person-vcard"></i></a></td></tr>`;
        }).join('');
        document.querySelectorAll('#rows [data-tl]').forEach(td => td.addEventListener('click', () => timeline(Number(td.dataset.tl))));
    }

    async function timeline(id) {
        const r = rows.find(x => x.AdmissionId === id);
        $('tlTitle').textContent = `${r?.PatientName || ''} · ${r?.IpNo || ''}`;
        $('tlBody').innerHTML = '<div class="text-muted small">Loading…</div>';
        bootstrap.Modal.getOrCreateInstance($('tlModal')).show();
        try {
            const urlCase = (links[id] || {}).c;
            const d = await Ipd.get(P.base + 'CaseData?id=' + id);
            $('tlBody').innerHTML = `<div class="mb-3">${T.stepBar(d.head?.Step ?? 0, false)}</div>${T.timeline(d.timeline)}<div class="mt-3"><a class="btn btn-sm btn-primary" href="${esc(urlCase)}">Open the case</a></div>`;
        } catch (e) { $('tlBody').innerHTML = `<div class="text-danger small">${esc(e.message)}</div>`; }
    }

    function exportCsv() {
        const list = visible();
        T.csv('insurance-desk.csv', ['IP no.', 'Patient', 'Ward', 'Bed', 'Doctor', 'Insurer / TPA', 'TPA ref.', 'Status', 'Since', 'Due', 'Overdue', 'Approved', 'Bill so far', 'Used %', 'Balance'],
            list.map(r => [r.IpNo, r.PatientName, r.WardName, r.BedNumber, r.DoctorName, r.PayerName, r.TpaRefNo, T.label(r.Status), Ipd.dt(r.Since), Ipd.dt(r.DueAt),
                r.Overdue ? 'Yes' : '', r.Approved, r.BillSoFar, r.UsedPercent ?? '', r.Approved > 0 ? r.Balance : '']));
    }

    let t;
    $('fQ').addEventListener('input', () => { clearTimeout(t); t = setTimeout(load, 350); });
    $('fWard').addEventListener('input', render);
    ['fTpa', 'fOver', 'fAll'].forEach(id => $(id)?.addEventListener('change', load));
    $('reload').addEventListener('click', load);
    $('export').addEventListener('click', exportCsv);
    load();
    setInterval(load, 120000);   // the clocks move: refresh every 2 minutes
})();
