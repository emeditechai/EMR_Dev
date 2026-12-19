/* IPD > TPA MIS (SQLScripts/2694-2696). Config: window.TpaMisPage */
(function () {
    'use strict';
    const P = window.TpaMisPage, $ = id => document.getElementById(id), esc = v => Ipd.esc(v), money = v => Ipd.money(v), T = window.TpaDesk;
    const CODES = { NONPAYABLE: 'Non-payable items', ROOM: 'Room rent / proportionate', PACKAGE: 'Package difference', COPAY: 'Co-pay / deductible',
        MOU: 'MoU / tariff discount', NOTNECESSARY: 'Not medically necessary', OTHER: 'Other / not given', NONE: 'No deduction' };
    const today = Ipd.local().substring(0, 10);
    $('mTo').value = today; $('mFrom').value = today.substring(0, 8) + '01';
    const n = v => v == null ? '-' : Ipd.num(v).replace(/\.00$/, '');
    const table = (title, head, body, empty) => `<div class="reg-section mb-3"><div class="reg-section-header">${title}</div><div class="reg-section-body p-0">
        ${body.length ? `<div class="table-responsive"><table class="table table-sm ipd-table mb-0"><thead><tr>${head.map(h => `<th class="${h[1] || ''}">${h[0]}</th>`).join('')}</tr></thead><tbody>${body.join('')}</tbody></table></div>` : `<div class="text-muted small p-3">${empty}</div>`}</div></div>`;

    async function load() {
        $('misBody').innerHTML = '<div class="text-muted small">Loading…</div>';
        try {
            const q = new URLSearchParams({ fromDate: $('mFrom').value, toDate: $('mTo').value, allBranches: !!$('mAll')?.checked });
            const d = await Ipd.get(P.base + 'MisData?' + q);
            const R = 'text-end';
            const tat = table('Turnaround per insurer / TPA (pre-auths started and claims billed in the period)',
                [['Insurer / TPA'], ['Pre-auths', R], ['Decision (avg min)', R], ['In time', R], ['Final auth (avg min)', R], ['Rejected', R], ['Claims', R], ['Bill → submit (days)', R], ['Submit → money (days)', R]],
                (d.tat || []).map(r => `<tr><td>${esc(r.PayerName)}</td><td class="${R}">${r.PreAuths}</td><td class="${R}">${n(r.AvgDecisionMinutes)}</td>
                    <td class="${R}">${r.Decided ? Math.round(r.DecidedInTime * 100 / r.Decided) + ' %' : '-'}</td><td class="${R}">${n(r.AvgFinalMinutes)}</td>
                    <td class="${R} ${r.Rejected ? 'text-danger' : ''}">${r.Rejected}</td><td class="${R}">${r.Claims}</td><td class="${R}">${n(r.AvgSubmitDays)}</td><td class="${R}">${n(r.AvgSettleDays)}</td></tr>`),
                'No pre-authorisations in the period.');
            const ded = table('Deductions by insurer / TPA and reason (settlements in the period)',
                [['Insurer / TPA'], ['Reason'], ['Settlements', R], ['Received', R], ['TDS', R], ['Deducted', R]],
                (d.deductions || []).map(r => `<tr><td>${esc(r.PayerName)}</td><td>${esc(CODES[r.DeductionCode] || r.DeductionCode)}</td><td class="${R}">${r.Settlements}</td>
                    <td class="${R}">${money(r.Received)}</td><td class="${R}">${money(r.Tds)}</td><td class="${R} ${r.Disallowed > 0 ? 'text-danger' : ''}">${money(r.Disallowed)}</td></tr>`),
                'No settlements in the period.');
            const rec = table('TPA receivable now (claims outstanding, by age of the bill)',
                [['Insurer / TPA'], ['Claims', R], ['Outstanding', R], ['0-30 days', R], ['31-60', R], ['61-90', R], ['Over 90', R], ['Not yet submitted', R]],
                (d.receivable || []).map(r => `<tr><td>${esc(r.PayerName)}</td><td class="${R}">${r.Claims}</td><td class="${R} fw-semibold">${money(r.Outstanding)}</td>
                    <td class="${R}">${money(r.Upto30)}</td><td class="${R}">${money(r.D31to60)}</td><td class="${R}">${money(r.D61to90)}</td><td class="${R} ${r.Over90 > 0 ? 'text-danger' : ''}">${money(r.Over90)}</td><td class="${R}">${money(r.NotSubmitted)}</td></tr>`),
                'Nothing outstanding.');
            const unb = table('Open stays on insurance: approved, not yet billed',
                [['Insurer / TPA'], ['Stays', R], ['Approved so far', R]],
                (d.unbilled || []).map(r => `<tr><td>${esc(r.PayerName)}</td><td class="${R}">${r.Stays}</td><td class="${R}">${money(r.Approved)}</td></tr>`),
                'No open insurance stays.');
            const pen = table('Pending now: not intimated, queries open, final auth waiting, claims to submit',
                [['Status'], ['IP no.'], ['Patient'], ['Insurer / TPA'], ['Since'], ['Days', R], ['Due']],
                (d.pending || []).map(r => `<tr class="${r.Overdue ? 'table-danger' : ''}"><td>${T.chip(r.Status)}</td><td>${esc(r.IpNo)}</td><td>${esc(r.PatientName)}</td><td>${esc(r.PayerName || '-')}</td>
                    <td>${Ipd.dt(r.Since)}</td><td class="${R}">${r.DaysInStatus}</td><td>${r.DueAt ? Ipd.dt(r.DueAt) : ''}</td></tr>`),
                'Nothing pending.');
            $('misBody').innerHTML = tat + ded + rec + unb + pen;
        } catch (e) { $('misBody').innerHTML = `<div class="text-danger small">${esc(e.message)}</div>`; }
    }
    $('mGo').addEventListener('click', load);
    load();
})();
