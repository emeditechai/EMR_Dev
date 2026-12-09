/* LAB > Modify Lab Bill (Views/LabModifyBill/Index.cshtml, SQLScripts/2608).
   Server values in window.LabModifyBill; bill links are encrypted by the server. The procedure checks every rule again. */
(function () {
    'use strict';
    const cfg = window.LabModifyBill || {};
    const doctors = cfg.doctors || [];
    const $ = (id) => document.getElementById(id);
    const esc = (v) => String(v ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
    const token = () => document.querySelector('input[name="__RequestVerificationToken"]')?.value || '';
    const pad = (n) => String(n).padStart(2, '0');
    const iso = (d) => `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
    const fmt = (v, time) => {
        if (!v) return '';
        const d = new Date(v); if (isNaN(d)) return esc(v);
        const s = d.toLocaleDateString('en-IN', { day: '2-digit', month: 'short', year: 'numeric' });
        return time ? `${s} ${d.toLocaleTimeString('en-IN', { hour: '2-digit', minute: '2-digit' })}` : s;
    };
    const money = (v) => '' + (window.emrCurrency?.symbol ?? '\u20B9') + '' + Number(v || 0).toLocaleString((window.emrCurrency?.culture ?? 'en-IN'), { minimumFractionDigits: (window.emrCurrency?.decimals ?? 2), maximumFractionDigits: (window.emrCurrency?.decimals ?? 2) });
    const toast = (m, k) => (window.toastr ? toastr[k || 'success'](m) : alert(m));
    const fail = (m) => (window.Swal ? Swal.fire({ icon: 'error', title: 'Not done', text: m }) : alert(m));
    const badge = (locked) => locked
        ? '<span class="lmb-badge locked"><i class="bi bi-lock-fill"></i>Calculated</span>'
        : '<span class="lmb-badge open"><i class="bi bi-unlock"></i>Not calculated</span>';

    async function call(url, opts) {
        let res;
        try { res = await fetch(url, Object.assign({ headers: { 'X-Requested-With': 'XMLHttpRequest' } }, opts || {})); }
        catch { throw new Error('The server could not be reached. Check the connection and try again.'); }
        let body = null;
        try { body = await res.json(); } catch { /* not JSON */ }
        if (!body) throw new Error(res.status === 401 || res.redirected ? 'Your session has ended. Sign in again.' : `The request failed (${res.status}).`);
        if (!body.success) throw new Error(body.error || body.message || 'The request could not be completed.');
        return body.data;
    }

    // ── filters ─────────────────────────────────────────────────────────────────────────────────────────────
    let bills = [], current = null;
    const modal = new bootstrap.Modal($('mdl'));

    function setRange(days) {
        const to = new Date(), from = new Date();
        if (days === 1) { to.setDate(to.getDate() - 1); from.setDate(from.getDate() - 1); }
        else if (days > 1) from.setDate(from.getDate() - (days - 1));
        $('fFrom').value = iso(from); $('fTo').value = iso(to);
    }

    async function load() {
        const f = $('fFrom').value, t = $('fTo').value;
        if (!f || !t) return fail('Choose the from and to dates.');
        if (t < f) return fail('The to date is before the from date.');
        if ((new Date(t) - new Date(f)) / 86400000 > 366) return fail('Choose a period of one year or less.');
        const q = new URLSearchParams({ from: f, to: t, search: $('fSearch').value.trim(), refDoctorId: $('fDoctor').value, state: $('fState').value });
        $('rows').innerHTML = '<tr><td colspan="7" class="text-muted small p-3"><span class="spinner-border spinner-border-sm me-2"></span>Loading…</td></tr>';
        try {
            const d = await call(`${cfg.urls.bills}?${q}`);
            bills = d.rows || [];
            $('billCount').textContent = `${bills.length}${d.capped ? '+ (first 500 - narrow the search)' : ''} bill${bills.length === 1 ? '' : 's'}`;
            render();
        } catch (e) {
            $('rows').innerHTML = `<tr><td colspan="7" class="text-danger small p-3">${esc(e.message)}</td></tr>`;
            $('billCount').textContent = '';
        }
    }

    function render() {
        if (!bills.length) { $('rows').innerHTML = '<tr><td colspan="7" class="text-muted small p-3">No active LAB bills match.</td></tr>'; return; }
        $('rows').innerHTML = bills.map((b, i) => {
            const r = b.row, locked = !!r.IsCommissioned;
            const act = !locked && cfg.canChange
                ? `<button type="button" class="btn btn-sm btn-outline-primary" data-i="${i}"><i class="bi bi-pencil me-1"></i>Change doctor</button>`
                : `<button type="button" class="btn btn-sm btn-outline-secondary" data-i="${i}"><i class="bi bi-eye me-1"></i>View</button>`;
            return `<tr>
                <td><div class="lmb-billno">${esc(r.BillNo || '#' + r.LabOrderId)}</div><div class="small text-muted">${fmt(r.BillDate, true)}${r.IsB2B ? ' · B2B' : ''}</div></td>
                <td><div class="fw-semibold">${esc(r.PatientName)}</div><div class="small text-muted">${esc(r.Uhid || '')}${r.Mobile ? ' · ' + esc(r.Mobile) : ''}</div></td>
                <td>${r.RefDoctorName ? esc(r.RefDoctorName) : '<span class="text-muted">No referral doctor</span>'}</td>
                <td class="text-end">${money(r.TotalAmount)}</td>
                <td>${badge(locked)}</td>
                <td class="text-center">${r.Changes ? `<span class="badge text-bg-info">${r.Changes}</span>` : '<span class="text-muted">—</span>'}</td>
                <td class="text-end">${act}</td></tr>`;
        }).join('');
    }

    // ── one bill ────────────────────────────────────────────────────────────────────────────────────────────
    async function open(i) {
        const b = bills[i]; if (!b) return;
        $('mTitle').textContent = 'LAB bill ' + (b.row.BillNo || '');
        $('mBody').innerHTML = '<div class="text-muted small"><span class="spinner-border spinner-border-sm me-2"></span>Loading…</div>';
        $('mSave').classList.add('d-none');
        modal.show();
        try {
            const d = await call(b.detailUrl);
            current = { url: b.detailUrl, bill: d.bill };
            renderDetail(d);
        } catch (e) {
            current = null;
            $('mBody').innerHTML = `<div class="alert alert-danger mb-0">${esc(e.message)}</div>`;
        }
    }

    function renderDetail(d) {
        const h = d.bill, locked = !!h.IsCommissioned, can = !locked && cfg.canChange;
        const facts = (k, v) => v ? `<div><div class="k">${k}</div><div class="v">${v}</div></div>` : '';
        let html = `<div class="lmb-facts mb-3">
            ${facts('Bill', esc(h.BillNo) + (h.IsB2B ? ' <span class="badge text-bg-secondary">B2B</span>' : ''))}${facts('Date', fmt(h.BillDate, true))}
            ${facts('Patient', esc(h.PatientName) + `<div class="small text-muted fw-normal">${esc(h.Uhid || '')}${h.Mobile ? ' · ' + esc(h.Mobile) : ''}</div>`)}
            ${facts('Amount', money(h.TotalAmount))}
            ${facts('Referral doctor now', h.RefDoctorName ? esc(h.RefDoctorName) : '<span class="text-muted">None</span>')}
            ${facts('Commission', badge(locked))}</div>`;
        if (locked)
            html += `<div class="alert alert-danger py-2 small"><i class="bi bi-lock-fill me-1"></i>The doctor commission of this bill is already calculated
                ${h.CommissionDoctor ? 'for <b>' + esc(h.CommissionDoctor) + '</b>' : ''}${h.CommissionedOn ? ' on ' + fmt(h.CommissionedOn, true) : ''}. The referral doctor can no longer be changed.</div>`;
        else if (!cfg.canChange)
            html += '<div class="alert alert-secondary py-2 small">You may view this bill but not change its referral doctor.</div>';
        if (can) {
            html += `<div class="row g-2 mb-2">
                <div class="col-md-7"><label class="form-label small fw-semibold" for="mDoctor">New referral doctor <span class="text-danger">*</span></label>
                    <select id="mDoctor" class="form-select"><option value="">-- Choose --</option><option value="0">No referral doctor (self)</option>
                    ${doctors.map((x) => `<option value="${x.id}" ${x.id === h.RefDoctorId ? 'disabled' : ''}>${esc(x.name)}${x.dept ? ' (' + esc(x.dept) + ')' : ''}${x.id === h.RefDoctorId ? ' - current' : ''}</option>`).join('')}</select></div>
                <div class="col-md-5"><label class="form-label small fw-semibold" for="mReason">Reason <span class="text-danger">*</span></label>
                    <textarea id="mReason" class="form-control" rows="1" maxlength="300" placeholder="Why the doctor is changed"></textarea></div></div>
                <div class="small text-muted">Reports, prints and the doctor commission use the new doctor. The change is logged with your name and reason.</div>`;
        }
        const items = d.items || [];
        html += `<div class="lmb-sub">Tests on the bill (${items.length})</div><div class="table-responsive"><table class="table table-sm small mb-0">
            <thead><tr><th>#</th><th>Test / package</th><th class="text-end">Price</th><th>Commission</th></tr></thead><tbody>
            ${items.map((t, i) => `<tr class="${t.IsActive === false ? 'text-decoration-line-through text-muted' : ''}"><td>${i + 1}</td><td>${esc(t.TestName)}${t.ItemType === 'P' ? ' <span class="badge text-bg-light">package</span>' : ''}</td>
                <td class="text-end">${money(t.Price)}</td><td>${t.IsCommissioned ? '<span class="text-danger small">calculated</span>' : '<span class="text-muted small">—</span>'}</td></tr>`).join('')}
            </tbody></table></div>`;
        const hist = d.history || [];
        html += `<div class="lmb-sub">Change history (${hist.length})</div>` + (hist.length ? `<div class="table-responsive"><table class="table table-sm small mb-0">
            <thead><tr><th>When</th><th>From</th><th>To</th><th>Reason</th><th>By</th></tr></thead><tbody>
            ${hist.map((x) => `<tr><td class="text-nowrap">${fmt(x.CreatedOn, true)}</td><td>${esc(x.OldValueText)}</td><td class="fw-semibold">${esc(x.NewValueText)}</td><td>${esc(x.Reason)}</td><td>${esc(x.ChangedBy || '')}</td></tr>`).join('')}
            </tbody></table></div>` : '<div class="small text-muted">No change made yet.</div>');
        $('mBody').innerHTML = html;
        $('mSave').classList.toggle('d-none', !can);
        if (can && window.jQuery && jQuery.fn.select2)
            jQuery('#mDoctor').select2({ theme: 'bootstrap-5', dropdownParent: jQuery('#mdl'), width: '100%', placeholder: '-- Choose --' });
    }

    async function save() {
        if (!current) return;
        const v = $('mDoctor')?.value ?? '', reason = ($('mReason')?.value || '').trim();
        if (v === '') { $('mDoctor').classList.add('is-invalid'); return fail('Choose the new referral doctor (or "No referral doctor").'); }
        if (+v === (current.bill.RefDoctorId || 0)) return fail('This is already the referral doctor of the bill.');
        if (!reason) { $('mReason').classList.add('is-invalid'); $('mReason').focus(); return fail('Enter the reason for changing the referral doctor.'); }
        if (reason.length > 300) return fail('The reason can have at most 300 characters.');
        const name = +v === 0 ? 'No referral doctor' : (doctors.find((x) => x.id === +v) || {}).name;
        if (window.Swal) {
            const ok = await Swal.fire({ icon: 'question', title: 'Change the referral doctor?',
                html: `<div class="small">${esc(current.bill.BillNo)}<br>${esc(current.bill.RefDoctorName || 'No referral doctor')} → <b>${esc(name)}</b></div>`,
                showCancelButton: true, confirmButtonText: 'Change' });
            if (!ok.isConfirmed) return;
        }
        const btn = $('mSave'); btn.disabled = true;
        try {
            const r = await call(cfg.urls.save, {
                method: 'POST',
                headers: { 'Content-Type': 'application/json', 'RequestVerificationToken': token(), 'X-Requested-With': 'XMLHttpRequest' },
                body: JSON.stringify({ id: current.bill.LabOrderId, refDoctorId: +v, reason })
            });
            toast(`${r.BillNo}: referral doctor is now ${r.NewDoctor}.`);
            modal.hide();
            current = null;
            load();
        } catch (e) { fail(e.message); }
        finally { btn.disabled = false; }
    }

    // ── start ───────────────────────────────────────────────────────────────────────────────────────────────
    document.addEventListener('DOMContentLoaded', () => {
        if (cfg.doctorsError) { $('docErr').textContent = 'Referral doctors could not be loaded: ' + cfg.doctorsError; $('docErr').classList.remove('d-none'); }
        $('fDoctor').innerHTML = '<option value="">All doctors</option><option value="0">No referral doctor</option>' +
            doctors.map((x) => `<option value="${x.id}">${esc(x.name)}</option>`).join('');
        setRange(0);
        $('fLoad').addEventListener('click', load);
        $('fSearch').addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); load(); } });
        ['fDoctor', 'fState'].forEach((id) => $(id).addEventListener('change', load));
        document.querySelectorAll('.lmb-quick').forEach((b) => b.addEventListener('click', () => { setRange(+b.dataset.days); load(); }));
        $('rows').addEventListener('click', (e) => { const b = e.target.closest('[data-i]'); if (b) open(+b.dataset.i); });
        $('mSave').addEventListener('click', save);
        $('mBody').addEventListener('input', (e) => e.target.classList.remove('is-invalid'));
        load();
    });
})();
