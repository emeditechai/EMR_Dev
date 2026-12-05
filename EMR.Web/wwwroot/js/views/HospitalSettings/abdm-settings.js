// Hospital Settings > OPD > ABDM Connection (SQLScripts/2604): saved on its own, same pattern as the FTP credentials.
(function () {
    const $ = id => document.getElementById(id);
    const box = $('abdmBox');
    if (!box) return;
    const token = () => document.querySelector('input[name="__RequestVerificationToken"]').value;
    const status = (t, cls) => { $('abdmStatus').className = 'small mt-1 ' + (cls || 'text-muted'); $('abdmStatus').textContent = t; };
    function body() {
        const b = new FormData();
        b.append('environment', $('abdmEnvironment').value);
        b.append('clientId', $('abdmClientId').value.trim());
        b.append('clientSecret', $('abdmClientSecret').value);
        b.append('__RequestVerificationToken', token());
        return b;
    }
    async function load() {
        try {
            const r = await (await fetch(box.dataset.loadUrl)).json();
            if (!r.success) return;
            $('abdmEnvironment').value = r.environment || 'SANDBOX';
            $('abdmClientId').value = r.clientId || '';
            $('abdmClientSecret').placeholder = r.hasSecret ? '•••••••• saved — leave blank to keep' : '';
            $('abdmSecretReq').classList.toggle('d-none', r.hasSecret);
            if (r.modifiedDate) status('Last saved ' + new Date(r.modifiedDate).toLocaleString('en-GB'));
        } catch { }
    }
    async function post(url, btn) {
        btn.disabled = true; status('Working…');
        try {
            const r = await (await fetch(url, { method: 'POST', body: body() })).json();
            status(r.message, r.success ? 'text-success' : 'text-danger');
            return r.success;
        } catch { status('Could not reach the server.', 'text-danger'); return false; }
        finally { btn.disabled = false; }
    }
    box.addEventListener('keydown', e => { if (e.key === 'Enter') e.preventDefault(); });
    $('abdmTest').addEventListener('click', () => post(box.dataset.testUrl, $('abdmTest')));
    $('abdmSave').addEventListener('click', async () => {
        if (await post(box.dataset.saveUrl, $('abdmSave'))) { $('abdmClientSecret').value = ''; load(); }
    });
    load();
})();
