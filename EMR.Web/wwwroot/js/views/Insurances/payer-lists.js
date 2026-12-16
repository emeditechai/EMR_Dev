// Insurance / TPA details: the three lists of a payer (SQLScripts 2670)
//   1. insurers <-> TPAs it is linked to, 2. documents it asks for, 3. agreed (PPN / MoU) packages.
// Each list is saved as a whole with its own Save button.
(function () {
    const box = document.getElementById('payerLists');
    if (!box) return;
    const E = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
    const d10 = v => v ? String(v).substring(0, 10) : '';
    const token = box.querySelector('input[name="__RequestVerificationToken"]').value;
    const money = n => Number(n || 0).toLocaleString(window.emrCurrency?.culture || undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 });
    const sym = (window.emrCurrency?.symbol ?? '₹');
    let data = null;

    const toast = (msg, ok) => {
        if (window.Swal) Swal.fire({ toast: true, position: 'top-end', timer: 2500, showConfirmButton: false, icon: ok ? 'success' : 'error', title: msg });
        else alert(msg);
    };
    const options = (rows, sel, fmt) => '<option value="">-- Select --</option>' +
        rows.map(r => `<option value="${r.Id}" ${String(r.Id) === String(sel) ? 'selected' : ''}>${E(fmt(r))}</option>`).join('');
    const del = '<button type="button" class="btn btn-sm btn-link text-danger p-0" data-del title="Remove"><i class="bi bi-x-lg"></i></button>';

    // ---------- rows ----------
    const linkRow = l => `<tr>
        <td><select class="form-select form-select-sm" data-f="OtherId">${options(data.others, l.OtherId, r => r.Name + ' (' + r.Code + ')')}</select></td>
        <td><input type="date" class="form-control form-control-sm" data-f="FromDate" value="${d10(l.FromDate)}"></td>
        <td><input type="date" class="form-control form-control-sm" data-f="ToDate" value="${d10(l.ToDate)}"></td>
        <td>${del}</td></tr>`;
    const docRow = d => `<tr data-id="${d.DocTypeId}">
        <td><input type="checkbox" class="form-check-input" data-f="Selected" ${d.Selected ? 'checked' : ''}></td>
        <td>${E(d.Name)}</td>
        <td><select class="form-select form-select-sm" data-f="Stage">
            ${[['PREAUTH', 'Pre-auth'], ['CLAIM', 'Claim'], ['BOTH', 'Both']].map(([v, t]) => `<option value="${v}" ${d.Stage === v ? 'selected' : ''}>${t}</option>`).join('')}</select></td>
        <td><input type="checkbox" class="form-check-input" data-f="IsMandatory" ${d.IsMandatory ? 'checked' : ''}></td></tr>`;
    const pkgRow = p => `<tr>
        <td><select class="form-select form-select-sm" data-f="HospitalPackage_ID">${options(data.hospitalPackages, p.HospitalPackage_ID, r => r.Name + ' · ' + r.Code + ' · ' + sym + ' ' + money(r.Amount))}</select></td>
        <td><input class="form-control form-control-sm" data-f="PayerPackageCode" maxlength="50" value="${E(p.PayerPackageCode)}"></td>
        <td><input type="number" step="0.01" min="0" class="form-control form-control-sm text-end" data-f="AgreedAmount" value="${p.AgreedAmount ?? ''}"></td>
        <td><input type="date" class="form-control form-control-sm" data-f="ValidFrom" value="${d10(p.ValidFrom)}"></td>
        <td><input type="date" class="form-control form-control-sm" data-f="ValidTo" value="${d10(p.ValidTo)}"></td>
        <td>${del}</td></tr>`;

    const body = id => box.querySelector('#' + id + ' tbody');
    function render() {
        body('plLinks').innerHTML = data.links.map(linkRow).join('') || '';
        body('plDocs').innerHTML = data.docs.map(docRow).join('');
        body('plPkgs').innerHTML = data.packages.map(pkgRow).join('');
        counts();
    }
    function counts() {
        box.querySelector('#plLinksN').textContent = body('plLinks').rows.length;
        box.querySelector('#plDocsN').textContent = body('plDocs').querySelectorAll('[data-f="Selected"]:checked').length || 'company list';
        box.querySelector('#plPkgsN').textContent = body('plPkgs').rows.length;
    }

    async function load() {
        const r = await fetch(box.dataset.get, { headers: { 'Accept': 'application/json' } });
        data = await r.json();
        render();
    }

    // ---------- read a list back ----------
    const val = (tr, f) => { const el = tr.querySelector(`[data-f="${f}"]`); return el.type === 'checkbox' ? el.checked : (el.value || null); };
    function collect(part) {
        if (part === 'LINKS') return [...body('plLinks').rows].map(tr => ({ OtherId: +val(tr, 'OtherId') || null, FromDate: val(tr, 'FromDate'), ToDate: val(tr, 'ToDate') })).filter(x => x.OtherId);
        if (part === 'DOCS') return [...body('plDocs').rows].filter(tr => val(tr, 'Selected'))
            .map(tr => ({ DocTypeId: +tr.dataset.id, Stage: val(tr, 'Stage'), IsMandatory: val(tr, 'IsMandatory') }));
        return [...body('plPkgs').rows].map(tr => ({
            HospitalPackage_ID: +val(tr, 'HospitalPackage_ID') || null, PayerPackageCode: val(tr, 'PayerPackageCode'),
            AgreedAmount: val(tr, 'AgreedAmount') === null ? null : +val(tr, 'AgreedAmount'), ValidFrom: val(tr, 'ValidFrom'), ValidTo: val(tr, 'ValidTo')
        })).filter(x => x.HospitalPackage_ID);
    }

    box.addEventListener('click', async e => {
        const add = e.target.closest('[data-add]'), rm = e.target.closest('[data-del]'), save = e.target.closest('[data-save-part]');
        if (add) {
            if (add.dataset.add === 'links') body('plLinks').insertAdjacentHTML('beforeend', linkRow({}));
            else body('plPkgs').insertAdjacentHTML('beforeend', pkgRow({}));
            counts();
        } else if (rm) { rm.closest('tr').remove(); counts(); }
        else if (save) {
            save.disabled = true;
            try {
                const r = await fetch(box.dataset.save, {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json', 'RequestVerificationToken': token },
                    body: JSON.stringify({ Part: save.dataset.savePart, Items: collect(save.dataset.savePart) })
                });
                const j = await r.json();
                if (j.success) { toast('Saved', true); await load(); } else toast(j.message || 'Could not save', false);
            } catch { toast('Could not save', false); }
            finally { save.disabled = false; }
        }
    });
    box.addEventListener('change', e => { if (e.target.matches('[data-f="Selected"]')) counts(); });
    // a package picked: suggest its hospital amount as the agreed amount
    box.addEventListener('change', e => {
        if (!e.target.matches('[data-f="HospitalPackage_ID"]')) return;
        const amt = e.target.closest('tr').querySelector('[data-f="AgreedAmount"]');
        const p = data.hospitalPackages.find(x => String(x.Id) === e.target.value);
        if (p && !amt.value) amt.value = p.Amount;
    });

    load().catch(() => toast('Could not load the lists', false));
})();
