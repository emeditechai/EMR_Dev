// Doctor IP / Agent IP Commission page: the Select tests dialog (omit / include tests or whole bills, save, calculate).
// Kept out of Views/DoctorIpCommission/Index.cshtml: EMR.Web is at the C# string-literal limit (CS8103). The view sets window.ipCommission.
(function () {
    const cfg = window.ipCommission || {};
    const from = cfg.from, to = cfg.to, idParam = cfg.idParam;
    const modalEl = document.getElementById('ipTestsModal');
    const modal = bootstrap.Modal.getOrCreateInstance(modalEl);
    const body = document.getElementById('ipTests');
    const saveBtn = document.getElementById('ipSave');
    const calcBtn = document.getElementById('ipSaveCalc');
    const canOmit = !!saveBtn;
    const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
    const money = n => Number(n || 0).toLocaleString(cfg.culture, { minimumFractionDigits: cfg.decimals, maximumFractionDigits: cfg.decimals });
    const day = d => new Date(d).toLocaleDateString('en-GB', { day: '2-digit', month: 'short', year: 'numeric' });
    const token = () => document.querySelector('#ipCalcForm input[name="__RequestVerificationToken"]').value;
    let doctorId = null, tests = [], changed = false;

    document.querySelectorAll('.ip-select').forEach(b => b.addEventListener('click', () => open(b.dataset.doctor, b.dataset.name)));

    async function open(id, name) {
        doctorId = id; changed = false;
        document.getElementById('ipTestsTitle').innerHTML = '<i class="bi bi-list-check me-2"></i>Select tests - ' + esc(name);
        document.getElementById('ipFilter').value = '';
        document.getElementById('ipReason').value = '';
        body.innerHTML = '<tr><td colspan="8" class="text-center text-muted py-4"><span class="spinner-border spinner-border-sm me-2"></span>Loading tests...</td></tr>';
        document.getElementById('ipTotals').textContent = '';
        modal.show();
        try {
            const res = await fetch(cfg.pendingTestsUrl + '?' + new URLSearchParams({ [idParam]: id, fromDate: from, toDate: to }));
            if (!(res.headers.get('content-type') || '').includes('json')) { location.reload(); return; }
            const data = await res.json();
            if (!data.success) { body.innerHTML = '<tr><td colspan="8" class="text-center text-danger py-4">' + esc(data.message) + '</td></tr>'; return; }
            tests = data.tests.map(t => ({ ...t, include: !t.Is_Omitted }));
            render();
        } catch { body.innerHTML = '<tr><td colspan="8" class="text-center text-danger py-4">Could not load the tests. Try again.</td></tr>'; }
    }

    function shown() {
        const q = document.getElementById('ipFilter').value.trim().toLowerCase();
        return tests.filter(t => !q || [t.BillNo, t.Patient_Name, t.Test_Code, t.Test_Name].some(v => String(v ?? '').toLowerCase().includes(q)));
    }

    function render() {
        const rows = shown();
        // one header row per bill with its own tick: omit / include the whole lab bill, or test by test below it
        let lastBill = null;
        const billRow = t => {
            const its = rows.filter(x => x.LabOrderId === t.LabOrderId), on = its.filter(x => x.include).length;
            return `<tr class="table-light ip-billrow"><td class="ps-3"><input type="checkbox" class="form-check-input ip-bill" data-bill="${t.LabOrderId}" ${on === its.length ? 'checked' : ''} ${canOmit ? '' : 'disabled'} title="Include / omit the whole bill"></td>
                <td colspan="7" class="small"><span class="font-monospace fw-semibold">${esc(t.BillNo)}</span> <span class="text-muted">· ${day(t.Order_Date)} · ${esc(t.Patient_Name)} · ${on} of ${its.length} test(s) included</span></td></tr>`;
        };
        const billed = t => Number(t.Discount_Amount) > 0
            ? `<div class="small text-muted text-decoration-line-through">${money(t.Rate_Amount)}</div><div class="small text-danger">- ${money(t.Discount_Amount)} (${Number(t.Discount_Percent).toFixed(2)}%)</div><div>${money(t.Billed_Amount)}</div>`
            : money(t.Billed_Amount);
        body.innerHTML = rows.length ? rows.map(t => (t.LabOrderId !== lastBill ? (lastBill = t.LabOrderId, billRow(t)) : '') + `
            <tr class="${t.include ? '' : 'table-secondary text-muted'}">
                <td class="ps-3"><input type="checkbox" class="form-check-input ip-chk" data-id="${t.LabOrderItemId}" ${t.include ? 'checked' : ''} ${canOmit ? '' : 'disabled'}></td>
                <td class="small font-monospace">${esc(t.BillNo)}</td>
                <td class="small">${day(t.Order_Date)}</td>
                <td>${esc(t.Patient_Name)}</td>
                <td><div class="${t.include ? 'fw-semibold' : 'text-decoration-line-through'}">${esc(t.Test_Name)}</div>
                    <div class="small text-muted">${esc(t.Test_Code || '')} · ${esc(t.Item_Type)}${t.Is_Omitted ? ' · <span class="text-secondary"><i class="bi bi-slash-circle me-1"></i>omitted' + (t.Omitted_By_Name ? ' by ' + esc(t.Omitted_By_Name) : '') + (t.Omit_Reason ? ': ' + esc(t.Omit_Reason) : '') + '</span>' : ''}${t.Is_Waiting_Payment ? ' · <span class="text-info-emphasis"><i class="bi bi-hourglass me-1"></i>bill not fully paid (due ' + cfg.symbol + money(t.Bill_Balance_Due) + '), waits for payment</span>' : ''}</div></td>
                <td class="text-end">${billed(t)}</td>
                <td class="text-end">${money(t.Commission_Rate)}</td>
                <td class="text-end pe-3 fw-semibold">${t.include ? money(t.Commission_Amount) : '<span class="text-muted">0.00</span>'}</td>
            </tr>`).join('') : '<tr><td colspan="8" class="text-center text-muted py-4">No pending tests.</td></tr>';
        const inc = tests.filter(t => t.include && !t.Is_Waiting_Payment), om = tests.filter(t => !t.include), wt = tests.filter(t => t.include && t.Is_Waiting_Payment);
        document.getElementById('ipTotals').innerHTML =
            `<span class="me-3">Included <strong>${inc.length}</strong> · commission <strong>${(window.emrMoneyText ?? (v => cfg.symbol + v))(money(inc.reduce((a, t) => a + t.Commission_Amount, 0)))}</strong></span>` +
            (wt.length ? `<span class="me-3 text-info-emphasis">Waiting payment <strong>${wt.length}</strong> · ${(window.emrMoneyText ?? (v => cfg.symbol + v))(money(wt.reduce((a, t) => a + t.Commission_Amount, 0)))}</span>` : '') +
            `<span class="text-muted">Omitted <strong>${om.length}</strong> · ${(window.emrMoneyText ?? (v => cfg.symbol + v))(money(om.reduce((a, t) => a + t.Commission_Amount, 0)))}</span>`;
        const all = document.getElementById('ipAll');
        all.disabled = !canOmit || !rows.length;
        all.checked = rows.length > 0 && rows.every(t => t.include);
        all.indeterminate = rows.some(t => t.include) && !all.checked;
        body.querySelectorAll('.ip-bill').forEach(b => {
            const its = rows.filter(x => x.LabOrderId == b.dataset.bill);
            b.indeterminate = its.some(x => x.include) && !its.every(x => x.include);
        });
    }

    body.addEventListener('change', e => {
        const b = e.target.closest('.ip-bill');
        if (b) { shown().filter(x => x.LabOrderId == b.dataset.bill).forEach(x => x.include = b.checked); changed = true; render(); return; }
        const c = e.target.closest('.ip-chk'); if (!c) return;
        const t = tests.find(x => x.LabOrderItemId == c.dataset.id); if (t) { t.include = c.checked; changed = true; render(); }
    });
    const setShown = on => { if (!canOmit) return; shown().forEach(t => t.include = on); changed = true; render(); };
    document.getElementById('ipAll').addEventListener('change', e => setShown(e.target.checked));
    document.querySelectorAll('.ip-bulk').forEach(b => b.addEventListener('click', () => setShown(b.dataset.on === '1')));
    document.getElementById('ipFilter').addEventListener('input', render);

    async function save() {
        const omit = tests.filter(t => !t.include && !t.Is_Omitted).map(t => t.LabOrderItemId);
        const include = tests.filter(t => t.include && t.Is_Omitted).map(t => t.LabOrderItemId);
        if (!omit.length && !include.length) return { success: true, omitted: 0, restored: 0 };
        const fd = new FormData();
        fd.append(idParam, doctorId); fd.append('fromDate', from); fd.append('toDate', to);
        fd.append('omitIds', omit.join(',')); fd.append('includeIds', include.join(','));
        fd.append('reason', document.getElementById('ipReason').value);
        fd.append('__RequestVerificationToken', token());
        const res = await fetch(cfg.saveOmittedUrl, { method: 'POST', body: fd });
        if (!(res.headers.get('content-type') || '').includes('json')) { location.reload(); return null; }
        return await res.json();
    }

    async function run(btn, thenCalculate) {
        const old = btn.innerHTML; btn.disabled = true;
        btn.innerHTML = '<span class="spinner-border spinner-border-sm me-1"></span>Saving';
        try {
            const r = await save();
            if (!r) return;
            if (!r.success) { Swal.fire({ icon: 'error', text: r.message }); return; }
            if (thenCalculate) {
                const included = tests.filter(t => t.include && !t.Is_Waiting_Payment).length;
                if (!included) { Swal.fire({ icon: 'warning', text: 'Nothing can be calculated: the remaining tests are omitted or their bills are not fully paid yet. The selection is saved.' }).then(() => location.reload()); return; }
                const ok = await Swal.fire({ icon: 'question', title: 'Calculate commission?', html: `${included} test(s) will be calculated for this ${cfg.party}. Computed tests are locked and will not be calculated again.`, showCancelButton: true, confirmButtonText: 'Calculate' });
                if (!ok.isConfirmed) { if (r.omitted || r.restored) location.reload(); return; }
                document.getElementById('ipCalcDoctor').value = doctorId;
                document.getElementById('ipCalcForm').submit();
                return;
            }
            await Swal.fire({ icon: 'success', title: 'Selection saved', text: `${r.omitted} test(s) omitted, ${r.restored} included again.`, timer: 2200, showConfirmButton: false });
            location.reload();
        } catch { Swal.fire({ icon: 'error', text: 'Could not save the selection. Try again.' }); }
        finally { btn.disabled = false; btn.innerHTML = old; }
    }
    if (saveBtn) saveBtn.addEventListener('click', () => run(saveBtn, false));
    if (calcBtn) calcBtn.addEventListener('click', () => run(calcBtn, true));

    modalEl.addEventListener('hide.bs.modal', e => {
        if (changed && canOmit && !confirm('Close without saving the test selection?')) e.preventDefault();
    });
})();
