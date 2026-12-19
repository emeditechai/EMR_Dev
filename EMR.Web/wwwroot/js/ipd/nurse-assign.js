/* IPD > Nurse Assignment (SQLScripts/2661). Config window.IpdNurse = { base, canAssign, canCancel }.
   Bed view: beds of the ward(s) with their patient and nurses on the date / shift; tick beds and assign. List view: assignments
   of a period with End early / Cancel. */
(function () {
    'use strict';
    const P = window.IpdNurse, E = v => Ipd.esc(v), $ = id => document.getElementById(id), base = P.base;
    const iso = d => { const x = new Date(d); x.setMinutes(x.getMinutes() - x.getTimezoneOffset()); return x.toISOString().slice(0, 10); };
    const today = iso(new Date());
    let L = { staff: [], wards: [], shifts: [] }, B = { beds: [], assignments: [] }, picked = new Set();

    $('fDate').value = today; $('lFrom').value = today; $('lTo').value = iso(new Date(Date.now() + 7 * 864e5));

    async function lookups() {
        L = await Ipd.get(base + 'Lookups');
        const wardOpts = (L.wards || []).map(w => `<option value="${w.WardId}">${E(w.WardName)} (${w.Beds} beds)</option>`).join('');
        $('fWard').insertAdjacentHTML('beforeend', wardOpts); $('cWard').insertAdjacentHTML('beforeend', wardOpts);
        const shiftOpts = (L.shifts || []).map(s => `<option value="${s.ShiftId}">${E(s.ShiftName)}</option>`).join('');
        $('fShift').insertAdjacentHTML('beforeend', shiftOpts); $('aShift').insertAdjacentHTML('beforeend', shiftOpts);
        $('lNurse').insertAdjacentHTML('beforeend', (L.staff || []).filter(s => s.IsNurse).map(s => `<option value="${s.UserId}">${E(s.Name)}</option>`).join(''));
    }

    // ── bed view ──────────────────────────────────────────────────────────────────────────────────────────────────
    async function board() {
        const q = new URLSearchParams({ date: $('fDate').value || today });
        if ($('fWard').value) q.set('wardId', $('fWard').value);
        if ($('fShift').value) q.set('shiftId', $('fShift').value);
        try { B = await Ipd.get(base + 'Board?' + q); } catch (e) { $('wards').innerHTML = `<div class="alert alert-danger">${E(e.message)}</div>`; return; }
        const byBed = {}; (B.assignments || []).forEach(a => (byBed[a.BedId] = byBed[a.BedId] || []).push(a));
        const groups = {}; (B.beds || []).forEach(b => (groups[b.WardName || 'No ward'] = groups[b.WardName || 'No ward'] || []).push(b));
        const occ = (B.beds || []).filter(b => b.AdmissionId), noNurse = occ.filter(b => !byBed[b.BedId]);
        $('bedSummary').innerHTML = `${(B.beds || []).length} beds · ${occ.length} with a patient · <b class="${noNurse.length ? 'text-danger' : 'text-success'}">${noNurse.length} patient bed(s) without a nurse</b>`;
        $('wards').innerHTML = Object.keys(groups).length ? Object.entries(groups).map(([ward, beds]) => `<div class="nu-ward">
            <div class="nu-ward-head"><h6>${E(ward)}</h6><span class="small text-muted">${beds.length} beds</span>
                ${P.canAssign ? `<button type="button" class="btn btn-sm btn-link p-0" data-pickward="${E(ward)}">pick all</button>` : ''}</div>
            <div class="nu-beds">${beds.map(b => {
                const ns = byBed[b.BedId] || [];
                return `<div class="nu-bed ${b.IsIcu ? 'icu' : b.AdmissionId ? 'occ' : ''} ${b.AdmissionId && !ns.length ? 'none' : ''} ${picked.has(b.BedId) ? 'sel' : ''}" data-bed="${b.BedId}">
                    ${P.canAssign ? `<input type="checkbox" class="form-check-input pick" data-pick="${b.BedId}" ${picked.has(b.BedId) ? 'checked' : ''} aria-label="Pick bed ${E(b.BedNumber)}" />` : ''}
                    <div class="no">${E(b.BedNumber)}${b.IsIcu ? ' <span class="badge text-bg-danger">ICU</span>' : ''}</div>
                    <div class="pt">${b.AdmissionId ? E(b.PatientName) + ' · ' + E(b.IpNo) : '<span class="text-muted">Empty bed</span>'}</div>
                    ${ns.map(a => `<span class="nu-chip" title="${E(Ipd.date(a.FromDate))} to ${E(Ipd.date(a.ToDate))}${a.Remarks ? ' · ' + E(a.Remarks) : ''}"><i class="bi bi-person"></i>${E(a.NurseName)} <small>${E(a.ShiftName ? a.ShiftName.split(' (')[0] : 'Whole day')}${a.IsWard ? ' · ward' : ''}</small></span>`).join('')}
                    ${b.AdmissionId && !ns.length ? '<div class="nu-empty"><i class="bi bi-exclamation-triangle"></i> No nurse given</div>' : ''}
                  </div>`;
            }).join('')}</div></div>`).join('') : '<div class="alert alert-light border">No beds in this ward.</div>';
        // nurse-wise load
        const load = {}; (B.assignments || []).forEach(a => { (load[a.NurseName] = load[a.NurseName] || new Set()).add(a.BedId); });
        const rows = Object.entries(load).sort((x, y) => y[1].size - x[1].size);
        $('nurseLoad').innerHTML = rows.length ? rows.map(([n, s]) => `<div class="nl"><span>${E(n)}</span><b>${s.size} bed${s.size > 1 ? 's' : ''}</b></div>`).join('')
            : '<div class="small text-muted">No nurse given for this date and shift.</div>';
        selUi();
    }
    function selUi() {
        if (!$('assignSelBtn')) return;
        $('selCount').textContent = picked.size;
        $('assignSelBtn').classList.toggle('d-none', !picked.size); $('clearSelBtn').classList.toggle('d-none', !picked.size);
    }
    $('wards').addEventListener('change', e => {
        const id = Number(e.target.dataset.pick); if (!id) return;
        e.target.checked ? picked.add(id) : picked.delete(id);
        e.target.closest('.nu-bed').classList.toggle('sel', e.target.checked); selUi();
    });
    $('wards').addEventListener('click', e => {
        const w = e.target.dataset.pickward; if (!w) return;
        (B.beds || []).filter(b => (b.WardName || 'No ward') === w).forEach(b => picked.add(b.BedId)); board();
    });

    // ── list view ─────────────────────────────────────────────────────────────────────────────────────────────────
    async function list() {
        const q = new URLSearchParams({ fromDate: $('lFrom').value || today, toDate: $('lTo').value || today, includeCancelled: $('lCancelled').checked });
        if ($('lNurse').value) q.set('nurseUserId', $('lNurse').value);
        if ($('fWard').value) q.set('wardId', $('fWard').value);
        let D; try { D = await Ipd.get(base + 'List?' + q); } catch (e) { $('listBody').innerHTML = `<tr><td colspan="9" class="text-danger">${E(e.message)}</td></tr>`; return; }
        const rows = D.rows || [];
        $('listBody').innerHTML = rows.length ? rows.map(r => `<tr class="${r.Status === 'CANCELLED' ? 'text-muted text-decoration-line-through' : ''}">
            <td class="fw-semibold">${E(r.NurseName)}</td><td>${E(r.BedNumber)}</td><td>${E(r.WardName || '')}</td><td>${Ipd.date(r.FromDate)}</td><td>${Ipd.date(r.ToDate)}</td>
            <td>${E(r.ShiftName)}</td><td class="small">${E(r.Status === 'CANCELLED' ? 'Cancelled: ' + (r.CancelReason || '') : (r.Remarks || ''))}</td><td class="small">${E(r.CreatedByName || '')}</td>
            <td class="text-nowrap">${r.Status === 'ACTIVE' && P.canAssign ? `<button type="button" class="btn btn-sm btn-outline-secondary" data-end="${r.AssignmentId}" data-from="${iso(r.FromDate)}" data-to="${iso(r.ToDate)}">End early</button>` : ''}
                ${r.Status === 'ACTIVE' && P.canCancel ? ` <button type="button" class="btn btn-sm btn-link text-danger" data-cancel="${r.AssignmentId}" title="Entered by mistake">Cancel</button>` : ''}</td></tr>`).join('')
            : '<tr><td colspan="9" class="text-muted small">No assignment in this period.</td></tr>';
    }
    $('listBody').addEventListener('click', async e => {
        const t = e.target.closest('button'); if (!t) return;
        if (t.dataset.end) {
            const r = await Swal.fire({ title: 'End this assignment early', html: `Last day of duty (${Ipd.date(t.dataset.from)} – ${Ipd.date(t.dataset.to)})`, input: 'date',
                inputValue: today < t.dataset.to ? (today < t.dataset.from ? t.dataset.from : today) : t.dataset.to, showCancelButton: true, confirmButtonText: 'End' });
            if (!r.isConfirmed || !r.value) return;
            const x = await Ipd.post(base + 'End', { assignmentId: Number(t.dataset.end), endDate: r.value });
            if (!x.success) return Ipd.error(x.error);
            Ipd.toast('Assignment ended'); refresh();
        }
        if (t.dataset.cancel) {
            const reason = await Ipd.reason('Cancel this assignment?', 'Reason (it stays in the list, struck through)'); if (reason == null) return;
            const x = await Ipd.post(base + 'Cancel', { assignmentId: Number(t.dataset.cancel), reason });
            if (!x.success) return Ipd.error(x.error);
            Ipd.toast('Assignment cancelled'); refresh();
        }
    });

    // ── assign ────────────────────────────────────────────────────────────────────────────────────────────────────
    function staffOptions() {
        const all = $('aAll').checked, list = (L.staff || []).filter(s => all || s.IsNurse);
        $('aNurse').innerHTML = '<option value="">Choose…</option>' + list.map(s => `<option value="${s.UserId}">${E(s.Name)}${s.EmployeeCode ? ' · ' + E(s.EmployeeCode) : ''}${s.IsNurse ? '' : ' (not nursing staff)'}</option>`).join('');
        if (!list.length) $('aNurse').innerHTML = '<option value="">No user is marked "Nursing staff": tick "Show all staff", or mark nurses in User Master</option>';
    }
    async function openAssign(preset) {
        const allBeds = await Ipd.get(base + 'Board?' + new URLSearchParams({ date: $('fDate').value || today }));
        const groups = {}; (allBeds.beds || []).forEach(b => (groups[b.WardName || 'No ward'] = groups[b.WardName || 'No ward'] || []).push(b));
        $('aBeds').innerHTML = Object.entries(groups).map(([w, bs]) => `<optgroup label="${E(w)}">${bs.map(b => `<option value="${b.BedId}" ${preset.has(b.BedId) ? 'selected' : ''}>${E(b.BedNumber)}${b.AdmissionId ? ' · ' + E(b.PatientName) : ''}</option>`).join('')}</optgroup>`).join('');
        $('aWardPick').innerHTML = Object.keys(groups).map(w => `<button type="button" class="btn btn-sm btn-light border py-0" data-ward="${E(w)}">+ all of ${E(w)}</button>`).join('');
        $('aWardPick').onclick = e => { const w = e.target.dataset.ward; if (!w) return;
            const ids = new Set([...$('aBeds').selectedOptions].map(o => o.value)); groups[w].forEach(b => ids.add(String(b.BedId)));
            $(`aBeds`).querySelectorAll('option').forEach(o => o.selected = ids.has(o.value)); jQuery('#aBeds').trigger('change'); };
        staffOptions();
        $('aFrom').value = $('fDate').value || today; $('aTo').value = $('aFrom').value; $('aShift').value = $('fShift').value; $('aRem').value = '';
        const m = $('assignModal');
        jQuery('#aNurse').select2({ theme: 'bootstrap-5', dropdownParent: jQuery(m), width: '100%', placeholder: 'Choose the nurse' });
        jQuery('#aBeds').select2({ theme: 'bootstrap-5', dropdownParent: jQuery(m), width: '100%', closeOnSelect: false, placeholder: 'Choose one or more beds' });
        bootstrap.Modal.getOrCreateInstance(m).show();
    }
    $('aAll').addEventListener('change', () => { staffOptions(); jQuery('#aNurse').trigger('change'); });
    $('aFrom').addEventListener('change', () => { if ($('aTo').value < $('aFrom').value) $('aTo').value = $('aFrom').value; });
    $('aSave').addEventListener('click', async ev => {
        const nurse = $('aNurse').value, beds = [...$('aBeds').selectedOptions].map(o => o.value);
        if (!nurse) return Ipd.error('Choose the nurse.');
        if (!beds.length) return Ipd.error('Choose at least one bed.');
        if (!$('aFrom').value || !$('aTo').value) return Ipd.error('Choose the dates.');
        ev.target.disabled = true;
        const r = await Ipd.post(base + 'Assign', { nurseUserId: Number(nurse), bedIds: beds.join(','), fromDate: $('aFrom').value, toDate: $('aTo').value,
            shiftId: $('aShift').value ? Number($('aShift').value) : null, remarks: $('aRem').value.trim() || null });
        ev.target.disabled = false;
        if (!r.success) return Ipd.error(r.error);
        bootstrap.Modal.getInstance($('assignModal'))?.hide();
        const d = r.data || {};
        // every bed of a ward chosen = the whole ward is given (also beds added to it later)
        const parts = [];
        if (d.SavedWards) parts.push(`whole ward: ${d.WardNames}`);
        if (d.Saved) parts.push(`${d.Saved} bed(s)`);
        const title = parts.length ? 'Assigned ' + parts.join(' + ') : 'Nothing new to assign';
        const skipped = [d.SkippedWards ? `ward ${d.SkippedWards}` : '', d.SkippedBeds || ''].filter(Boolean).join(', ');
        if (skipped) Swal.fire({ icon: 'info', title, text: `Already given to this nurse for those days and shift, so skipped: ${skipped}` });
        else Ipd.toast(title);
        picked.clear(); refresh();
    });

    // ── copy a day ────────────────────────────────────────────────────────────────────────────────────────────────
    $('copyBtn')?.addEventListener('click', () => {
        const d = new Date($('fDate').value || today);
        $('cSrc').value = iso(new Date(d.getTime() - 864e5)); $('cFrom').value = iso(d); $('cTo').value = iso(d); $('cWard').value = $('fWard').value;
        bootstrap.Modal.getOrCreateInstance($('copyModal')).show();
    });
    $('cSave').addEventListener('click', async ev => {
        if (!$('cSrc').value || !$('cFrom').value || !$('cTo').value) return Ipd.error('Choose the dates.');
        ev.target.disabled = true;
        const r = await Ipd.post(base + 'Copy', { sourceDate: $('cSrc').value, fromDate: $('cFrom').value, toDate: $('cTo').value, wardId: $('cWard').value ? Number($('cWard').value) : null });
        ev.target.disabled = false;
        if (!r.success) return Ipd.error(r.error);
        bootstrap.Modal.getInstance($('copyModal'))?.hide();
        Ipd.toast(`${(r.data || {}).Saved || 0} assignment(s) copied`); refresh();
    });

    // ── wiring ────────────────────────────────────────────────────────────────────────────────────────────────────
    const view = () => document.querySelector('input[name="view"]:checked').value;
    function refresh() { view() === 'beds' ? board() : list(); }
    document.querySelectorAll('input[name="view"]').forEach(r => r.addEventListener('change', () => {
        $('bedsView').classList.toggle('d-none', view() !== 'beds'); $('listView').classList.toggle('d-none', view() !== 'list'); refresh();
    }));
    ['fDate', 'fWard', 'fShift'].forEach(id => $(id).addEventListener('change', refresh));
    ['lFrom', 'lTo', 'lNurse', 'lCancelled'].forEach(id => $(id).addEventListener('change', list));
    $('assignBtn')?.addEventListener('click', () => openAssign(new Set()));
    $('assignSelBtn')?.addEventListener('click', () => openAssign(new Set(picked)));
    $('clearSelBtn')?.addEventListener('click', () => { picked.clear(); board(); });

    lookups().then(board).catch(e => { $('wards').innerHTML = `<div class="alert alert-danger">${E(e.message)}</div>`; });
})();
