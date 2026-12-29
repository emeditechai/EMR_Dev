// moved from Views/Doctors/Create.cshtml (inline <script>) - EMR.Web string-literal limit (CS8103)
        new TomSelect('#primarySpeciality', { create: false, sortField: { field: 'text', direction: 'asc' } });
        new TomSelect('#secondarySpeciality', { create: false, allowEmptyOption: true });
        // marketing executive: search by name, type or code (Master > General > Marketing Executive)
        new TomSelect('#marketingExecutive', { create: false, allowEmptyOption: true, maxOptions: 500, placeholder: 'Search marketing executive…',
            sortField: [{ field: '$score' }, { field: 'text', direction: 'asc' }] });
        new TomSelect('#departmentMulti', {
            create: false,
            plugins: ['remove_button'],
            maxItems: null,
            hideSelected: true,
            placeholder: 'Select one or more departments'
        });

        const branchElement = document.getElementById('branchMulti');
        if (branchElement) {
            new TomSelect('#branchMulti', {
                create: false,
                plugins: ['remove_button'],
                maxItems: null,
                hideSelected: true,
                placeholder: 'Assign one or more branches'
            });
        }

        // ── Login account toggle ──
        // Is Referral Doctor: show Yes / No next to the switch
        (function () {
            const sw = document.getElementById('IsReferralDoctor'), txt = document.getElementById('isReferralDoctorText');
            if (!sw || !txt) return;
            const paint = () => {
                txt.textContent = sw.checked ? 'Yes' : 'No';
                txt.className = 'badge ms-1 ' + (sw.checked ? 'bg-success-subtle text-success border border-success-subtle'
                                                           : 'bg-secondary-subtle text-secondary border border-secondary-subtle');
            };
            sw.addEventListener('change', paint);
        })();

        const loginToggle = document.getElementById('isLoginRequired');
        const loginPanel  = document.getElementById('loginFieldsPanel');
        function syncLoginPanel() {
            if (loginToggle.checked) {
                loginPanel.classList.remove('d-none');
            } else {
                loginPanel.classList.add('d-none');
            }
        }
        loginToggle.addEventListener('change', syncLoginPanel);
        syncLoginPanel(); // run on page load in case of server-side validation error
    

        // ── SQLScripts/2622: Is RMO (can be set only while an IPD-type department is selected) / Is Under Payroll ──
        (function () {
            const badge = (sw, txt) => {
                if (!sw || !txt) return;
                txt.textContent = sw.checked ? 'Yes' : 'No';
                txt.className = 'badge ms-1 ' + (sw.checked ? 'bg-success-subtle text-success border border-success-subtle'
                                                           : 'bg-secondary-subtle text-secondary border border-secondary-subtle');
            };
            const rmo = document.getElementById('IsRMO'), rmoTxt = document.getElementById('isRMOText'),
                  rmoHint = document.getElementById('rmoHint'), dept = document.getElementById('departmentMulti'),
                  pay = document.getElementById('IsUnderPayroll'), payTxt = document.getElementById('isUnderPayrollText');
            pay?.addEventListener('change', () => badge(pay, payTxt));
            rmo?.addEventListener('change', () => badge(rmo, rmoTxt));
            if (!rmo || !dept) return;
            const ipd = new Set((dept.dataset.ipdIds || '').split(',').filter(Boolean));
            function syncRmo() {
                const hasIpd = Array.from(dept.selectedOptions).some(o => ipd.has(o.value));
                rmo.disabled = !hasIpd;
                rmoHint?.classList.toggle('d-none', hasIpd);
                if (!hasIpd && rmo.checked) { rmo.checked = false; badge(rmo, rmoTxt); }   // no IPD department: not an RMO
            }
            dept.addEventListener('change', syncRmo);
            syncRmo();
        })();
