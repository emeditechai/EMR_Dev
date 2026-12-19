/* TPA desk (SQLScripts/2693-2696): status names, colours, the step bar and the timeline - shared by the Insurance Desk,
   the TPA case page and TPA MIS. */
(function () {
    'use strict';
    const S = {
        INTIMATION_PENDING: ['Intimation pending', '#b91c1c'], ELIGIBILITY_PENDING: ['Policy check pending', '#c2410c'],
        PREAUTH_PENDING: ['Pre-auth to send', '#b45309'], PREAUTH_DRAFT: ['Pre-auth draft', '#b45309'], PREAUTH_SENT: ['Pre-auth sent', '#1d4ed8'],
        PREAUTH_QUERY: ['Pre-auth query', '#9333ea'], APPROVED: ['Approved', '#15803d'], ENHANCE_SENT: ['Enhancement sent', '#0369a1'],
        FINAL_SENT: ['Final auth sent', '#4338ca'], FINAL_APPROVED: ['Final approved', '#166534'], REJECTED: ['Rejected', '#991b1b'],
        CLAIM_PENDING: ['Claim to submit', '#a16207'], CLAIM_SUBMITTED: ['Claim submitted', '#1e40af'], CLAIM_QUERY: ['Claim query', '#7e22ce'],
        PART_SETTLED: ['Part settled', '#0f766e'], SETTLED: ['Settled', '#14532d'], CASH: ['Converted to cash', '#475569']
    };
    const STEPS = ['Intimated', 'Policy check', 'Pre-auth', 'Approved', 'Enhancement', 'Final auth', 'Claim', 'Submitted', 'Settled'];
    const esc = v => Ipd.esc(v);
    function dur(min) {
        if (min == null) return '';
        min = Math.max(0, Math.round(min));
        if (min < 60) return min + ' min';
        if (min < 1440) return Math.floor(min / 60) + ' h ' + (min % 60) + ' m';
        return Math.floor(min / 1440) + ' d ' + Math.floor((min % 1440) / 60) + ' h';
    }
    const KINDS = {
        REQUEST: 'Pre-auth requested', QUERY: 'TPA query', QUERY_REPLY: 'Query answered', APPROVAL: 'Approved', REJECTION: 'Rejected',
        ENHANCE_REQUEST: 'Enhancement asked', FINAL_REQUEST: 'Final authorisation asked', FINAL_APPROVAL: 'Final approved', CANCEL: 'Cancelled', NOTE: 'Note',
        CREATED: 'Claim made', SUBMITTED: 'Claim submitted', SETTLEMENT: 'Settlement', SETTLEMENT_CANCEL: 'Settlement cancelled',
        WRITEOFF_REQUEST: 'Write-off asked', WRITEOFF_APPROVED: 'Write-off approved', WRITEOFF_REJECTED: 'Write-off rejected', CANCELLED: 'Cancelled',
        HANDOVER: 'Shift handover', INVESTIGATION: 'Investigation', COUNSELLING: 'Financial counselling', GRIEVANCE: 'Grievance / reconsideration',
        REDFLAG_OVERRIDE: 'Red flags overridden', INTIMATION: 'TPA intimated', ELIGIBILITY: 'Policy checked', CONSENT: 'Consent taken',
        CODES: 'Codes', CONVERT_CASH: 'Converted to cash', OWNER: 'Case taken'
    };
    window.TpaDesk = {
        STATUSES: S, STEPS, dur,
        label: s => (S[s] || [s])[0],
        chip(s) { const x = S[s] || [s, '#475569']; return `<span class="badge rounded-pill" style="background:${x[1]}">${esc(x[0])}</span>`; },
        clock(r) {
            if (!r.Since) return '';
            const over = r.Overdue === true || r.Overdue === 1;
            const due = r.DueAt ? ` <span class="small ${over ? 'text-danger fw-semibold' : 'text-muted'}">${over ? 'overdue since' : 'due'} ${Ipd.dt(r.DueAt)}</span>` : '';
            return `<span class="${over ? 'text-danger fw-semibold' : ''}">${dur(r.MinutesInStatus)}</span>${due}`;
        },
        stepBar(step, small) {
            if (step < 0) return '<span class="small text-muted">cash</span>';
            return `<div class="d-flex gap-1 align-items-center tpa-steps" title="${esc(STEPS.map((s, i) => (i < step ? '✓ ' : i === step ? '▶ ' : '') + s).join('  '))}">`
                + STEPS.map((s, i) => `<span class="rounded-pill" style="display:inline-block;height:${small ? 6 : 8}px;width:${small ? 12 : 'auto'}px;${small ? '' : 'padding:2px 8px;height:auto;font-size:.7rem;'}background:${i < step ? '#16a34a' : i === step ? '#2563eb' : '#e2e8f0'};color:${i <= step ? '#fff' : '#64748b'}">${small ? '' : esc(s)}</span>`).join('')
                + '</div>';
        },
        kind: k => KINDS[k] || k,
        timeline(rows) {
            if (!rows || !rows.length) return '<div class="text-muted small p-2">Nothing recorded yet.</div>';
            return '<ul class="list-unstyled mb-0">' + rows.map(t => `<li class="border-start border-3 ps-3 pb-2 ms-1" style="border-color:${t.Source === 'CLAIM' ? '#7c3aed' : t.Source === 'PREAUTH' ? '#2563eb' : '#94a3b8'}!important">
                <div class="small"><b>${esc(TpaDesk.kind(t.Kind))}</b> · ${Ipd.dt(t.EventAt)}${t.Amount != null ? ' · ' + Ipd.money(t.Amount) : ''}${t.RefNo ? ' · ref ' + esc(t.RefNo) : ''}${t.ByName ? ' · <span class="text-muted">' + esc(t.ByName) + '</span>' : ''}</div>
                ${t.Extra ? `<div class="small text-muted">${esc(t.Extra)}</div>` : ''}${t.Remarks ? `<div class="small">${esc(t.Remarks)}</div>` : ''}</li>`).join('') + '</ul>';
        },
        csv(name, header, rows) {
            const q = v => '"' + String(v ?? '').replace(/"/g, '""') + '"';
            const blob = new Blob(['﻿' + [header.map(q).join(','), ...rows.map(r => r.map(q).join(','))].join('\r\n')], { type: 'text/csv;charset=utf-8' });
            const a = document.createElement('a'); a.href = URL.createObjectURL(blob); a.download = name; a.click(); setTimeout(() => URL.revokeObjectURL(a.href), 2000);
        }
    };
})();
