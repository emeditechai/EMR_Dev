// ABDM M1 (SQLScripts/2604): "Verify" next to the ABHA Number field (OPD registration, IPD admission, LAB B2C / B2B
// booking): verify an ABHA (Phase A), or create one with the patient's Aadhaar OTP, ABHA Address and ABHA card (Phase B).
// "Card" next to Verify: the same OTP by ABHA number or mobile, then the ABHA card downloads; the form is not changed.
// Loaded by Views/Shared/_AbhaVerifyDialog.cshtml only while Hospital Settings > Enable ABHA is on.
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
    // Which OTP the OTP box is for: 'verify' (ABHA login), 'enrol' (Aadhaar OTP to create) or 'enrolMobile' (the ABHA mobile).
    let otpMode = 'verify', cardHandle = null, created = false, shareMode = false;
    // Card only ("Card" button): verify by ABHA number or mobile, then download the card; the form is not touched.
    let cardOnly = false;

    // ── button and badge next to the field ────────────────────────────────────────────────
    const btn = document.createElement('button');
    btn.type = 'button';
    btn.className = 'btn btn-outline-primary';
    btn.title = 'Verify this ABHA with ABDM, or create an ABHA (OTP to the patient)';
    btn.innerHTML = '<i class="bi bi-patch-check"></i> Verify';
    const group = document.createElement('div');
    group.className = 'input-group';
    field.parentNode.insertBefore(group, field);
    group.appendChild(field);
    group.appendChild(btn);
    const cardBtn = document.createElement('button');
    cardBtn.type = 'button';
    cardBtn.className = 'btn btn-outline-secondary';
    cardBtn.title = "Download the patient's ABHA card (OTP to the patient); the form is not changed";
    cardBtn.innerHTML = '<i class="bi bi-person-vcard"></i> Card';
    group.appendChild(cardBtn);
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
    const steps = ['number', 'mobile', 'create', 'queue', 'otp', 'address', 'result', 'card'];
    function only(step) { steps.forEach(x => show(x, x === step)); }
    function tab(name) {
        modalEl.querySelectorAll('[data-abha-tab]').forEach(t => t.classList.toggle('active', t.dataset.abhaTab === name));
        only(name);
        handle = null; status('');
        if (name === 'queue') loadQueue();
    }
    function reset(forCard) {
        cardOnly = !!forCard;
        modalEl.querySelectorAll('[data-abha-full]').forEach(e => e.classList.toggle('d-none', cardOnly));
        $('abhaVerifyTitle').innerHTML = cardOnly ? '<i class="bi bi-person-vcard me-1"></i>Download ABHA card'
                                                  : '<i class="bi bi-patch-check me-1"></i>ABHA with ABDM';
        handle = null; profile = null; patients = []; loadedId = null;
        $('abhaPatients').innerHTML = '';
        $('abhaVerifyNumber').value = field.value;
        $('abhaVerifyMobile').value = digits((phoneField() || {}).value).slice(-10);
        $('abhaVerifyOtp').value = '';
        $('abhaAadhaar').value = '';
        $('abhaEnrolMobile').value = $('abhaVerifyMobile').value;
        $('abhaConsent').checked = false;
        $('abhaAddressInput').value = '';
        $('abhaSkipMobile').classList.add('d-none');
        $('abhaCard').classList.add('d-none');
        $('abhaResultNote').textContent = '';
        otpMode = 'verify'; cardHandle = null; created = false;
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
        const buttons = [$('abhaSendOtp'), $('abhaSendOtpAccount'), $('abhaEnrolSendOtp')];
        let left = 30;
        clearInterval(waitTimer);
        const tick = () => {
            buttons.forEach(b => {
                b.dataset.wait = left > 0 ? '1' : '';
                b.disabled = left > 0;
                const what = b.id === 'abhaEnrolSendOtp' ? 'Aadhaar OTP' : 'OTP';
                b.innerHTML = '<i class="bi bi-send me-1"></i>' + (left > 0 ? 'Resend ' + what + ' in ' + left + 's' : 'Resend ' + what);
            });
            if (left-- <= 0) clearInterval(waitTimer);
        };
        tick();
        waitTimer = setInterval(tick, 1000);
    }
    function otpSent(r, mode) {
        if (!r.success) { status(r.message, 'text-danger'); return; }
        holdResend();
        handle = r.handle;
        otpBox(mode || 'verify');
        status(r.message || 'OTP sent to the patient.', 'text-success');
        $('abhaVerifyOtp').value = '';
        $('abhaVerifyOtp').focus();
    }

    function otpBox(mode) {
        otpMode = mode;
        $('abhaOtpLabel').textContent = mode === 'enrol' ? 'OTP sent to the mobile linked to the Aadhaar'
            : mode === 'enrolMobile' ? 'OTP sent to the mobile given for the ABHA' : 'OTP received by the patient';
        $('abhaSkipMobile').classList.toggle('d-none', mode !== 'enrolMobile');
        show('otp', true);
        $('abhaVerifyOtp').value = '';
        $('abhaVerifyOtp').focus();
    }

    btn.addEventListener('click', () => { reset(false); modal.show(); });
    cardBtn.addEventListener('click', () => { reset(true); modal.show(); });

    // ── Scan and Share queue: refreshed every 10 seconds while the pop-up is open, count on the tab ──────────
    let queueTimer = null;
    async function loadQueue() {
        const r = await post(urls.queueUrl, {});
        const list = r.success ? r.shares : [];
        const count = $('abhaQueueCount');
        count.textContent = list.length; count.classList.toggle('d-none', !list.length);
        if (!modalEl.querySelector('[data-abha-step="queue"]:not(.d-none)')) return;
        $('abhaQueue').innerHTML = !r.success ? '<div class="text-danger">' + esc(r.message) + '</div>'
            : !list.length ? '<div class="text-muted">No patient is waiting. The list updates by itself.</div>'
            : list.map(x => '<div class="list-group-item d-flex justify-content-between align-items-center gap-2">'
                + '<div><span class="badge text-bg-primary me-2 fs-6">' + esc(x.tokenNumber) + '</span><b>' + esc(x.patientName) + '</b> '
                + '<span class="text-muted">' + esc([x.gender, x.yearOfBirth].filter(Boolean).join(', ')) + '</span><br>'
                + '<span class="text-muted">' + esc(x.abhaAddress || x.abhaNumber || '') + (x.mobileLast4 ? ', mobile …' + esc(x.mobileLast4) : '')
                + ', at ' + esc(x.receivedOn) + (x.tokenSentOk === false ? ' <span class="text-warning">(token not delivered to the app)</span>' : '') + '</span></div>'
                + '<div class="text-nowrap"><button type="button" class="btn btn-sm btn-primary" data-share-use="' + esc(x.shareId) + '">Use</button> '
                + '<button type="button" class="btn btn-sm btn-outline-secondary" data-share-dismiss="' + esc(x.shareId) + '" title="Remove from the list"><i class="bi bi-x"></i></button></div></div>').join('');
    }
    modalEl.addEventListener('shown.bs.modal', () => { loadQueue(); queueTimer = setInterval(loadQueue, 10000); });
    modalEl.addEventListener('hidden.bs.modal', () => clearInterval(queueTimer));
    $('abhaQueue').addEventListener('click', async e => {
        const use = e.target.closest('[data-share-use]'), drop = e.target.closest('[data-share-dismiss]');
        if (use) {
            use.disabled = true;
            status('Loading the shared profile…');
            await next(await post(urls.shareUseUrl, { shareId: use.dataset.shareUse }));
            loadQueue();
        } else if (drop) {
            drop.disabled = true;
            const r = await post(urls.shareDismissUrl, { shareId: drop.dataset.shareDismiss });
            if (!r.success) status(r.message, 'text-danger');
            loadQueue();
        }
    });
    modalEl.querySelectorAll('[data-abha-tab]').forEach(t => t.addEventListener('click', () => tab(t.dataset.abhaTab)));
    modalEl.addEventListener('keydown', e => {
        if (e.key !== 'Enter') return;
        e.preventDefault();
        if (e.target.id === 'abhaVerifyOtp') $('abhaVerifyOtpBtn').click();
        else if (e.target.id === 'abhaVerifyNumber') $('abhaSendOtp').click();
        else if (e.target.id === 'abhaVerifyMobile') $('abhaSearchMobile').click();
        else if (e.target.id === 'abhaAadhaar' || e.target.id === 'abhaEnrolMobile') $('abhaEnrolSendOtp').click();
        else if (e.target.id === 'abhaAddressInput') $('abhaCreateAddress').click();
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
        status(otpMode === 'verify' ? 'Verifying…' : otpMode === 'enrol' ? 'Creating the ABHA…' : 'Verifying the mobile…');
        const url = otpMode === 'enrol' ? urls.enrolVerifyUrl : otpMode === 'enrolMobile' ? urls.enrolMobileUrl : urls.verifyUrl;
        await next(await post(url, { handle, otp: $('abhaVerifyOtp').value }));
    }));

    // ── create ABHA (Aadhaar OTP, then the mobile if it is not the Aadhaar one, then the ABHA Address) ──────────
    $('abhaEnrolSendOtp').addEventListener('click', () => busy($('abhaEnrolSendOtp'), async () => {
        const aadhaar = digits($('abhaAadhaar').value);
        if (aadhaar.length !== 12) { status('Aadhaar number must have 12 digits.', 'text-danger'); return; }
        if (digits($('abhaEnrolMobile').value).length < 10) { status('Enter the 10-digit mobile number for the ABHA.', 'text-danger'); return; }
        if (!$('abhaConsent').checked) { status('Read the consent to the patient and tick that they agree.', 'text-danger'); return; }
        status('Sending the Aadhaar OTP…');
        otpSent(await post(urls.enrolOtpUrl, { aadhaar, mobile: $('abhaEnrolMobile').value, consent: true }), 'enrol');
    }));
    $('abhaSkipMobile').addEventListener('click', () => busy($('abhaSkipMobile'), async () => {
        if (!handle) return;
        await next(await post(urls.enrolSkipUrl, { handle }));
    }));
    $('abhaSuggestions').addEventListener('click', e => {
        const b = e.target.closest('[data-abha-suggest]');
        if (b) { $('abhaAddressInput').value = b.dataset.abhaSuggest; $('abhaAddressInput').focus(); }
    });
    $('abhaCreateAddress').addEventListener('click', () => busy($('abhaCreateAddress'), async () => {
        if (!$('abhaAddressInput').value.trim()) { status('Choose or type the ABHA Address.', 'text-danger'); return; }
        status('Creating the ABHA Address…');
        await next(await post(urls.enrolAddressUrl, { handle, address: $('abhaAddressInput').value.trim(), skip: false }));
    }));
    $('abhaSkipAddress').addEventListener('click', () => busy($('abhaSkipAddress'), async () => {
        await next(await post(urls.enrolAddressUrl, { handle, skip: true }));
    }));

    // Every answer says the next stage: another OTP for the mobile, the ABHA Address, or done (verified / created).
    async function next(r) {
        if (!r.success) { status(r.message, 'text-danger'); return; }
        if (r.stage === 'mobile') {
            handle = r.handle;
            $('abhaAadhaar').value = '';
            modalEl.querySelector('.nav').classList.add('d-none');
            only('otp');
            otpBox('enrolMobile');
            holdResend();
            status(r.message, 'text-success');
            return;
        }
        if (r.stage === 'address') {
            handle = r.handle;
            $('abhaAadhaar').value = '';
            setValue('AbhaNumber', r.abhaNumber);
            modalEl.querySelector('.nav').classList.add('d-none');
            only('address');
            $('abhaAddressSuffix').textContent = r.suffix || '@sbx';
            $('abhaSuggestions').innerHTML = (r.suggestions || []).slice(0, 8).map(x =>
                '<button type="button" class="btn btn-sm btn-outline-secondary" data-abha-suggest="' + esc(x) + '">' + esc(x) + '</button>').join('');
            $('abhaAddressInput').value = (r.suggestions || [])[0] || '';
            $('abhaAddressInput').focus();
            status(r.message, 'text-success');
            return;
        }
        handle = null;
        $('abhaAadhaar').value = '';
        if (cardOnly) { cardHandle = r.cardHandle || null; profile = r.profile; showCard(); return; }
        created = !!r.created;
        shareMode = /^Token /.test(r.message || '');
        cardHandle = r.cardHandle || null;
        profile = r.profile;
        patients = r.patients || [];
        // One patient already saved with this ABHA: load them instead of starting a new registration.
        if (patients.length === 1 && typeof window.selectPatient === 'function') await loadPatient(patients[0].patientId);
        setValue('AbhaNumber', profile.abhaNumber);
        if (profile.abhaAddress) setValue('AbhaAddress', profile.abhaAddress);
        shown = null; refreshBadge();
        showResult();
    }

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
        only('result');
        $('abhaResultTitle').textContent = (created ? 'ABHA created: ' : shareMode ? 'Shared by the patient: ' : 'Verified: ') + profile.abhaNumber + (profile.abhaAddress ? ' (' + profile.abhaAddress + ')' : '');
        $('abhaCard').classList.toggle('d-none', !cardHandle);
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
    // Card only: who was verified, and the card downloaded straight away (the button downloads it again).
    function showCard() {
        modalEl.querySelector('.nav').classList.add('d-none');
        only('card');
        const p = profile;
        $('abhaCardTitle').textContent = 'Verified: ' + p.abhaNumber + (p.abhaAddress ? ' (' + p.abhaAddress + ')' : '');
        $('abhaCardWho').innerHTML = '<b>' + esc(p.name || [p.firstName, p.middleName, p.lastName].filter(Boolean).join(' ')) + '</b> '
            + '<span class="text-muted">' + esc([p.gender, p.dateOfBirth || p.yearOfBirth].filter(Boolean).join(', ')) + '</span>';
        $('abhaCardDownload').classList.toggle('d-none', !cardHandle);
        if (!cardHandle) { status('ABDM did not return the login needed for the card. Verify again.', 'text-danger'); return; }
        downloadCard($('abhaCardDownload'));
    }
    $('abhaCardDownload').addEventListener('click', () => downloadCard($('abhaCardDownload')));

    // ABHA card: posted (no handle in a URL), then opened as a file the desk can print or save.
    $('abhaCard').addEventListener('click', () => downloadCard($('abhaCard')));
    const downloadCard = button => busy(button, async () => {
        if (!cardHandle) return;
        const b = new FormData();
        b.append('cardHandle', cardHandle);
        b.append('__RequestVerificationToken', token());
        status('Getting the ABHA card…');
        try {
            const res = await fetch(urls.cardUrl, { method: 'POST', body: b, headers: { 'X-Requested-With': 'XMLHttpRequest' } });
            const type = res.headers.get('Content-Type') || '';
            if (type.includes('json')) { const r = await res.json(); status(r.message, 'text-danger'); return; }
            const blob = await res.blob();
            const a = document.createElement('a');
            a.href = URL.createObjectURL(blob);
            a.download = 'ABHA-card-' + digits(profile.abhaNumber) + (type.includes('pdf') ? '.pdf' : type.includes('jpeg') ? '.jpg' : '.png');
            document.body.appendChild(a); a.click(); a.remove();
            setTimeout(() => URL.revokeObjectURL(a.href), 60000);
            status('ABHA card downloaded.', 'text-success');
        } catch { status('The ABHA card could not be downloaded.', 'text-danger'); }
    });

    $('abhaUseBlank').addEventListener('click', () => fill(true));
    $('abhaUseAll').addEventListener('click', () => fill(false));
})();
