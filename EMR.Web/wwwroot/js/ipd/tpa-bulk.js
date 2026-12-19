/* IPD > TPA Bulk Settlement (SQLScripts/2695-2696). Config: window.TpaBulkPage */
(function () {
    'use strict';
    const P = window.TpaBulkPage, $ = id => document.getElementById(id), esc = v => Ipd.esc(v), money = v => Ipd.money(v);
    const CODES = [['NONPAYABLE', 'Non-payable items'], ['ROOM', 'Room rent / proportionate'], ['PACKAGE', 'Package difference'], ['COPAY', 'Co-pay / deductible'],
        ['MOU', 'MoU / tariff discount'], ['NOTNECESSARY', 'Not medically necessary'], ['OTHER', 'Other']];
    let rows = [], first = true;
    $('bOn').value = Ipd.local().substring(0, 10); $('bOn').max = $('bOn').value;

    async function load() {
        const tpa = $('bTpa').value;
        try {
            const d = await Ipd.get(P.base + 'BulkData' + (tpa ? '?insuranceTpaId=' + tpa : ''));
            if (first) {
                $('bTpa').insertAdjacentHTML('beforeend', (d.tpas || []).map(t => `<option value="${t.InsuranceTpaId}">${esc(t.Name)}</option>`).join(''));
                $('bMode').innerHTML = (d.modes || []).map(m => `<option value="${esc(m.MethodCode)}">${esc(m.MethodName)}</option>`).join('');
                first = false;
            }
            $('remitBox').classList.toggle('d-none', !d.remittanceUpload || !tpa);
            rows = d.rows || []; render();
        } catch (e) { $('rows').innerHTML = `<tr><td colspan="9" class="text-danger small p-3">${esc(e.message)}</td></tr>`; }
    }

    function render() {
        if (!$('bTpa').value) { $('rows').innerHTML = '<tr><td colspan="9" class="text-muted small p-3">Choose the insurer / TPA.</td></tr>'; total(); return; }
        if (!rows.length) { $('rows').innerHTML = '<tr><td colspan="9" class="text-muted small p-3">No submitted claims wait for money from this payer.</td></tr>'; total(); return; }
        const inp = (cls, v) => `<input type="number" min="0" step="0.01" class="form-control form-control-sm ${cls}" value="${v || ''}">`;
        $('rows').innerHTML = rows.map(r => `<tr data-id="${r.ClaimId}" data-out="${r.Outstanding}">
            <td>${esc(r.ClaimNo)}<div class="small text-muted">${esc(r.BillNo)} · ${esc(r.Status)}</div></td>
            <td>${esc(r.PatientName)}<div class="small text-muted">${esc(r.IpNo)}</div></td>
            <td class="text-end">${money(r.Outstanding)}</td>
            <td>${inp('b-amt')}</td><td>${inp('b-tds')}</td><td>${inp('b-dis')}</td>
            <td><select class="form-select form-select-sm b-code"><option value="">--</option>${CODES.map(c => `<option value="${c[0]}">${c[1]}</option>`).join('')}</select></td>
            <td><input class="form-control form-control-sm b-why" maxlength="300"></td>
            <td><select class="form-select form-select-sm b-act"><option value="PATIENT">from the patient</option><option value="WRITEOFF">write-off (approval)</option></select></td></tr>`).join('');
        document.querySelectorAll('#rows input').forEach(i => i.addEventListener('input', total));
        total();
    }

    function lines() {
        return [...document.querySelectorAll('#rows tr[data-id]')].map(tr => {
            const v = c => Number(tr.querySelector(c).value) || 0;
            return { tr, ClaimId: Number(tr.dataset.id), Outstanding: Number(tr.dataset.out), Amount: v('.b-amt'), Tds: v('.b-tds'), Disallowed: v('.b-dis'),
                DeductionCode: tr.querySelector('.b-code').value || null, Reason: tr.querySelector('.b-why').value.trim() || null, Action: tr.querySelector('.b-act').value };
        }).filter(l => l.Amount + l.Tds + l.Disallowed > 0);
    }

    function total() {
        const ls = lines(), s = k => ls.reduce((a, l) => a + l[k], 0);
        document.querySelectorAll('#rows tr[data-id]').forEach(tr => {
            const l = ls.find(x => x.tr === tr); tr.classList.toggle('table-danger', !!l && l.Amount + l.Tds + l.Disallowed > l.Outstanding + 0.001);
        });
        $('bTotal').innerHTML = ls.length ? `${ls.length} claim(s) · received <b>${money(s('Amount'))}</b> (the UTR amount) · TDS <b>${money(s('Tds'))}</b> · deducted <b>${money(s('Disallowed'))}</b>` : '';
    }

    $('bTpa').addEventListener('change', load);
    // 2697 option: remittance advice CSV fills the claim lines (claim no. or TPA claim ref., amount, TDS, deducted, code, reason)
    $('remitFile')?.addEventListener('change', async e => { const f = e.target.files[0]; if (f) $('remitText').value = await f.text(); });
    $('remitFill')?.addEventListener('click', () => {
        let ok = 0; const miss = [];
        $('remitText').value.split(/\r?\n/).map(l => l.trim()).filter(l => l && !/^claim/i.test(l)).forEach(l => {
            const c = l.split(/[,;\t]/).map(x => x.trim().replace(/^"|"$/g, ''));
            const r = rows.find(x => x.ClaimNo === c[0] || (x.TpaClaimRef && x.TpaClaimRef === c[0]));
            const tr = r && document.querySelector(`#rows tr[data-id="${r.ClaimId}"]`);
            if (!tr) { miss.push(c[0]); return; }
            const set = (cls, v) => { if (v !== undefined && v !== '') tr.querySelector(cls).value = v; };
            set('.b-amt', c[1]); set('.b-tds', c[2]); set('.b-dis', c[3]);
            if (c[4]) tr.querySelector('.b-code').value = c[4].toUpperCase();
            set('.b-why', c[5]); ok++;
        });
        total();
        $('remitMsg').innerHTML = `${ok} claim(s) filled.` + (miss.length ? ` <span class="text-danger">Not found in the list: ${esc(miss.join(', '))}</span>` : '');
    });
    $('bSave')?.addEventListener('click', async () => {
        const ls = lines();
        if (!ls.length) return Ipd.error('Enter an amount on at least one claim.');
        if (ls.some(l => l.Amount + l.Tds + l.Disallowed > l.Outstanding + 0.001)) return Ipd.error('A claim gets more than its outstanding (marked red).');
        if (ls.some(l => l.Disallowed > 0 && (!l.DeductionCode || !l.Reason))) return Ipd.error('Give the deduction reason and the TPA\'s reason on every claim with a deduction.');
        if (!$('bUtr').value.trim()) return Ipd.error('Enter the UTR / cheque number.');
        const rec = ls.reduce((a, l) => a + l.Amount, 0);
        if (!await Ipd.confirm('Save the settlement?', `${ls.length} claim(s), ${money(rec)} received under UTR <b>${esc($('bUtr').value.trim())}</b>. All claims are saved together, or none.`, 'Save')) return;
        const r = await Ipd.post(P.base + 'BulkSave', { settledOn: $('bOn').value, mode: $('bMode').value, utrNo: $('bUtr').value.trim(), remarks: $('bRem').value.trim() || null,
            lines: ls.map(({ tr, Outstanding, ...l }) => ({ ...l, Action: l.Disallowed > 0 ? l.Action : null, DeductionCode: l.Disallowed > 0 ? l.DeductionCode : null })) });
        if (!r.success) return Ipd.error(r.error);
        Ipd.toast(`${r.data.Claims} claim(s) settled`); $('bUtr').value = ''; load();
    });
    load();
})();
