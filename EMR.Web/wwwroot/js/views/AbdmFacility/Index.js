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

    // ── Scan and Share QR code: shown in a pop-up, printed on its own page ──────────────────────────────────
    const qrModal = document.getElementById('hfrQrModal');
    document.querySelectorAll('.hfr-qr').forEach(b => b.addEventListener('click', () => {
        document.getElementById('hfrQrName').textContent = b.dataset.name;
        document.getElementById('hfrQrImg').src = b.dataset.qr;
        document.getElementById('hfrQrHfr').textContent = b.dataset.hfr;
        document.getElementById('hfrQrUrl').textContent = b.dataset.url;
        bootstrap.Modal.getOrCreateInstance(qrModal).show();
    }));
    const print = document.getElementById('hfrQrPrint');
    if (print) print.addEventListener('click', () => {
        const w = window.open('', '_blank', 'width=600,height=800');
        if (!w) return;
        const esc = t => String(t).replace(/[&<>"]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));
        w.document.write('<!doctype html><html><head><meta charset="utf-8"><title>Scan and Share</title>'
            + '<style>body{font-family:system-ui,sans-serif;text-align:center;padding:40px}img{width:360px;height:360px}h1{font-size:26px}p{font-size:18px}</style></head><body>'
            + '<h1>' + esc(document.getElementById('hfrQrName').textContent) + '</h1>'
            + '<img src="' + document.getElementById('hfrQrImg').src + '" alt="QR code">'
            + '<p><b>Scan with the ABHA app</b> to share your details and get a token number.</p>'
            + '<p style="font-size:13px;color:#666">HFR ID ' + esc(document.getElementById('hfrQrHfr').textContent) + '</p>'
            + '</body></html>');
        w.document.close();
        w.onload = () => { w.focus(); w.print(); };
    });
})();
