/* OPD > OPD Manual Prescription Upload (Views/OpdManualRx/Index.cshtml, SQLScripts/2606).
   Server values come in window.OpdManualRx; record links (bill detail, file view) are encrypted by the server. */
(function () {
    'use strict';
    const cfg = window.OpdManualRx || {};
    const $ = (id) => document.getElementById(id);
    const MAX_FILE = 10 * 1024 * 1024, MAX_FILES = 10, MAX_LINES = 50;
    const OK_TYPES = { pdf: 'application/pdf', jpg: 'image/jpeg', jpeg: 'image/jpeg', png: 'image/png' };

    let bills = [];            // rows of the list
    let current = null;        // { id, detailUrl, header, files, version }
    let snapshot = '';         // form state when loaded / saved, for "unsaved changes"
    let pendingFiles = [];
    let busy = false;

    // ── helpers ─────────────────────────────────────────────────────────────────────────────────────────────
    const esc = (v) => String(v ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
    const token = () => document.querySelector('input[name="__RequestVerificationToken"]')?.value || '';
    const pad = (n) => String(n).padStart(2, '0');
    const iso = (d) => `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
    const fmtDate = (v, time) => {
        if (!v) return '';
        const d = new Date(v);
        if (isNaN(d)) return esc(v);
        const s = d.toLocaleDateString('en-IN', { day: '2-digit', month: 'short', year: 'numeric' });
        return time ? `${s} ${d.toLocaleTimeString('en-IN', { hour: '2-digit', minute: '2-digit' })}` : s;
    };
    const size = (b) => b >= 1048576 ? (b / 1048576).toFixed(1) + ' MB' : Math.max(1, Math.round(b / 1024)) + ' KB';
    const toast = (msg, kind) => (window.toastr ? toastr[kind || 'success'](msg) : alert(msg));
    const alertError = (msg) => (window.Swal ? Swal.fire({ icon: 'error', title: 'Not done', text: msg }) : alert(msg));

    async function call(url, opts) {
        let res;
        try { res = await fetch(url, Object.assign({ headers: { 'X-Requested-With': 'XMLHttpRequest' } }, opts || {})); }
        catch { throw new Error('The server could not be reached. Check the connection and try again.'); }
        let body = null;
        try { body = await res.json(); } catch { /* not JSON: session ended or server error */ }
        if (!body) throw new Error(res.status === 401 || res.redirected ? 'Your session has ended. Sign in again.' : `The request failed (${res.status}).`);
        if (!body.success) throw new Error(body.error || body.message || 'The request could not be completed.');
        return body.data;
    }
    const postJson = (url, data) => call(url, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'RequestVerificationToken': token(), 'X-Requested-With': 'XMLHttpRequest' },
        body: JSON.stringify(data)
    });

    // ── bills list ──────────────────────────────────────────────────────────────────────────────────────────
    function setRange(days) {
        const to = new Date(), from = new Date();
        if (days === 1) { to.setDate(to.getDate() - 1); from.setDate(from.getDate() - 1); }
        else if (days > 1) from.setDate(from.getDate() - (days - 1));
        $('fFrom').value = iso(from); $('fTo').value = iso(to);
    }

    function validFilters() {
        const f = $('fFrom').value, t = $('fTo').value;
        if (!f || !t) return 'Choose the from and to dates.';
        if (t < f) return 'The to date is before the from date.';
        if ((new Date(t) - new Date(f)) / 86400000 > 366) return 'Choose a period of one year or less.';
        if ($('fSearch').value.trim().length > 100) return 'Search text can have at most 100 characters.';
        return null;
    }

    async function loadBills(keepSelection) {
        const err = validFilters();
        if (err) { alertError(err); return; }
        const q = new URLSearchParams({ from: $('fFrom').value, to: $('fTo').value, search: $('fSearch').value.trim(),
                                        doctorId: $('fDoctor').value, rxState: $('fState').value });
        $('billRows').innerHTML = '<tr><td colspan="4" class="text-muted small p-3"><span class="spinner-border spinner-border-sm me-2"></span>Loading…</td></tr>';
        try {
            const data = await call(`${cfg.urls.bills}?${q}`);
            bills = data.rows || [];
            fillDoctors(data.doctors || []);
            renderBills(keepSelection);
            $('billCount').textContent = `${bills.length}${data.capped ? '+ (first 500 - narrow the search)' : ''} bill${bills.length === 1 ? '' : 's'}`;
        } catch (e) {
            bills = [];
            $('billRows').innerHTML = `<tr><td colspan="4" class="text-danger small p-3">${esc(e.message)}</td></tr>`;
            $('billCount').textContent = '';
        }
    }

    function fillDoctors(list) {
        const sel = $('fDoctor'), keep = sel.value;
        sel.innerHTML = '<option value="">All doctors</option>' + list.map((d) => `<option value="${d.DoctorId}">${esc(d.DoctorName)}</option>`).join('');
        if (keep && !list.some((d) => String(d.DoctorId) === keep)) sel.insertAdjacentHTML('beforeend', `<option value="${esc(keep)}">(selected doctor)</option>`);
        sel.value = keep;
    }

    function renderBills(keepSelection) {
        if (!bills.length) {
            $('billRows').innerHTML = '<tr><td colspan="4" class="text-muted small p-3">No Completed OPD bills match. Only bills whose consultation is Completed are listed.</td></tr>';
            return;
        }
        $('billRows').innerHTML = bills.map((b, i) => {
            const r = b.row;
            const pill = (n, label, icon) => `<span class="mrx-pill ${n > 0 ? 'on' : ''}" title="${label}"><i class="bi ${icon}"></i>${n}</span>`;
            const active = keepSelection && current && current.id === r.OPDServiceId ? 'active' : '';
            return `<tr data-i="${i}" class="${active}">
                <td><div class="mrx-billno">${esc(r.BillNo || '#' + r.OPDServiceId)}</div><div class="small text-muted">${fmtDate(r.BillDate, true)}${r.TokenNo ? ' · ' + esc(r.TokenNo) : ''}</div></td>
                <td><div class="fw-semibold">${esc(r.PatientName)}</div><div class="small text-muted">${esc(r.Uhid || '')}${r.Mobile ? ' · ' + esc(r.Mobile) : ''}</div></td>
                <td class="small">${esc(r.DoctorName)}</td>
                <td class="text-center text-nowrap">${pill(r.Files, 'Files', 'bi-paperclip')}${pill(r.Medicines, 'Medicines', 'bi-capsule')}${pill(r.Tests, 'Lab tests', 'bi-droplet-half')}</td>
            </tr>`;
        }).join('');
    }

    // ── detail ──────────────────────────────────────────────────────────────────────────────────────────────
    async function confirmDiscard() {
        if (!isDirty() && !pendingFiles.length) return true;
        if (!window.Swal) return confirm('You have unsaved changes. Discard them?');
        const r = await Swal.fire({ icon: 'warning', title: 'Unsaved changes', text: 'The medicines / tests you changed, or the files chosen but not uploaded, will be lost.',
                                     showCancelButton: true, confirmButtonText: 'Discard', cancelButtonText: 'Stay' });
        return r.isConfirmed;
    }

    async function openBill(i) {
        const b = bills[i];
        if (!b || busy) return;
        if (current && current.id !== b.row.OPDServiceId && !(await confirmDiscard())) return;
        document.querySelectorAll('#billRows tr').forEach((tr) => tr.classList.toggle('active', tr.dataset.i === String(i)));
        await loadDetail(b.detailUrl, b.row.OPDServiceId);
    }

    async function loadDetail(url, id) {
        $('detailEmpty').classList.add('d-none');
        $('detail').classList.remove('d-none');
        $('detail').style.opacity = .5;
        try {
            const d = await call(url);
            current = { id, detailUrl: url, printUrl: d.printUrl, header: d.header, files: d.files || [], version: d.header.Version || 0 };
            pendingFiles = [];
            renderHeader(d.header);
            renderFiles();
            renderPending();
            $('medRows').innerHTML = ''; (d.medicines || []).forEach((m) => addMedRow(m));
            $('testRows').innerHTML = ''; (d.tests || []).forEach((t) => addTestRow(t));
            $('dNotes').value = d.header.Notes || '';
            updateCounts();
            snapshot = state();
            markDirty();
        } catch (e) {
            current = null;
            $('detail').classList.add('d-none');
            $('detailEmpty').classList.remove('d-none');
            $('detailEmpty').innerHTML = `<i class="bi bi-exclamation-triangle fs-2 d-block mb-2 text-danger"></i>${esc(e.message)}`;
        } finally {
            $('detail').style.opacity = 1;
        }
    }

    function renderHeader(h) {
        const age = h.AgeYears != null ? `${h.AgeYears} yrs` : '';
        $('dPatient').textContent = h.PatientName || '';
        $('dPatientSub').textContent = [h.Uhid, [age, h.Gender].filter(Boolean).join(' / '), h.Mobile].filter(Boolean).join(' · ');
        $('dBill').textContent = h.BillNo || ('#' + h.OPDServiceId);
        $('dBillSub').innerHTML = `${fmtDate(h.BillDate, true)} · <i class="bi bi-person-badge"></i> ${esc(h.DoctorName)}`;
        $('dAllergy').innerHTML = h.KnownAllergies ? `<span class="badge text-bg-danger"><i class="bi bi-exclamation-octagon me-1"></i>Allergies: ${esc(h.KnownAllergies)}</span>` : '';
        $('dAudit').textContent = h.RxId
            ? `Recorded by ${h.RxCreatedBy || '-'} on ${fmtDate(h.RxCreatedAt, true)}${h.RxModifiedAt ? ` · last changed by ${h.RxModifiedBy || '-'} on ${fmtDate(h.RxModifiedAt, true)}` : ''}`
            : 'Nothing recorded for this bill yet.';
        $('printBtn').classList.toggle('d-none', !cfg.canPrint);
        $('detail').classList.toggle('mrx-readonly', !cfg.canSave);
        $('dNotes').readOnly = !cfg.canSave;
    }

    // ── files ───────────────────────────────────────────────────────────────────────────────────────────────
    function renderFiles() {
        const files = current.files;
        $('fileCount').textContent = `(${files.length}/${MAX_FILES})`;
        const full = files.length >= MAX_FILES;
        $('dropZone').classList.toggle('disabled', !cfg.canUpload || full);
        $('dropZone').title = !cfg.canUpload ? 'You do not have permission to upload files.' : full ? 'This bill already has 10 files. Remove one first.' : '';
        $('files').innerHTML = files.length ? files.map((x) => {
            const f = x.file, img = (f.ContentType || '').startsWith('image/');
            return `<div class="col-12 col-md-6"><div class="mrx-file">
                <a class="thumb" href="${esc(x.viewUrl)}" target="_blank" rel="noopener">${img ? `<img src="${esc(x.viewUrl)}" alt="" loading="lazy" />` : '<i class="bi bi-file-earmark-pdf"></i>'}</a>
                <div class="flex-grow-1 min-w-0">
                    <div class="name">${esc(f.OriginalFileName)}</div>
                    <div class="small text-muted">${size(f.FileSizeBytes)} · ${esc(f.UploadedBy || '')} · ${fmtDate(f.UploadedDate, true)}</div>
                </div>
                <div class="d-flex flex-column gap-1">
                    <a class="btn btn-sm btn-outline-primary" href="${esc(x.viewUrl)}" target="_blank" rel="noopener" title="Open"><i class="bi bi-eye"></i></a>
                    ${cfg.canRemove ? `<button type="button" class="btn btn-sm btn-outline-danger" data-remove="${f.FileId}" data-name="${esc(f.OriginalFileName)}" title="Remove"><i class="bi bi-trash"></i></button>` : ''}
                </div></div></div>`;
        }).join('') : '<div class="col-12 small text-muted">No file uploaded yet.</div>';
    }

    function addPending(list) {
        if (!current || !cfg.canUpload) return;
        const errors = [];
        for (const f of list) {
            const ext = (f.name.split('.').pop() || '').toLowerCase();
            if (!OK_TYPES[ext]) { errors.push(`${f.name}: only PDF, JPG or PNG files can be uploaded.`); continue; }
            if (f.size === 0) { errors.push(`${f.name} is empty.`); continue; }
            if (f.size > MAX_FILE) { errors.push(`${f.name} is larger than 10 MB.`); continue; }
            if (pendingFiles.some((p) => p.name === f.name && p.size === f.size)) continue;
            if (current.files.length + pendingFiles.length >= MAX_FILES) { errors.push(`A bill can have at most ${MAX_FILES} files; ${f.name} was left out.`); continue; }
            pendingFiles.push(f);
        }
        renderPending();
        if (errors.length) alertError(errors.join('\n'));
    }

    function renderPending() {
        $('pending').classList.toggle('d-none', !pendingFiles.length);
        $('pendingList').innerHTML = pendingFiles.map((f, i) => `<li class="list-group-item d-flex justify-content-between align-items-center px-1">
            <span><i class="bi ${f.type === 'application/pdf' ? 'bi-file-earmark-pdf text-danger' : 'bi-file-earmark-image text-primary'} me-1"></i>${esc(f.name)} <span class="text-muted">(${size(f.size)})</span></span>
            <button type="button" class="btn btn-sm btn-link text-danger p-0" data-unpend="${i}" title="Leave out"><i class="bi bi-x-lg"></i></button></li>`).join('');
        markDirty();
    }

    async function removeFile(fileId, name) {
        if (!window.Swal) return;
        const r = await Swal.fire({
            icon: 'warning', title: 'Remove file?', html: `<div class="small mb-2">${esc(name)}</div>`, input: 'textarea',
            inputLabel: 'Why is it being removed?', inputAttributes: { maxlength: 300 }, showCancelButton: true, confirmButtonText: 'Remove',
            confirmButtonColor: '#dc3545',
            inputValidator: (v) => !v || !v.trim() ? 'Enter the reason.' : v.trim().length > 300 ? 'At most 300 characters.' : undefined
        });
        if (!r.isConfirmed) return;
        try {
            await postJson(cfg.urls.remove, { fileId, reason: r.value.trim() });
            toast('File removed.');
            await refreshAfterChange(true);
        } catch (e) { alertError(e.message); }
    }

    /** Reloads the bill (files and version) without losing unsaved medicine / test edits when asked to keep them. */
    async function refreshAfterChange(keepEdits) {
        if (!current) return;
        const keep = (keepEdits || isDirty()) ? { meds: readMeds(), tests: readTests(), notes: $('dNotes').value, dirty: isDirty(), pending: pendingFiles } : null;
        await loadDetail(current.detailUrl, current.id);
        if (keep && keep.dirty) {
            $('medRows').innerHTML = ''; keep.meds.forEach((m) => addMedRow(m));
            $('testRows').innerHTML = ''; keep.tests.forEach((t) => addTestRow(t));
            $('dNotes').value = keep.notes; updateCounts();
        }
        if (keep) { pendingFiles = keep.pending; renderPending(); }
        markDirty();
        loadBills(true);
    }

    // ── medicine / test rows ────────────────────────────────────────────────────────────────────────────────
    const ro = () => (cfg.canSave ? '' : 'readonly disabled');

    function addMedRow(m) {
        m = m || {};
        if (!m.MedicineName && !m.medicineName && $('medRows').children.length >= MAX_LINES) { alertError(`A prescription can have at most ${MAX_LINES} medicines.`); return; }
        const g = (a, b) => m[a] ?? m[b] ?? '';
        const unit = String(g('DurationUnit', 'durationUnit') || 'DAYS').toUpperCase();
        const tr = document.createElement('tr');
        tr.innerHTML = `
            <td><div class="mrx-ac"><input class="form-control form-control-sm" data-f="name" maxlength="200" placeholder="Search the master" value="${esc(g('MedicineName', 'medicineName'))}" ${ro()} autocomplete="off" />
                <input type="hidden" data-f="id" value="${esc(g('MedicationId', 'medicationId'))}" /></div></td>
            <td><input class="form-control form-control-sm" data-f="dose" maxlength="50" placeholder="1 tab" value="${esc(g('Dose', 'dose'))}" ${ro()} /></td>
            <td><input class="form-control form-control-sm" data-f="frequency" maxlength="50" list="dlFrequency" placeholder="1-0-1" value="${esc(g('Frequency', 'frequency'))}" ${ro()} /></td>
            <td><input class="form-control form-control-sm" data-f="timing" maxlength="30" list="dlTiming" value="${esc(g('Timing', 'timing'))}" ${ro()} /></td>
            <td><input class="form-control form-control-sm" data-f="route" maxlength="50" list="dlRoute" value="${esc(g('Route', 'route'))}" ${ro()} /></td>
            <td><div class="input-group input-group-sm flex-nowrap">
                <input type="number" class="form-control form-control-sm" data-f="durationValue" min="1" max="365" step="1" value="${esc(g('DurationValue', 'durationValue'))}" ${ro()} />
                <select class="form-select form-select-sm" data-f="durationUnit" ${ro()}>
                    ${['DAYS', 'WEEKS', 'MONTHS'].map((u) => `<option value="${u}" ${u === unit ? 'selected' : ''}>${u[0] + u.slice(1).toLowerCase()}</option>`).join('')}
                </select></div></td>
            <td><input type="number" class="form-control form-control-sm" data-f="quantity" min="0.01" max="9999" step="any" value="${esc(g('Quantity', 'quantity'))}" ${ro()} /></td>
            <td><input class="form-control form-control-sm" data-f="instructions" maxlength="300" value="${esc(g('Instructions', 'instructions'))}" ${ro()} /></td>
            <td>${cfg.canSave ? '<button type="button" class="btn btn-sm btn-link text-danger p-0" data-del title="Remove row"><i class="bi bi-x-circle"></i></button>' : ''}</td>`;
        $('medRows').appendChild(tr);
        setMasterBadge(tr);
        if (cfg.canSave) attachAutocomplete(tr, 'med');
        return tr;
    }

    function addTestRow(t) {
        t = t || {};
        if (!t.TestName && !t.testName && $('testRows').children.length >= MAX_LINES) { alertError(`A prescription can have at most ${MAX_LINES} lab tests.`); return; }
        const g = (a, b) => t[a] ?? t[b] ?? '';
        const urg = String(g('Urgency', 'urgency') || 'ROUTINE').toUpperCase();
        const tr = document.createElement('tr');
        tr.innerHTML = `
            <td><div class="mrx-ac"><input class="form-control form-control-sm" data-f="name" maxlength="200" placeholder="Search the master" value="${esc(g('TestName', 'testName'))}" ${ro()} autocomplete="off" />
                <input type="hidden" data-f="id" value="${esc(g('TestId', 'testId'))}" /></div></td>
            <td><select class="form-select form-select-sm" data-f="urgency" ${ro()}>
                <option value="ROUTINE" ${urg === 'ROUTINE' ? 'selected' : ''}>Routine</option><option value="URGENT" ${urg === 'URGENT' ? 'selected' : ''}>Urgent</option></select></td>
            <td><input class="form-control form-control-sm" data-f="instructions" maxlength="300" value="${esc(g('Instructions', 'instructions'))}" ${ro()} /></td>
            <td>${cfg.canSave ? '<button type="button" class="btn btn-sm btn-link text-danger p-0" data-del title="Remove row"><i class="bi bi-x-circle"></i></button>' : ''}</td>`;
        $('testRows').appendChild(tr);
        setMasterBadge(tr);
        if (cfg.canSave) attachAutocomplete(tr, 'test');
        return tr;
    }

    function setMasterBadge(tr) {
        const wrap = tr.querySelector('.mrx-ac');
        wrap.querySelector('.badge-master')?.remove();
        if (tr.querySelector('[data-f="id"]').value)
            wrap.insertAdjacentHTML('beforeend', '<span class="badge text-bg-success badge-master" title="Picked from the master">M</span>');
    }

    /** Master-only picker: the list opens on focus and narrows as you type; typed text that is not picked is not kept. */
    let openMenu = null;
    function closeMenus() { if (openMenu) { openMenu.remove(); openMenu = null; } }
    window.addEventListener('scroll', closeMenus, true);
    window.addEventListener('resize', closeMenus);

    function attachAutocomplete(tr, kind) {
        const input = tr.querySelector('[data-f="name"]'), hidden = tr.querySelector('[data-f="id"]');
        let timer = null, items = [], hl = -1, seq = 0, pickedName = input.value;
        const isMed = kind === 'med';
        const masterName = isMed ? 'Medication Master' : 'LAB Investigation Master';
        const masterUrl = isMed ? cfg.urls.medicineMaster : cfg.urls.testMaster;
        const pick = (it) => {
            if (isMed) {
                input.value = it.MedicationName; hidden.value = it.MedicationId;
                const route = tr.querySelector('[data-f="route"]');
                if (!route.value && it.Route) route.value = it.Route;
            } else {
                input.value = it.TestName; hidden.value = it.TestId;
            }
            pickedName = input.value;
            input.classList.remove('is-invalid');
            setMasterBadge(tr); closeMenus(); markDirty();
            const next = tr.querySelector(isMed ? '[data-f="dose"]' : '[data-f="urgency"]');
            next && next.focus();
        };
        const draw = (term, failed) => {
            closeMenus();
            const menu = document.createElement('div');
            menu.className = 'mrx-ac-menu';
            const r = input.getBoundingClientRect();
            Object.assign(menu.style, { position: 'fixed', left: r.left + 'px', top: r.bottom + 2 + 'px', width: Math.max(r.width, 320) + 'px', right: 'auto' });
            menu.innerHTML = failed
                ? '<div class="it text-danger">The master list could not be loaded. Try again.</div>'
                : items.length
                    ? items.map((it, i) => isMed
                        ? `<div class="it ${i === hl ? 'hl' : ''}" data-i="${i}">${esc(it.MedicationName)} ${it.GenericName ? `<small>(${esc(it.GenericName)})</small>` : ''} ${it.Strength ? `<small>· ${esc(it.Strength)}</small>` : ''}</div>`
                        : `<div class="it ${i === hl ? 'hl' : ''}" data-i="${i}">${esc(it.TestName)} <small>${esc(it.TestCode || '')}</small></div>`).join('')
                    : `<div class="it text-muted">No ${isMed ? 'medicine' : 'test'} matching "${esc(term)}" in the ${masterName}.${masterUrl ? ` <a href="${esc(masterUrl)}" target="_blank" rel="noopener">Open the master</a> to add it.` : ''}</div>`;
            menu.addEventListener('mousedown', (e) => {
                const el = e.target.closest('.it[data-i]');
                if (el) { e.preventDefault(); pick(items[+el.dataset.i]); }
                else if (!e.target.closest('a')) e.preventDefault();
            });
            document.body.appendChild(menu);
            openMenu = menu;
        };
        const search = () => {
            clearTimeout(timer);
            const term = input.value.trim() === pickedName.trim() && hidden.value ? '' : input.value.trim();
            timer = setTimeout(async () => {
                const my = ++seq;
                try {
                    const data = await call(`${isMed ? cfg.urls.medicines : cfg.urls.tests}?term=${encodeURIComponent(term)}`);
                    if (my !== seq || document.activeElement !== input) return;
                    items = Array.isArray(data) ? data : []; hl = items.length ? 0 : -1; draw(term);
                } catch { if (my === seq) { items = []; draw(term, true); } }
            }, term ? 200 : 0);
        };
        input.addEventListener('focus', search);
        input.addEventListener('input', () => {
            hidden.value = ''; setMasterBadge(tr);       // typed text is not a master item until one is picked
            search();
        });
        input.addEventListener('keydown', (e) => {
            if (!openMenu || !items.length) { if (e.key === 'Escape') closeMenus(); return; }
            if (e.key === 'ArrowDown') { e.preventDefault(); hl = (hl + 1) % items.length; draw(input.value.trim()); }
            else if (e.key === 'ArrowUp') { e.preventDefault(); hl = (hl - 1 + items.length) % items.length; draw(input.value.trim()); }
            else if (e.key === 'Enter' && hl >= 0) { e.preventDefault(); pick(items[hl]); }
            else if (e.key === 'Escape') { closeMenus(); }
        });
        input.addEventListener('blur', () => setTimeout(() => {
            if (document.activeElement === input) return;
            closeMenus();
            // leaving without a pick from the master: mark the row (it cannot be saved until one is picked)
            if (!hidden.value && input.value.trim()) input.classList.add('is-invalid');
        }, 150));
    }

    const val = (tr, f) => tr.querySelector(`[data-f="${f}"]`)?.value.trim() ?? '';
    const num = (s) => (s === '' ? null : Number(s));

    function readMeds() {
        return [...$('medRows').children].map((tr) => ({
            medicationId: num(val(tr, 'id')), medicineName: val(tr, 'name'), dose: val(tr, 'dose') || null, frequency: val(tr, 'frequency') || null,
            timing: val(tr, 'timing') || null, route: val(tr, 'route') || null, durationValue: num(val(tr, 'durationValue')),
            durationUnit: val(tr, 'durationValue') ? val(tr, 'durationUnit') : null, quantity: num(val(tr, 'quantity')), instructions: val(tr, 'instructions') || null
        }));
    }
    function readTests() {
        return [...$('testRows').children].map((tr) => ({
            testId: num(val(tr, 'id')), testName: val(tr, 'name'), urgency: val(tr, 'urgency') || 'ROUTINE', instructions: val(tr, 'instructions') || null
        }));
    }
    const state = () => JSON.stringify({ m: readMeds(), t: readTests(), n: $('dNotes').value.trim() });
    const isDirty = () => !!current && cfg.canSave && state() !== snapshot;

    function updateCounts() {
        $('medCount').textContent = `(${$('medRows').children.length})`;
        $('testCount').textContent = `(${$('testRows').children.length})`;
        $('notesLen').textContent = $('dNotes').value.length;
    }

    function markDirty() {
        updateCounts();
        const d = isDirty(), p = pendingFiles.length;
        $('dirtyNote').innerHTML = (d || p)
            ? `<span class="text-warning-emphasis"><i class="bi bi-pencil-square me-1"></i>Not saved yet${p ? ` · ${p} file${p === 1 ? '' : 's'} to upload` : ''}${d ? ' · medicines / tests / notes changed' : ''}</span>`
            : '<span class="text-muted">All changes saved</span>';
        $('saveBtn').disabled = (!d && !p) || busy;
        $('reloadBtn').disabled = !d && !p;
    }

    /** Marks the first problem, focuses it and returns its message; null when the form is fine. */
    function validate() {
        document.querySelectorAll('#detail .is-invalid').forEach((el) => el.classList.remove('is-invalid'));
        const bad = (el, msg) => { el.classList.add('is-invalid'); el.focus(); return msg; };
        const meds = [...$('medRows').children], tests = [...$('testRows').children];
        if (meds.length > MAX_LINES) return `A prescription can have at most ${MAX_LINES} medicines.`;
        if (tests.length > MAX_LINES) return `A prescription can have at most ${MAX_LINES} lab tests.`;
        const seenM = new Set(), seenT = new Set();
        for (let i = 0; i < meds.length; i++) {
            const tr = meds[i], row = `Medicine row ${i + 1}: `, q = (f) => tr.querySelector(`[data-f="${f}"]`);
            const name = val(tr, 'name');
            if (!name || !val(tr, 'id')) return bad(q('name'), row + 'pick the medicine from the Medication Master, or remove the row.');
            const dur = val(tr, 'durationValue');
            if (dur !== '' && (!Number.isInteger(Number(dur)) || +dur < 1 || +dur > 365)) return bad(q('durationValue'), row + 'the duration must be a whole number from 1 to 365.');
            const qty = val(tr, 'quantity');
            if (qty !== '' && (isNaN(+qty) || +qty <= 0 || +qty > 9999)) return bad(q('quantity'), row + 'the quantity must be more than 0 and at most 9999.');
            const key = [val(tr, 'id'), val(tr, 'dose').toLowerCase(), val(tr, 'frequency').toLowerCase()].join('|');
            if (seenM.has(key)) return bad(q('name'), row + `"${name}" is entered twice with the same dose and frequency.`);
            seenM.add(key);
        }
        for (let i = 0; i < tests.length; i++) {
            const tr = tests[i], row = `Lab test row ${i + 1}: `;
            const name = val(tr, 'name');
            if (!name || !val(tr, 'id')) return bad(tr.querySelector('[data-f="name"]'), row + 'pick the test from the LAB Investigation Master, or remove the row.');
            if (seenT.has(val(tr, 'id'))) return bad(tr.querySelector('[data-f="name"]'), row + `"${name}" is entered twice.`);
            seenT.add(val(tr, 'id'));
        }
        if ($('dNotes').value.trim().length > 1000) return bad($('dNotes'), 'Notes / advice can have at most 1000 characters.');
        return null;
    }

    async function save() {
        if (!current || busy) return;
        const p = pendingFiles.length, d = isDirty();
        if (!p && !d) return;
        if (d && !cfg.canSave) { alertError('You do not have permission to save medicines and lab tests.'); return; }
        if (p && !cfg.canUpload) { alertError('You do not have permission to upload prescription files.'); return; }
        const err = validate();
        if (err) { alertError(err); return; }
        busy = true; markDirty();
        const btn = $('saveBtn');
        btn.innerHTML = `<span class="spinner-border spinner-border-sm me-1"></span>${p ? 'Uploading & saving…' : 'Saving…'}`;
        const fd = new FormData();
        fd.append('id', current.id);
        fd.append('version', current.version);
        fd.append('notes', $('dNotes').value.trim());
        fd.append('medicines', JSON.stringify(readMeds()));
        fd.append('tests', JSON.stringify(readTests()));
        fd.append('__RequestVerificationToken', token());
        pendingFiles.forEach((f) => fd.append('files', f, f.name));
        try {
            const r = await call(cfg.urls.save, { method: 'POST', body: fd, headers: { 'X-Requested-With': 'XMLHttpRequest' } });
            pendingFiles = [];
            snapshot = state();          // so the reload does not ask to keep edits
            toast(r.RxId ? `Saved: ${r.NewFiles ? r.NewFiles + ' file' + (r.NewFiles === 1 ? '' : 's') + ' uploaded, ' : ''}${r.Medicines} medicine${r.Medicines === 1 ? '' : 's'}, ${r.Tests} lab test${r.Tests === 1 ? '' : 's'}.`
                         : 'Nothing to save.');
            await loadDetail(current.detailUrl, current.id);
            loadBills(true);
        } catch (e) {
            alertError(e.message + ' Nothing was saved.');
        } finally {
            busy = false;
            btn.innerHTML = '<i class="bi bi-check2-circle me-1"></i>Save Medicine &amp; Test';
            markDirty();
        }
    }

    // ── events ──────────────────────────────────────────────────────────────────────────────────────────────
    document.addEventListener('DOMContentLoaded', () => {
        setRange(0);
        $('fLoad').addEventListener('click', () => loadBills(true));
        $('fSearch').addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); loadBills(true); } });
        ['fDoctor', 'fState'].forEach((id) => $(id).addEventListener('change', () => loadBills(true)));
        document.querySelectorAll('.mrx-quick').forEach((b) => b.addEventListener('click', () => { setRange(+b.dataset.days); loadBills(true); }));
        $('billRows').addEventListener('click', (e) => { const tr = e.target.closest('tr[data-i]'); if (tr) openBill(+tr.dataset.i); });

        $('addMed').addEventListener('click', () => { const tr = addMedRow(); if (tr) tr.querySelector('[data-f="name"]').focus(); markDirty(); });
        $('addTest').addEventListener('click', () => { const tr = addTestRow(); if (tr) tr.querySelector('[data-f="name"]').focus(); markDirty(); });
        ['medRows', 'testRows'].forEach((id) => {
            $(id).addEventListener('click', (e) => { if (e.target.closest('[data-del]')) { e.target.closest('tr').remove(); markDirty(); } });
            $(id).addEventListener('input', (e) => { e.target.classList.remove('is-invalid'); markDirty(); });
            $(id).addEventListener('change', markDirty);
        });
        $('dNotes').addEventListener('input', markDirty);
        $('saveBtn').addEventListener('click', save);
        $('printBtn').addEventListener('click', async () => {
            if (!current || !current.printUrl) return;
            if (isDirty()) {
                const go = window.Swal
                    ? (await Swal.fire({ icon: 'info', title: 'Save first?', text: 'The print shows what is saved. Save your changes first, or print what is saved now.',
                                         showCancelButton: true, showDenyButton: true, confirmButtonText: 'Save and print', denyButtonText: 'Print saved', cancelButtonText: 'Cancel' }))
                    : { isDenied: true };
                if (go.isConfirmed) { await save(); if (isDirty()) return; }
                else if (!go.isDenied) return;
            }
            if (!current.header.RxId && !current.files.length)
                toast('Nothing is recorded for this bill yet; the print will show empty lists.', 'warning');
            window.open(current.printUrl, '_blank', 'noopener');
        });
        $('reloadBtn').addEventListener('click', async () => { if (current && (await confirmDiscard())) { snapshot = state(); pendingFiles = []; loadDetail(current.detailUrl, current.id); } });

        // files
        const dz = $('dropZone');
        $('pickFiles').addEventListener('click', () => $('fileInput').click());
        $('fileInput').addEventListener('change', (e) => { addPending([...e.target.files]); e.target.value = ''; });
        ['dragenter', 'dragover'].forEach((ev) => dz.addEventListener(ev, (e) => { e.preventDefault(); dz.classList.add('over'); }));
        ['dragleave', 'drop'].forEach((ev) => dz.addEventListener(ev, (e) => { e.preventDefault(); dz.classList.remove('over'); }));
        dz.addEventListener('drop', (e) => addPending([...(e.dataTransfer?.files || [])]));
        $('pendingList').addEventListener('click', (e) => { const b = e.target.closest('[data-unpend]'); if (b) { pendingFiles.splice(+b.dataset.unpend, 1); renderPending(); } });
        $('clearPending').addEventListener('click', () => { pendingFiles = []; renderPending(); });
        $('files').addEventListener('click', (e) => { const b = e.target.closest('[data-remove]'); if (b) removeFile(+b.dataset.remove, b.dataset.name); });

        window.addEventListener('beforeunload', (e) => { if (isDirty() || pendingFiles.length) { e.preventDefault(); e.returnValue = ''; } });
        loadBills(false);
    });
})();
