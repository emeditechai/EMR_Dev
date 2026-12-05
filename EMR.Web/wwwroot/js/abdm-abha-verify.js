// ABDM M1 Phase A (SQLScripts/2604): "Verify with ABDM" next to the ABHA Number field (OPD registration, IPD admission,
// LAB B2C / B2B booking). Loaded by Views/Shared/_AbhaVerifyDialog.cshtml only while Hospital Settings > Enable ABHA is on.
// The form's own save is unchanged: the badge comes from the server's record of verified ABHA numbers.
(function () {
    const modalEl = document.getElementById('abhaVerifyModal');
    const field = document.getElementById('AbhaNumber');
    if (!modalEl || !field || !window.bootstrap) return;

    const $ = id => document.getElementById(id);
    const urls = modalEl.dataset;
    const modal = bootstrap.Modal.getOrCreateInstance(modalEl);
    const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
    const digits = s => String(s || '').replace(/\D/g, '');
    let handle = null, profile = null, patients = [], loadedId = null;

    // ── button and badge next to the field ────────────────────────────────────────────────
    const btn = document.createElement('button');
    btn.type = 'button';
    btn.className = 'btn btn-outline-primary';
    btn.title = 'Verify this ABHA with ABDM (OTP to the patient)';
    btn.innerHTML = '<i class="bi bi-patch-check"></i> Verify';
    const group = document.createElement('div');
    group.className = 'input-group';
    field.parentNode.insertBefore(group, field);
    group.appendChild(field);
    group.appendChild(btn);
    const badge = document.createElement('div');
    badge.className = 'small mt-1';
    group.insertAdjacentElement('afterend', badge);

    function token() {
        const own = modalEl.querySelector('input[name="__RequestVerificationToken"]');
        return (own || document.querySelector('input[name="__RequestVerificationToken"]')).value;
    }

    async function post(url, data) {
        const b = new FormData();
        Object.entries(data).forEach(([k, v]) => b.append(k, v ?? ''));
        b.append('__RequestVerificationToken', token());
        try {
            const res = await fetch(url, { method: 'POST', body: b, headers: { 'X-Requested-With': 'XMLHttpRequest' } });
            return await res.json();
        } catch { return { success: false, message: 'Could not reach the server.' }; }
    }

    // The badge follows the field, including values filled in by the page's own scripts (patient search).
    let shown = null;
    async function refreshBadge() {
        const value = digits(field.value);
        if (value === shown) return;
        shown = value;
        if (value.length !== 14) { badge.innerHTML = ''; return; }
        const r = await post(urls.statusUrl, { abhaNumber: value });
        if (digits(field.value) !== value) return;
        badge.innerHTML = r.success && r.verified
            ? '<span class="text-success"><i class="bi bi-patch-check-fill me-1"></i>Verified with ABDM'
              + (r.verifiedOn ? ' on ' + esc(new Date(r.verifiedOn).toLocaleDateString('en-GB')) : '') + '</span>'
            : '<span class="text-muted"><i class="bi bi-dash-circle me-1"></i>Not verified with ABDM</span>';
    }
    field.addEventListener('input', refreshBadge);
    field.addEventListener('change', refreshBadge);
    setInterval(refreshBadge, 1500);

    // ── dialog ───────────────────────────────────────────────────────────────────────────
    function status(text, cls) { $('abhaVerifyStatus').className = 'small mt-2 ' + (cls || 'text-muted'); $('abhaVerifyStatus').textContent = text || ''; }
    function show(step, on) { modalEl.querySelectorAll('[data-abha-step="' + step + '"]').forEach(e => e.classList.toggle('d-none', !on)); }
    function tab(name) {
        modalEl.querySelectorAll('[data-abha-tab]').forEach(t => t.classList.toggle('active', t.dataset.abhaTab === name));
        show('number', name === 'number'); show('mobile', name === 'mobile'); show('otp', false); show('result', false);
        handle = null; status('');
    }
    function reset() {
        handle = null; profile = null; patients = []; loadedId = null;
        $('abhaPatients').innerHTML = '';
        $('abhaVerifyNumber').value = field.value;
        $('abhaVerifyMobile').value = digits((phoneField() || {}).value).slice(-10);
        $('abhaVerifyOtp').value = '';
        $('abhaAccounts').innerHTML = '';
        $('abhaSendOtpAccount').classList.add('d-none');
        $('abhaUseBlank').classList.add('d-none');
        $('abhaUseAll').classList.add('d-none');
        modalEl.querySelector('.nav').classList.remove('d-none');
        tab(digits(field.value).length === 14 || !$('abhaVerifyMobile').value ? 'number' : 'mobile');
    }
    async function busy(button, work) {
        button.disabled = true;
        try { await work(); } finally { button.disabled = button.dataset.wait === '1'; }
    }
    // ABDM refuses a new OTP for 30 seconds: hold both Send OTP buttons with a countdown so the desk does not ask too soon.
    let waitTimer = null;
    function holdResend() {
        const buttons = [$('abhaSendOtp'), $('abhaSendOtpAccount')];
        let left = 30;
        clearInterval(waitTimer);
        const tick = () => {
            buttons.forEach(b => {
                b.dataset.wait = left > 0 ? '1' : '';
                b.disabled = left > 0;
                b.innerHTML = '<i class="bi bi-send me-1"></i>' + (left > 0 ? 'Resend OTP in ' + left + 's' : 'Resend OTP');
            });
            if (left-- <= 0) clearInterval(waitTimer);
        };
        tick();
        waitTimer = setInterval(tick, 1000);
    }
    function otpSent(r) {
        if (!r.success) { status(r.message, 'text-danger'); return; }
        holdResend();
        handle = r.handle;
        show('otp', true);
        status(r.message || 'OTP sent to the patient.', 'text-success');
        $('abhaVerifyOtp').value = '';
        $('abhaVerifyOtp').focus();
    }

    btn.addEventListener('click', () => { reset(); modal.show(); });
    modalEl.querySelectorAll('[data-abha-tab]').forEach(t => t.addEventListener('click', () => tab(t.dataset.abhaTab)));
    modalEl.addEventListener('keydown', e => {
        if (e.key !== 'Enter') return;
        e.preventDefault();
        if (e.target.id === 'abhaVerifyOtp') $('abhaVerifyOtpBtn').click();
        else if (e.target.id === 'abhaVerifyNumber') $('abhaSendOtp').click();
        else if (e.target.id === 'abhaVerifyMobile') $('abhaSearchMobile').click();
    });

    $('abhaSendOtp').addEventListener('click', () => busy($('abhaSendOtp'), async () => {
        if (digits($('abhaVerifyNumber').value).length !== 14) { status('ABHA Number must have 14 digits.', 'text-danger'); return; }
        status('Sending OTP…');
        const method = modalEl.querySelector('input[name="abhaOtpMethod"]:checked').value;
        otpSent(await post(urls.otpUrl, { abhaNumber: digits($('abhaVerifyNumber').value), method }));
    }));

    $('abhaSearchMobile').addEventListener('click', () => busy($('abhaSearchMobile'), async () => {
        status('Finding ABHA…');
        show('otp', false);
        $('abhaAccounts').innerHTML = '';
        $('abhaSendOtpAccount').classList.add('d-none');
        const r = await post(urls.searchUrl, { mobile: $('abhaVerifyMobile').value });
        if (!r.success) { status(r.message, 'text-danger'); return; }
        handle = r.handle;
        $('abhaAccounts').innerHTML = r.accounts.map((a, i) =>
            '<label class="list-group-item small d-flex gap-2 align-items-center">'
            + '<input class="form-check-input m-0" type="radio" name="abhaAccount" value="' + esc(a.index) + '"' + (i === 0 ? ' checked' : '') + '>'
            + '<span><b>' + esc(a.name) + '</b> ' + esc(a.gender) + '<br><span class="text-muted">' + esc(a.abhaNumber) + '</span></span></label>').join('');
        $('abhaSendOtpAccount').classList.remove('d-none');
        status(r.accounts.length === 1 ? '1 ABHA found. Send the OTP to the mobile.' : r.accounts.length + ' ABHA found. Pick the patient, then send the OTP.');
    }));

    $('abhaSendOtpAccount').addEventListener('click', () => busy($('abhaSendOtpAccount'), async () => {
        const pick = modalEl.querySelector('input[name="abhaAccount"]:checked');
        if (!pick || !handle) { status('Find the ABHA first.', 'text-danger'); return; }
        status('Sending OTP…');
        otpSent(await post(urls.selectUrl, { handle, index: pick.value }));
    }));

    $('abhaVerifyOtpBtn').addEventListener('click', () => busy($('abhaVerifyOtpBtn'), async () => {
        if (!handle) { status('Send the OTP first.', 'text-danger'); return; }
        status('Verifying…');
        const r = await post(urls.verifyUrl, { handle, otp: $('abhaVerifyOtp').value });
        if (!r.success) { status(r.message, 'text-danger'); return; }
        handle = null;
        profile = r.profile;
        patients = r.patients || [];
        // One patient already saved with this ABHA: load them instead of starting a new registration.
        if (patients.length === 1 && typeof window.selectPatient === 'function') await loadPatient(patients[0].patientId);
        setValue('AbhaNumber', profile.abhaNumber);
        if (profile.abhaAddress) setValue('AbhaAddress', profile.abhaAddress);
        shown = null; refreshBadge();
        showResult();
    }));

    // ── compare and fill ─────────────────────────────────────────────────────────────────
    function genderField() { return $('ddlGender') || $('Gender') || document.querySelector('select[name="Gender"]'); }
    // OPD registration and LAB booking use id="phoneNumber", IPD admission id="PhoneNumber"; all post it as PhoneNumber.
    function phoneField() { return $('PhoneNumber') || $('phoneNumber') || document.querySelector('input[name="PhoneNumber"]'); }
    function rows() {
        const p = profile, g = genderField();
        const first = p.firstName || (p.name || '').split(' ')[0];
        const last = p.lastName || ((p.name || '').split(' ').length > 1 ? (p.name || '').split(' ').slice(-1)[0] : '');
        return [
            { label: 'First name', id: 'FirstName', abdm: first },
            { label: 'Middle name', id: 'MiddleName', abdm: p.middleName || '' },
            { label: 'Last name', id: 'LastName', abdm: last },
            { label: 'Gender', el: g, abdm: p.gender },
            { label: 'Date of birth', id: 'DateOfBirth', abdm: p.dateOfBirth || '', show: p.dateOfBirth || (p.yearOfBirth ? 'Year ' + p.yearOfBirth : '') },
            { label: 'Mobile', el: phoneField(), abdm: digits(p.mobile).slice(-10), compare: v => digits(v).slice(-10) }
        ].map(r => ({ ...r, el: r.el || $(r.id) })).filter(r => r.el);
    }
    function same(r) {
        const norm = r.compare || (v => String(v || '').trim().toLowerCase());
        return norm(r.el.value) === norm(r.abdm);
    }
    async function loadPatient(id) {
        status('Loading the patient…');
        try { await window.selectPatient(id); loadedId = String(id); } catch { status('The patient could not be loaded.', 'text-danger'); }
    }
    // Existing patients saved with this ABHA number: which one is on the form, or a list to load one from.
    function showPatients() {
        const box = $('abhaPatients');
        const canLoad = typeof window.selectPatient === 'function';
        const line = p => '<b>' + esc(p.fullName) + '</b> <span class="text-muted">' + esc(p.patientCode) + (p.phoneNumber ? ', ' + esc(p.phoneNumber) : '') + '</span>';
        if (!patients.length) {
            box.innerHTML = '<i class="bi bi-person-plus me-1 text-primary"></i>No patient is saved with this ABHA: a new patient. Fill the form from ABDM below.';
            return;
        }
        const loaded = loadedId && patients.find(x => String(x.patientId) === loadedId);
        if (loaded) {
            box.innerHTML = '<i class="bi bi-person-check me-1 text-success"></i>Existing patient loaded: ' + line(loaded)
                + '. Compare the saved details with ABDM below.';
            return;
        }
        box.innerHTML = '<div class="mb-1"><i class="bi bi-people me-1 text-warning"></i>' + patients.length
            + (patients.length === 1 ? ' patient is' : ' patients are') + ' saved with this ABHA:</div>'
            + '<div class="list-group">' + patients.map(p => '<div class="list-group-item py-1 d-flex justify-content-between align-items-center gap-2"><span>'
            + line(p) + '</span>' + (canLoad ? '<button type="button" class="btn btn-sm btn-outline-primary" data-abha-load="' + esc(p.patientId) + '">Load</button>' : '')
            + '</div>').join('') + '</div>';
    }
    $('abhaPatients').addEventListener('click', async e => {
        const b = e.target.closest('[data-abha-load]');
        if (!b) return;
        b.disabled = true;
        await loadPatient(b.dataset.abhaLoad);
        showResult();
    });
    function showResult() {
        modalEl.querySelector('.nav').classList.add('d-none');
        show('number', false); show('mobile', false); show('otp', false); show('result', true);
        $('abhaResultTitle').textContent = 'Verified: ' + profile.abhaNumber + (profile.abhaAddress ? ' (' + profile.abhaAddress + ')' : '');
        $('abhaCompare').innerHTML = rows().map(r =>
            '<tr class="' + (same(r) || !r.abdm ? '' : 'table-warning') + '"><th class="fw-semibold">' + esc(r.label) + '</th><td>'
            + esc(r.show ?? r.abdm) + '</td><td>' + esc(r.el.value) + '</td></tr>').join('');
        status('');
        showPatients();
        $('abhaUseBlank').classList.remove('d-none');
        $('abhaUseAll').classList.remove('d-none');
    }
    function setValue(id, value, el) {
        el = el || $(id);
        if (!el) return;
        if (el.tagName === 'SELECT' && ![...el.options].some(o => o.value === value || o.text === value)) return;
        if (el.tagName === 'SELECT') {
            const opt = [...el.options].find(o => o.value === value) || [...el.options].find(o => o.text === value);
            el.value = opt.value;
        } else el.value = value;
        if (window.jQuery) window.jQuery(el).trigger('change');
        else el.dispatchEvent(new Event('change', { bubbles: true }));
        el.dispatchEvent(new Event('input', { bubbles: true }));
    }
    // The desk chooses: only the empty fields, or every field replaced by ABDM's value. The pop-up then closes so the
    // filled form is in view; when nothing would change it stays open and says so.
    function fill(onlyBlank) {
        let changed = 0;
        rows().forEach(r => {
            if (!r.abdm || same(r) || r.el.readOnly || r.el.disabled || (onlyBlank && String(r.el.value || '').trim())) return;
            setValue(r.id, r.abdm, r.el);
            changed++;
        });
        if (!changed) {
            showResult();
            status(onlyBlank ? 'No blank field to fill: every field ABDM has is already filled on the form.'
                             : 'Nothing to change: the form already matches ABDM.', 'text-info');
            return;
        }
        modal.hide();
    }
    $('abhaUseBlank').addEventListener('click', () => fill(true));
    $('abhaUseAll').addEventListener('click', () => fill(false));
})();
