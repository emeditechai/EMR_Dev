/* IPD > Doctor Visit Charges, ward-wise (SQLScripts/2434, 2625). A charge belongs to a ward; the doctor (blank = all doctors),
   visit type (ALL = every type) and tariff category (blank = all) are optional. Charges from before 2625 have no ward and
   are not used until a ward is chosen for them. */
(function () {
    'use strict';
    const P = window.IpdPage, $ = id => document.getElementById(id);
    let L = { wards: [], doctors: [], tariffCategories: [] }, rows = [];
    const opt = (v, t) => `<option value="${Ipd.esc(v)}">${Ipd.esc(t)}</option>`;
    const iso = v => v ? String(v).slice(0, 10) : '';
    const modal = () => bootstrap.Modal.getOrCreateInstance($('feeModal'));

    async function lookups() {
        L = await Ipd.get(P.base + 'Lookups');
        const wards = (L.wards || []).map(w => opt(w.Id, w.Name + (w.WardType ? ' · ' + w.WardType : '') + (w.Beds != null ? ' · ' + w.Beds + ' beds' : ''))).join('');
        const docs = (L.doctors || []).map(d => opt(d.Id, d.Name + (d.Departments ? ' · ' + d.Departments : ''))).join('');
        $('fWard').innerHTML = '<option value="">All wards</option>' + wards;
        $('mWard').innerHTML = '<option value="">Choose…</option>' + wards;
        $('fDoctor').innerHTML = '<option value="">All</option>' + docs;
        $('mDoctor').innerHTML = '<option value="">All doctors</option>' + docs;
        $('mCat').innerHTML = '<option value="">All categories</option>' + (L.tariffCategories || []).map(c => opt(c.Id, c.Name)).join('');
    }
    function status(r) {
        if (!r.IsActive) return '<span class="ipd-pill st-CANCELLED">Removed</span>';
        if (r.NoWard) return '<span class="ipd-pill st-CANCELLED" title="Saved before charges were ward-wise: edit it and choose a ward">No ward · not used</span>';
        return r.IsCurrent ? '<span class="ipd-pill st-ADMITTED">Current</span>' : '<span class="ipd-pill muted">Not in force today</span>';
    }
    const filters = () => new URLSearchParams({ wardId: $('fWard').value, doctorId: $('fDoctor').value, search: $('fSearch').value.trim(), includeInactive: $('fInactive').checked });
    // Excel / CSV built on the server: ask for the encrypted download address of the filters in use, then open it
    document.querySelectorAll('[data-fee-export]').forEach(b => b.addEventListener('click', async () => {
        b.disabled = true;
        try {
            const q = filters(); q.set('format', b.dataset.feeExport);
            const r = await Ipd.get(P.base + 'ExportLink?' + q);
            if (r && r.url) window.location.href = r.url;
        } catch (e) { Ipd.error(e.message); }
        finally { setTimeout(() => { b.disabled = false; }, 1500); }
    }));
    async function load() {
        $('rows').innerHTML = '<tr><td colspan="10" class="text-muted small">Loading…</td></tr>';
        try {
            const q = filters();
            rows = await Ipd.get(P.base + 'ListData?' + q) || [];
            // wards where a visit cannot be charged today: no current charge for all doctors
            const covered = new Set(rows.filter(r => r.IsCurrent && r.DoctorId == null).map(r => r.WardId));
            const missing = (L.wards || []).filter(w => !covered.has(w.Id) && (!$('fWard').value || String(w.Id) === $('fWard').value)).map(w => w.Name);
            const legacy = rows.filter(r => r.IsActive && r.NoWard).length;
            $('noFee').innerHTML = (missing.length && !$('fDoctor').value ? `<div><i class="bi bi-exclamation-triangle text-warning me-1"></i>No current charge for all doctors (a visit there is charged only to a doctor with an own charge): ${missing.map(Ipd.esc).join(', ')}</div>` : '')
                + (legacy ? `<div><i class="bi bi-info-circle text-primary me-1"></i>${legacy} charge(s) saved per doctor without a ward are not used any more: edit them and choose a ward, or remove them.</div>` : '');
            $('rows').innerHTML = rows.length ? rows.map(r => `<tr class="${r.IsActive && !r.NoWard ? '' : 'text-muted'}">
                <td class="fw-semibold">${Ipd.esc(r.WardName || '—')}</td>
                <td>${r.DoctorId == null ? '<span class="text-muted">All doctors</span>' : Ipd.esc(r.DoctorName)}</td>
                <td class="small">${Ipd.esc(r.VisitTypeName)}</td>
                <td class="small">${Ipd.esc(r.TariffCategoryName)}</td>
                <td class="text-end fw-semibold">${Ipd.money(r.Rate)}</td>
                <td class="small">${Ipd.date(r.EffectiveFrom)} → ${r.EffectiveTo ? Ipd.date(r.EffectiveTo) : 'open'}</td>
                <td class="small text-muted">${Ipd.esc(r.Remarks || '')}</td>
                <td>${status(r)}</td>
                <td class="small">${Ipd.esc(r.ModifiedByName || '')}<div class="text-muted">${Ipd.dt(r.ModifiedAt)}</div></td>
                <td class="text-nowrap">${r.IsActive ? `<button type="button" class="btn btn-sm btn-light border" data-edit="${r.FeeId}" title="Edit"><i class="bi bi-pencil"></i></button>
                    <button type="button" class="btn btn-sm btn-light border text-danger" data-del="${r.FeeId}" title="Remove"><i class="bi bi-trash"></i></button>` : ''}</td></tr>`).join('')
                : '<tr><td colspan="10" class="text-muted small">No visit charges yet. Use “Add charge” to set the visit charge of a ward.</td></tr>';
        } catch (e) { $('rows').innerHTML = `<tr><td colspan="10" class="text-danger small">${Ipd.esc(e.message)}</td></tr>`; }
    }
    function open(r) {
        $('mTitle').textContent = r ? 'Edit visit charge' : 'Add visit charge';
        $('mId').value = r ? r.FeeId : '';
        $('mWard').value = r ? (r.WardId || '') : ($('fWard').value || '');
        $('mDoctor').value = r ? (r.DoctorId || '') : ($('fDoctor').value || '');
        $('mVisit').value = r ? (r.VisitType || 'ALL') : 'ALL';
        $('mCat').value = r ? (r.TariffCategoryId || '') : '';
        $('mRate').value = r ? r.Rate : '';
        $('mFrom').value = r ? iso(r.EffectiveFrom) : new Date().toISOString().slice(0, 10);
        $('mTo').value = r ? iso(r.EffectiveTo) : '';
        $('mRemarks').value = r ? r.Remarks || '' : '';
        modal().show();
    }
    $('btnNew').addEventListener('click', () => open(null));
    $('rows').addEventListener('click', async e => {
        const ed = e.target.closest('[data-edit]'), del = e.target.closest('[data-del]');
        if (ed) open(rows.find(r => String(r.FeeId) === ed.dataset.edit));
        if (del) {
            if (!await Ipd.confirm('Remove this visit charge?', 'Visits already charged keep their amount.', 'Remove')) return;
            const r = await Ipd.post(P.base + 'Remove?id=' + del.dataset.del, {});
            if (!r.success) return Ipd.error(r.error);
            Ipd.toast('Removed'); load();
        }
    });
    $('mSave').addEventListener('click', async () => {
        const body = {
            feeId: $('mId').value ? Number($('mId').value) : null, wardId: Number($('mWard').value) || null, doctorId: Number($('mDoctor').value) || null,
            visitType: $('mVisit').value || 'ALL', tariffCategoryId: Number($('mCat').value) || null, rate: Number($('mRate').value) || 0,
            effectiveFrom: $('mFrom').value, effectiveTo: $('mTo').value || null, remarks: $('mRemarks').value.trim() || null
        };
        if (!body.wardId) return Ipd.error('Choose the ward.');
        if (body.rate <= 0) return Ipd.error('Enter the charge per visit.');
        if (!body.effectiveFrom) return Ipd.error('Enter the effective-from date.');
        const b = $('mSave'); b.disabled = true;
        try {
            const r = await Ipd.post(P.base + 'Save', body);
            if (!r.success) return Ipd.error(r.error);
            modal().hide(); Ipd.toast('Saved'); load();
        } finally { b.disabled = false; }
    });
    $('fLoad').addEventListener('click', load);
    $('fWard').addEventListener('change', load);
    $('fDoctor').addEventListener('change', load);
    $('fInactive').addEventListener('change', load);
    $('fSearch').addEventListener('keydown', e => { if (e.key === 'Enter') load(); });
    lookups().then(load).catch(e => Ipd.error(e.message));
})();
