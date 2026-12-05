// Settings > ABDM Facility IDs (SQLScripts/2605). The company list holds each company's page address (encrypted by the
// server); "one HFR ID for all branches" shows the shared box and fills the table with it, read-only.
(function () {
    const company = document.getElementById('hfrCompany');
    if (company) company.addEventListener('change', () => { window.location.href = company.value; });

    const toggle = document.getElementById('hfrSameForAll');
    const shared = document.getElementById('hfrShared');
    const box = document.getElementById('hfrSharedBox');
    const rows = [...document.querySelectorAll('.hfr-branch')];
    if (!toggle || !shared) return;
    const own = rows.map(r => r.value);   // each branch's own ID, given back when the switch is turned off

    function apply() {
        const on = toggle.checked;
        box.classList.toggle('d-none', !on);
        rows.forEach((r, i) => {
            r.readOnly = on;
            r.classList.toggle('bg-body-tertiary', on);
            r.value = on ? shared.value.trim().toUpperCase() : own[i];
        });
    }
    toggle.addEventListener('change', apply);
    shared.addEventListener('input', () => { if (toggle.checked) apply(); });
    rows.forEach((r, i) => r.addEventListener('input', () => { if (!toggle.checked) own[i] = r.value; }));
    apply();
})();
