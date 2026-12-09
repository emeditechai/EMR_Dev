/* OPD > New Service Booking (Views/OPD/NewServiceBooking.cshtml) - moved out of the view to keep EMR.Web.dll under the
   string-literal limit (CS8103). Server values come in window.NewServiceBookingPage. */
(function () {
    'use strict';

    const opdBase = (window.NewServiceBookingPage || {}).opdBase || '/OPD/';

    // ── Utilities ─────────────────────────────────────────────────────────
    async function fetchJson(url) {
        try { const r = await fetch(url); return r.ok ? await r.json() : null; }
        catch { return null; }
    }

    function showToast(msg, type = 'success') {
        const el = document.createElement('div');
        el.className = `toast align-items-center text-bg-${type} border-0 position-fixed bottom-0 end-0 m-3`;
        el.style.zIndex = 9999;
        el.setAttribute('role', 'alert');
        el.innerHTML = `<div class="d-flex">
            <div class="toast-body fw-semibold"><i class="bi bi-check-circle me-2"></i>${msg}</div>
            <button type="button" class="btn-close btn-close-white me-2 m-auto" data-bs-dismiss="toast"></button>
        </div>`;
        document.body.appendChild(el);
        new bootstrap.Toast(el, { delay: 4000 }).show();
        el.addEventListener('hidden.bs.toast', () => el.remove());
    }

    // ── Select2 init ──────────────────────────────────────────────────────
    const commonOpts = { theme: 'bootstrap-5', width: '100%', dropdownParent: document.body };
    $('.s2-search').select2({ ...commonOpts, minimumResultsForSearch: 1 });

    // ── Search panel interactions ─────────────────────────────────────────
    const searchType  = document.getElementById('searchType');
    const searchLabel = document.getElementById('searchLabel');
    const searchIconI = document.querySelector('#searchIconWrap i');

    searchType.addEventListener('change', () => {
        if (searchType.value === 'phone') {
            searchLabel.textContent = 'Enter Mobile Number';
            searchIconI.className = 'bi bi-telephone';
        } else if (searchType.value === 'code') {
            searchLabel.textContent = 'Enter Patient ID';
            searchIconI.className = 'bi bi-hash';
        } else {
            searchLabel.textContent = 'Enter Patient Name';
            searchIconI.className = 'bi bi-person';
        }
    });

    // ── Auto-suggest as user types ─────────────────────────────────────
    const searchInput   = document.getElementById('searchInput');
    const autoDropdown  = document.getElementById('searchAutoDropdown');
    let   suggestTimer  = null;

    function closeAutoDropdown() {
        autoDropdown.style.display = 'none';
        autoDropdown.innerHTML = '';
    }

    function renderAutoDropdown(data) {
        if (!data?.length) {
            autoDropdown.innerHTML = '<div class="suggest-no-result"><i class="bi bi-search me-1"></i>No patients found</div>';
            autoDropdown.style.display = 'block';
            return;
        }
        autoDropdown.innerHTML = data.map(p => {
            const age = p.dateOfBirth
                ? (() => { const d = new Date(p.dateOfBirth), t = new Date(); let a = t.getFullYear()-d.getFullYear(); if(t.getMonth()<d.getMonth()||(t.getMonth()===d.getMonth()&&t.getDate()<d.getDate())) a--; return a; })()
                : null;
            const ageStr  = age !== null ? age + ' yrs' : '';
            const bg      = p.bloodGroup ? `<span class="badge text-bg-danger ms-1" style="font-size:.63rem">${p.bloodGroup}</span>` : '';
            const rel     = p.relationName ? `<span class="badge text-bg-primary ms-1" style="font-size:.63rem">${p.relationName}</span>` : '';
            const meta    = [p.gender, ageStr].filter(Boolean).join(' · ');
            return `<div class="suggest-item" data-id="${p.patientId}">
                <div style="min-width:0">
                    <div class="fw-semibold" style="font-size:.87rem;white-space:nowrap;overflow:hidden;text-overflow:ellipsis">
                        ${p.fullName}
                        <span class="badge text-bg-secondary font-monospace ms-1" style="font-size:.63rem">${p.patientCode}</span>
                        ${bg}${rel}
                    </div>
                    <div class="text-muted" style="font-size:.76rem">
                        <i class="bi bi-telephone me-1"></i>${p.phoneNumber || ''}${meta ? ' &nbsp;·&nbsp; ' + meta : ''}
                    </div>
                    ${p.address ? `<div class="text-muted" style="font-size:.73rem;white-space:nowrap;overflow:hidden;text-overflow:ellipsis"><i class="bi bi-geo-alt me-1"></i>${p.address}</div>` : ''}
                </div>
                <i class="bi bi-arrow-return-left text-primary flex-shrink-0" style="font-size:.85rem"></i>
            </div>`;
        }).join('');
        autoDropdown.style.display = 'block';
    }

    searchInput.addEventListener('input', () => {
        clearTimeout(suggestTimer);
        const val = searchInput.value.trim();
        if (val.length < 2) { closeAutoDropdown(); return; }
        suggestTimer = setTimeout(async () => {
            const url = searchType.value === 'phone'
                ? opdBase + 'SearchPatientByPhone?phone=' + encodeURIComponent(val)
                : searchType.value === 'code'
                    ? opdBase + 'SearchPatientByCode?code=' + encodeURIComponent(val)
                    : opdBase + 'SearchPatientByName?name=' + encodeURIComponent(val);
            const data = await fetchJson(url);
            renderAutoDropdown(data);
        }, 300);
    });

    autoDropdown.addEventListener('click', e => {
        const item = e.target.closest('.suggest-item');
        if (!item) return;
        closeAutoDropdown();
        searchInput.value = '';
        selectPatient(+item.dataset.id);
    });

    // Close dropdown when clicking outside the search panel
    document.addEventListener('click', e => {
        if (!document.getElementById('searchPanel').contains(e.target)) closeAutoDropdown();
    });

    // Keep manual Search button / Enter key for full modal fallback
    document.getElementById('btnSearch').addEventListener('click', async () => {
        closeAutoDropdown();
        const val = searchInput.value.trim();
        if (!val) return;
        const url = searchType.value === 'phone'
            ? opdBase + 'SearchPatientByPhone?phone=' + encodeURIComponent(val)
            : searchType.value === 'code'
                ? opdBase + 'SearchPatientByCode?code=' + encodeURIComponent(val)
                : opdBase + 'SearchPatientByName?name=' + encodeURIComponent(val);
        await openSearchModal(url);
    });

    searchInput.addEventListener('keypress', e => {
        if (e.key === 'Enter') { e.preventDefault(); document.getElementById('btnSearch').click(); }
    });
    emrSuggestKeys(searchInput, autoDropdown);   // ↓ ↑ Enter Esc on the suggestion list (wwwroot/js/emr-suggest-keys.js)

    // ── Patient info display helpers ──────────────────────────────────────
    function unlockForm() {
        document.getElementById('formGuard').classList.add('unlocked');
        document.getElementById('btnBook').disabled = false;
        document.getElementById('noPatientNotice').style.display = 'none';
    }

    function lockForm() {
        document.getElementById('formGuard').classList.remove('unlocked');
        document.getElementById('btnBook').disabled = true;
        document.getElementById('noPatientNotice').style.display = '';
        document.getElementById('patientInfoCard').style.display = 'none';
    }

    function showPatientCard(p) {
        const initials = ((p.firstName?.[0] ?? '') + (p.lastName?.[0] ?? '')).toUpperCase() || '?';
        document.getElementById('patientAvatar').textContent = initials;

        // Full name from parts (API returns individual parts, not a joined fullName)
        const fullName = [p.salutation, p.firstName, p.middleName, p.lastName].filter(Boolean).join(' ');
        document.getElementById('infoPatientName').textContent = fullName || '—';
        document.getElementById('infoPatientCode').textContent = p.patientCode ?? '';
        document.getElementById('infoPatientGender').textContent = p.gender ?? '—';

        // Blood group badge
        const bgEl = document.getElementById('infoPatientBloodGroup');
        if (p.bloodGroup) { bgEl.textContent = p.bloodGroup; bgEl.style.display = ''; }
        else bgEl.style.display = 'none';

        // Age from DOB
        const ageEl = document.getElementById('infoPatientAge');
        if (p.dateOfBirth) {
            const dob = new Date(p.dateOfBirth);
            const today = new Date();
            let age = today.getFullYear() - dob.getFullYear();
            const hasBirthdayPassed = today.getMonth() > dob.getMonth() ||
                (today.getMonth() === dob.getMonth() && today.getDate() >= dob.getDate());
            if (!hasBirthdayPassed) age--;
            ageEl.textContent = age + ' yrs';
        } else ageEl.textContent = '';

        // Primary phone (always shown)
        document.getElementById('infoPatientPhone').textContent = p.phoneNumber ?? '—';

        // Secondary phone
        const ph2Wrap = document.getElementById('infoPhone2Wrap');
        if (p.secondaryPhoneNumber) {
            document.getElementById('infoPatientPhone2').textContent = p.secondaryPhoneNumber;
            ph2Wrap.style.display = '';
        } else ph2Wrap.style.display = 'none';

        // Email
        const emailWrap = document.getElementById('infoEmailWrap');
        if (p.emailId) {
            document.getElementById('infoPatientEmail').textContent = p.emailId;
            emailWrap.style.display = '';
        } else emailWrap.style.display = 'none';

        // Date of birth
        const dobWrap = document.getElementById('infoDobWrap');
        if (p.dateOfBirth) {
            document.getElementById('infoPatientDob').textContent =
                new Date(p.dateOfBirth).toLocaleDateString('en-IN', { day: '2-digit', month: 'short', year: 'numeric' });
            dobWrap.style.display = '';
        } else dobWrap.style.display = 'none';

        // Guardian
        const guardianWrap = document.getElementById('infoGuardianWrap');
        if (p.guardianName) {
            document.getElementById('infoPatientGuardian').textContent = p.guardianName;
            guardianWrap.style.display = '';
        } else guardianWrap.style.display = 'none';

        // Address
        const addrWrap = document.getElementById('infoAddressWrap');
        if (p.address) {
            document.getElementById('infoPatientAddress').textContent = p.address;
            addrWrap.style.display = '';
        } else addrWrap.style.display = 'none';

        // Identification section
        const hasId = p.identificationNumber || p.identificationTypeName || p.identificationFilePath;
        const idSection = document.getElementById('infoIdSection');
        if (hasId) {
            document.getElementById('infoIdType').textContent = p.identificationTypeName ?? '';
            document.getElementById('infoIdNumber').textContent = p.identificationNumber ?? '';
            const btnView = document.getElementById('btnViewIdDoc');
            if (p.identificationFilePath) {
                // Store the path (already starts with /) as a data attribute for the modal opener
                btnView.dataset.docPath = p.identificationFilePath;
                btnView.style.display = '';
            } else {
                btnView.dataset.docPath = '';
                btnView.style.display = 'none';
            }
            idSection.style.display = '';
        } else idSection.style.display = 'none';

        document.getElementById('patientInfoCard').style.display = '';
    }

    // ── Load patient into form + card ──────────────────────────────────────
    async function populatePatient(patientId) {
        const p = await fetchJson(opdBase + 'GetPatientDetails?id=' + patientId);
        if (!p) { showToast('Could not load patient data.', 'danger'); return; }

        // Set hidden fields for POST
        document.getElementById('hdnPatientId').value   = p.patientId;
        document.getElementById('hdnPatientCode').value = p.patientCode ?? '';
        document.getElementById('hdnOPDServiceId').value = 0;
        document.getElementById('existingFilePath').value = p.identificationFilePath ?? '';
        document.getElementById('hdnFirstName').value  = p.firstName ?? '';
        document.getElementById('hdnLastName').value   = p.lastName  ?? '';
        document.getElementById('hdnGender').value     = p.gender    ?? '';
        document.getElementById('hdnPhone').value      = p.phoneNumber ?? '';

        // Show patient info card and unlock form
        showPatientCard(p);
        unlockForm();

        // Pre-select last consulting doctor (the follow-up's doctor when opened from IPD discharge); clear line items for fresh visit
        const presetDoctor = document.getElementById('ipdFollowUpBanner')?.dataset.presetDoctor;
        if (presetDoctor) {
            $('#ddlDoctor').val(presetDoctor).trigger('change');
        } else if (p.consultingDoctorId) {
            $('#ddlDoctor').val(p.consultingDoctorId).trigger('change');
        } else {
            $('#ddlDoctor').val('').trigger('change');
        }
        lineItems = [];
        renderRows();
        saveJson();

        // Check registration validity for this returning patient
        await checkRegistrationValidity(p.patientId);

        showToast(`Patient loaded — ${p.patientCode} · ${p.fullName ?? ''}`);
        document.dispatchEvent(new CustomEvent('opd:patient-loaded', { detail: p }));
    }

    // Clear patient selection
    document.getElementById('btnClearPatient').addEventListener('click', () => {
        document.getElementById('hdnPatientId').value  = '0';
        document.getElementById('hdnPatientCode').value = '';
        searchInput.value  = '';
        closeAutoDropdown();
        clearRegValidityBadge();
        lockForm();
        lineItems = [];
        renderRows();
        saveJson();
        document.dispatchEvent(new CustomEvent('opd:patient-cleared'));
    });

    // ── Search modal ──────────────────────────────────────────────────────
    async function openSearchModal(url) {
        const data = await fetchJson(url);
        const tbody = document.getElementById('searchResultsBody');
        if (!data?.length) {
            tbody.innerHTML = '<tr><td colspan="4" class="text-center text-muted py-4">No matching patients found.</td></tr>';
        } else {
            tbody.innerHTML = data.map(p => {
                const age = p.dateOfBirth
                    ? (() => { const d = new Date(p.dateOfBirth), t = new Date(); let a = t.getFullYear()-d.getFullYear(); if(t.getMonth()<d.getMonth()||(t.getMonth()===d.getMonth()&&t.getDate()<d.getDate())) a--; return a; })()
                    : null;
                const phone2 = p.secondaryPhoneNumber
                    ? `<div class="text-muted" style="font-size:.78rem"><i class="bi bi-telephone-plus me-1"></i>${p.secondaryPhoneNumber}</div>`
                    : '';
                const bg = p.bloodGroup
                    ? `<span class="badge text-bg-danger ms-1" style="font-size:.7rem">${p.bloodGroup}</span>` : '';
                const ageStr = age !== null
                    ? `<span class="text-muted ms-1" style="font-size:.78rem">${age} yrs</span>` : '';
                return `
                <tr>
                    <td class="ps-3 py-2">
                        <div class="fw-semibold">${p.fullName}</div>
                        <div>
                            <span class="badge text-bg-secondary font-monospace" style="font-size:.68rem">${p.patientCode}</span>
                            ${p.relationName ? `<span class="badge text-bg-primary ms-1" style="font-size:.68rem">${p.relationName}</span>` : ''}
                        </div>
                    </td>
                    <td class="py-2">
                        <div><i class="bi bi-telephone me-1 text-muted"></i>${p.phoneNumber || '--'}</div>
                        ${phone2}
                    </td>
                    <td class="py-2">
                        <div>${p.gender ? `<span class="badge text-bg-light border text-dark" style="font-size:.7rem">${p.gender}</span>` : ''}${bg}${ageStr}</div>
                    </td>
                    <td class="pe-3 py-2 text-end">
                        <button type="button" class="btn btn-sm btn-primary px-3"
                                onclick="selectPatient(${p.patientId})" data-bs-dismiss="modal">
                            <i class="bi bi-person-check-fill me-1"></i>Select
                        </button>
                    </td>
                </tr>`;
            }).join('');
        }
        new bootstrap.Modal(document.getElementById('searchResultModal')).show();
    }

    window.selectPatient = id => populatePatient(id);

    // ── Registration Validity check ───────────────────────────────────────
    window._registrationValid = false;

    function clearRegValidityBadge() {
        window._registrationValid = false;
        const el = document.getElementById('regValidityBadge');
        if (el) { el.textContent = ''; el.classList.add('d-none'); }
    }

    // last OPD visit beside the registration badge (SQLScripts/2323)
    async function showLastVisit(patientId) {
        const el = document.getElementById('lastVisitBadge');
        if (!el) return;
        el.classList.add('d-none'); el.innerHTML = '';
        if (!patientId || patientId === '0') return;
        const v = await fetchJson(opdBase + 'GetLastVisit?patientId=' + patientId);
        if (!v || !v.found) return;
        const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
        const ago = v.daysAgo === 0 ? 'today' : v.daysAgo === 1 ? '1d ago' : v.daysAgo + 'd ago';
        const doc = v.doctorName ? esc(v.doctorName)
                  : v.lastConsultant ? esc(v.lastConsultant) + ' <span class="opacity-75">(' + esc(v.lastConsultantDate) + ')</span>' : '';
        el.innerHTML = '<i class="bi bi-clock-history me-1"></i>' + esc(v.visitDate) + ' <span class="opacity-75">' + ago + '</span>'
            + (doc ? ' · <i class="bi bi-person-badge me-1"></i>' + doc : '')
            + (v.otherBranch && v.branchName ? ' · ' + esc(v.branchName) : '');
        el.title = 'Last visit ' + (v.visitDate || '') + ' - bill ' + (v.billNo || '') + (v.doctorName ? '' : v.lastConsultant ? ' (service only; last consultant on ' + v.lastConsultantDate + ')' : '');
        el.classList.remove('d-none');
    }

    async function checkRegistrationValidity(patientId) {
        clearRegValidityBadge();
        showLastVisit(patientId);
        const rv = await fetchJson(opdBase + 'GetRegistrationValidity?patientId=' + patientId);
        if (!rv || !rv.validityConfigured) return;  // no validity set — always allow registration

        const el = document.getElementById('regValidityBadge');
        if (rv.isRegistrationValid) {
            // Patient's registration is still active — suppress registration items
            window._registrationValid = true;
            const days = rv.remainingDays;
            el.className = 'badge text-bg-warning text-dark d-none';
            el.innerHTML =
                '<i class="bi bi-shield-check me-1"></i>No reg. charge' +
                (days != null ? ` · <strong>${days}</strong>d left` : '');
            el.title = 'Registration Charges Not Applied' + (days != null ? ` - ${days} day${days === 1 ? '' : 's'} remaining` : '');
            el.classList.remove('d-none');
        } else if (rv.registrationNotRequired) {
            // Expired or never registered, but the branch does not require the charge (Hospital Settings > OPD, SQLScripts/2501)
            el.className = 'badge text-bg-info text-dark d-none';
            el.innerHTML = '<i class="bi bi-receipt me-1"></i>Registration Charge Optional';
            el.title = 'Registration has lapsed; Hospital Settings allow consultation without the registration charge.';
            el.classList.remove('d-none');
        } else {
            // Expired or never registered — registration charge will be applied
            el.className = 'badge text-bg-success d-none';
            el.innerHTML = '<i class="bi bi-receipt me-1"></i>Registration Charge Applied';
            el.classList.remove('d-none');
        }
    }

    // ── Line-item management ──────────────────────────────────────────────
    let lineItems  = [];
    let rowCounter = 0;
    const $doctor  = $('#ddlDoctor');

    function saveJson() {
        document.getElementById('hdnLineItemsJson').value = JSON.stringify(lineItems);
    }

    function updateTotal() {
        const total = lineItems.reduce((s, r) => s + (parseFloat(r.serviceCharges) || 0), 0);
        document.getElementById('lineItemTotal').textContent =
            '' + (window.emrCurrency?.symbol ?? '\u20B9') + ' ' + total.toLocaleString((window.emrCurrency?.culture ?? 'en-IN'), { minimumFractionDigits: (window.emrCurrency?.decimals ?? 2), maximumFractionDigits: (window.emrCurrency?.decimals ?? 2) });
    }

    async function loadItemsForRow(rowId, type, selectedId) {
        const $row  = $(`#row-${rowId}`);
        const $item = $row.find('.row-item');
        const doctorId = $doctor.val();

        if ($item.hasClass('select2-hidden-accessible')) $item.select2('destroy');
        $item.empty().append(new Option('-- loading… --', ''));

        let url;
        if (type === 'Consulting') {
            if (!doctorId) {
                $item.empty().append(new Option('-- Select Doctor first --', ''));
                initRowS2($item);
                return;
            }
            url = opdBase + 'GetConsultingFeesByDoctor?doctorId=' + doctorId;
        } else if (type === 'Service') {
            url = opdBase + 'GetServicesByType?type=Service';
        } else {
            $item.empty().append(new Option('-- Select Type first --', ''));
            initRowS2($item);
            return;
        }

        const data = await fetchJson(url);
        $item.empty().append(new Option('-- Select item --', ''));
        (data || []).forEach(s => {
            // Skip registration service if patient's registration is still within validity
            if (s.isRegistration && window._registrationValid) return;
            const o = new Option(s.itemName, s.serviceId);
            o.dataset.charges = s.itemCharges;
            o.dataset.isRegistration = s.isRegistration ? 'true' : 'false';
            $item.append(o);
        });
        if (selectedId) $item.val(selectedId);
        initRowS2($item);

        const sel = $item[0].options[$item[0].selectedIndex];
        setRowCharges($row, rowId, sel?.dataset?.charges || '');
    }

    function initRowS2($el) {
        $el.select2({
            theme: 'bootstrap-5',
            width: '100%',
            dropdownParent: document.body,
            templateResult: function(opt) {
                if (!opt.id) return opt.text;
                const el = opt.element;
                if (el && el.dataset.isRegistration === 'true') {
                    const $w = $('<span class="d-flex align-items-center gap-2"></span>');
                    $w.append($('<span></span>').text(opt.text));
                    $w.append('<span class="badge text-bg-primary" style="font-size:0.7em">Registration</span>');
                    return $w;
                }
                return opt.text;
            }
        });
        $el.on('change', function () {
            const rid = parseInt(this.closest('tr').id.replace('row-', ''));
            const sel = this.options[this.selectedIndex];
            const row = lineItems.find(r => r.rowId === rid);
            if (row) {
                row.serviceId      = parseInt(this.value) || null;
                row.itemName       = sel?.text ?? '';
                row.serviceCharges = parseFloat(sel?.dataset?.charges) || 0;
            }
            setRowCharges($(this).closest('tr'), rid, sel?.dataset?.charges || '');
            updateTotal();
            saveJson();
        });
    }

    function setRowCharges($row, rowId, chargesStr) {
        const val = parseFloat(chargesStr) || 0;
        $row.find('.row-charges').val(val > 0
            ? '' + (window.emrCurrency?.symbol ?? '\u20B9') + ' ' + val.toLocaleString((window.emrCurrency?.culture ?? 'en-IN'), { minimumFractionDigits: (window.emrCurrency?.decimals ?? 2) })
            : '');
        const row = lineItems.find(r => r.rowId === rowId);
        if (row) row.serviceCharges = val;
    }

    function renderRows() {
        const tbody = document.getElementById('lineItemTbody');
        if (!lineItems.length) {
            tbody.innerHTML = `<tr id="emptyRow"><td colspan="4" class="text-center text-muted small py-2">
                <i class="bi bi-info-circle me-1"></i>Click "Add Item" to add a service line</td></tr>`;
            updateTotal();
            return;
        }
        tbody.innerHTML = lineItems.map(r => `
            <tr id="row-${r.rowId}">
                <td>
                    <select class="form-select form-select-sm row-type">
                        <option value="">-- Type --</option>
                        <option value="Consulting"${r.serviceType === 'Consulting' ? ' selected' : ''}>Consulting</option>
                        <option value="Service"${r.serviceType === 'Service' ? ' selected' : ''}>Services</option>
                    </select>
                </td>
                <td><select class="form-select form-select-sm row-item"></select></td>
                <td><input type="text" class="form-control form-control-sm row-charges" readonly placeholder="${(window.emrCurrency?.symbol ?? '\u20B9')} 0.00" /></td>
                <td class="text-center">
                    <button type="button" class="btn btn-sm btn-outline-danger btn-del"
                            data-rowid="${r.rowId}"><i class="bi bi-trash3"></i></button>
                </td>
            </tr>`).join('');

        lineItems.forEach(r => {
            const $row    = $(`#row-${r.rowId}`);
            const $typeEl = $row.find('.row-type');

            $typeEl.select2({ theme: 'bootstrap-5', width: '100%', dropdownParent: document.body,
                               minimumResultsForSearch: Infinity });
            $typeEl.on('change', function () {
                const rid  = parseInt(this.closest('tr').id.replace('row-', ''));
                const row2 = lineItems.find(x => x.rowId === rid);
                if (row2) { row2.serviceType = this.value; row2.serviceId = null; row2.itemName = ''; row2.serviceCharges = 0; }
                loadItemsForRow(rid, this.value, null);
                updateTotal(); saveJson();
            });

            loadItemsForRow(r.rowId, r.serviceType, r.serviceId);

            $row.find('.btn-del').on('click', function () {
                lineItems = lineItems.filter(x => x.rowId !== parseInt($(this).data('rowid')));
                renderRows();
                updateTotal(); saveJson();
            });
        });
    }

    document.getElementById('btnAddItem').addEventListener('click', () => {
        lineItems.push({ rowId: ++rowCounter, serviceType: '', serviceId: null, itemName: '', serviceCharges: 0 });
        renderRows();
        saveJson();
    });

    $doctor.on('change', () => {
        lineItems.forEach(r => {
            if (r.serviceType === 'Consulting') loadItemsForRow(r.rowId, 'Consulting', r.serviceId);
        });
    });

    // ── Form submission guard + confirmation ─────────────────────────────
    document.getElementById('bookingForm').addEventListener('submit', function (e) {
        e.preventDefault();

        const pid = parseInt(document.getElementById('hdnPatientId').value || '0');
        if (pid <= 0) {
            Swal.fire({ icon: 'warning', title: 'No Patient Selected', text: 'Please search and select a patient before booking.', confirmButtonColor: '#0d6efd' });
            return;
        }

        if (!lineItems.length || lineItems.every(r => !r.serviceId)) {
            Swal.fire({ icon: 'warning', title: 'No Services Added', text: 'Please add at least one service or consulting item.', confirmButtonColor: '#0d6efd' });
            return;
        }

        // ── Build summary ──────────────────────────────────────────────
        const patientName = document.getElementById('infoPatientName').textContent.trim();
        const patientCode = document.getElementById('hdnPatientCode').value.trim();
        const doctorText  = $('#ddlDoctor option:selected').text().trim() || '—';
        const remarksVal  = document.getElementById('Remarks')?.value?.trim() || '';

        const rowsHtml = lineItems
            .filter(r => r.serviceId)
            .map(r => `<tr>
                <td style="padding:4px 8px;font-size:.82rem">${r.serviceType}</td>
                <td style="padding:4px 8px;font-size:.82rem">${r.itemName}</td>
                <td style="padding:4px 8px;font-size:.82rem;text-align:right;font-weight:600">
                    ${(window.emrCurrency?.symbol ?? '\u20B9')} ${(r.serviceCharges||0).toLocaleString((window.emrCurrency?.culture ?? 'en-IN'),{minimumFractionDigits: (window.emrCurrency?.decimals ?? 2)})}
                </td>
            </tr>`).join('');

        const total = lineItems.reduce((s, r) => s + (parseFloat(r.serviceCharges) || 0), 0);
        const totalFmt = '' + (window.emrCurrency?.symbol ?? '\u20B9') + ' ' + total.toLocaleString((window.emrCurrency?.culture ?? 'en-IN'), { minimumFractionDigits: (window.emrCurrency?.decimals ?? 2) });

        const summaryHtml = `
            <div style="text-align:left;font-family:inherit">
                <div style="background:#f0f4ff;border-radius:8px;padding:10px 14px;margin-bottom:12px">
                    <div style="font-size:.78rem;color:#6c757d;text-transform:uppercase;letter-spacing:.05em;margin-bottom:3px">Patient</div>
                    <div style="font-weight:700;font-size:.95rem">${patientName}
                        <span style="font-size:.75rem;color:#6c757d;font-weight:400;font-family:monospace"> &nbsp;${patientCode}</span>
                    </div>
                </div>
                <div style="background:#f0f4ff;border-radius:8px;padding:10px 14px;margin-bottom:12px">
                    <div style="font-size:.78rem;color:#6c757d;text-transform:uppercase;letter-spacing:.05em;margin-bottom:3px">Consulting Doctor</div>
                    <div style="font-weight:600;font-size:.9rem">${doctorText}</div>
                </div>
                <div style="background:#f8f9fa;border-radius:8px;overflow:hidden;margin-bottom:12px">
                    <table style="width:100%;border-collapse:collapse">
                        <thead>
                            <tr style="background:#e9ecef">
                                <th style="padding:5px 8px;font-size:.75rem;text-align:left;font-weight:700;color:#495057">Type</th>
                                <th style="padding:5px 8px;font-size:.75rem;text-align:left;font-weight:700;color:#495057">Item</th>
                                <th style="padding:5px 8px;font-size:.75rem;text-align:right;font-weight:700;color:#495057">Charges</th>
                            </tr>
                        </thead>
                        <tbody>${rowsHtml}</tbody>
                        <tfoot>
                            <tr style="background:#e8f5e9;border-top:2px solid #a5d6a7">
                                <td colspan="2" style="padding:6px 8px;font-size:.85rem;font-weight:700;color:#2e7d32">Total</td>
                                <td style="padding:6px 8px;font-size:.9rem;font-weight:800;text-align:right;color:#1b5e20">${totalFmt}</td>
                            </tr>
                        </tfoot>
                    </table>
                </div>
                ${remarksVal ? `<div style="font-size:.8rem;color:#6c757d"><b>Remarks:</b> ${remarksVal}</div>` : ''}
            </div>`;

        const form = this;
        Swal.fire({
            title: '<span style="font-size:1.05rem;font-weight:700">Confirm Booking</span>',
            html: summaryHtml,
            icon: 'question',
            showCancelButton: true,
            confirmButtonText: '<i class="bi bi-calendar2-check-fill me-1"></i> Book Now',
            cancelButtonText:  '<i class="bi bi-x me-1"></i> Cancel',
            confirmButtonColor: '#0d6efd',
            cancelButtonColor:  '#6c757d',
            width: '480px',
            reverseButtons: true,
            focusConfirm: false
        }).then(result => {
            if (result.isConfirmed) {
                saveJson();
                form.submit();
            }
        });
    });

// ── Document viewer modal ─────────────────────────────────────────────
    document.getElementById('btnViewIdDoc').addEventListener('click', openDocModal);

    function openDocModal() {
        const btn  = document.getElementById('btnViewIdDoc');
        const path = btn?.dataset.docPath ?? '';
        if (!path) return;

        const url  = path;                         // already absolute from root e.g. /uploads/patients/...
        const ext  = path.split('.').pop().toLowerCase();
        const isImg = ['jpg','jpeg','png','gif','webp','bmp'].includes(ext);
        const isPdf = ext === 'pdf';

        // Reset previous content
        document.getElementById('docViewerImg').style.display     = 'none';
        document.getElementById('docViewerFrame').style.display   = 'none';
        document.getElementById('docViewerFallback').style.display = 'none';
        document.getElementById('docViewerImg').src   = '';
        document.getElementById('docViewerFrame').src = '';

        if (isImg) {
            const img = document.getElementById('docViewerImg');
            img.src = url;
            img.style.display = '';
        } else if (isPdf) {
            const frame = document.getElementById('docViewerFrame');
            frame.src = url;
            frame.style.display = '';
        } else {
            const fb = document.getElementById('docViewerFallback');
            document.getElementById('docViewerDownload').href = url;
            fb.style.display = '';
        }

        document.getElementById('docViewerFileName').textContent = path.split('/').pop();
        document.getElementById('docViewerOpenLink').href = url;

        new bootstrap.Modal(document.getElementById('docViewerModal')).show();
    }

})();
