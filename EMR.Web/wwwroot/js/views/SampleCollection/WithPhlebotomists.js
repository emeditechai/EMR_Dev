// LAB > Sample Collection: "Samples with phlebotomists" (SQLScripts/2731). Which phlebotomist has which tests: collected on a
// home visit, not handed over to the lab yet. The section is there only when somebody is holding samples; it does not follow
// the page's date filter, so samples from an earlier day are not missed.
(() => {
    const box = document.getElementById('phleboHeld');
    if (!box) return;
    const KEY = 'sampleCollection.withPhlebotomists', EVERY_MS = 60000;
    const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
    const many = (n, word) => `${n} ${word}${n === 1 ? '' : 's'}`;
    // stored wall-clock time 'yyyy-MM-ddTHH:mm:ss', shown as it is
    const when = s => {
        const m = /^(\d{4})-(\d\d)-(\d\d)T(\d\d):(\d\d)/.exec(s || '');
        return m ? `${m[3]}-${MONTHS[m[2] - 1]}-${m[1]} ${String(m[4] % 12 || 12).padStart(2, '0')}:${m[5]} ${m[4] < 12 ? 'AM' : 'PM'}` : '—';
    };
    const group = (rows, keyOf) => {
        const map = new Map();
        rows.forEach(r => { const k = keyOf(r); map.has(k) ? map.get(k).push(r) : map.set(k, [r]); });
        return [...map.values()];
    };

    let last = '', timer = 0;
    let open = true;
    try { open = localStorage.getItem(KEY) !== 'closed'; } catch { /* storage not available */ }

    // one tube: its container, barcode and tests (the tests of a profile after the profile's name)
    const tube = rows => `
        <div class="ph-tube">
            <span class="ph-cap">${esc(rows[0].ContainerType)}</span>${rows[0].BarcodeNo ? `<span class="ph-code">${esc(rows[0].BarcodeNo)}</span>` : ''}
            ${group(rows, r => r.ProfileName || '').map(g => `<span>${g[0].ProfileName ? `<b>${esc(g[0].ProfileName)}:</b> ` : ''}${g.map(r => esc(r.TestName)).join(', ')}</span>`).join('; ')}
        </div>`;

    const visit = rows => {
        const v = rows[0];
        return `
        <tr>
            <td><div class="fw-semibold">${esc(v.PatientName)}</div><div class="text-muted fs-9">${esc(v.PatientCode)}</div>${v.IsUrgent ? '<span class="urgent-flag mt-1"><i class="bi bi-lightning-charge-fill"></i>URGENT</span>' : ''}</td>
            <td class="text-nowrap"><div>${esc(v.BillNo)}</div><div class="text-muted fs-9">${esc(v.TokenNo || '')}</div></td>
            <td class="text-nowrap">${when(v.CollectedAt)}</td>
            <td>${group(rows, r => `${r.BarcodeNo || ''}|${r.ContainerType}`).map(tube).join('')}</td>
        </tr>`;
    };

    const person = rows => {
        const p = rows[0], visits = group(rows, r => r.VisitId);
        return `
        <div class="ph-person">
            <div class="ph-name"><i class="bi bi-person-badge me-1"></i>${esc(p.PhlebotomistName)}${p.PhlebotomistPhone ? `<span class="ph-tel"><i class="bi bi-telephone me-1"></i>${esc(p.PhlebotomistPhone)}</span>` : ''}
                <span class="ph-sum">${many(visits.length, 'patient')}, ${many(rows.length, 'test')}</span></div>
            <div class="table-responsive">
                <table class="table table-sm align-top mb-0 ph-table">
                    <thead><tr><th>Patient</th><th>Bill / Token</th><th>Collected</th><th>Tests</th></tr></thead>
                    <tbody>${visits.map(visit).join('')}</tbody>
                </table>
            </div>
        </div>`;
    };

    function render(tests) {
        const people = group(tests, t => t.PhlebotomistId);
        box.innerHTML = !people.length ? '' : `
            <button type="button" class="ph-head" aria-expanded="${open}" aria-controls="phleboHeldBody">
                <i class="bi bi-person-walking ph-ic"></i>
                <span class="ph-title">Samples with phlebotomists<small>Collected on home visits, not handed over to the lab yet</small></span>
                <span class="ph-chips">${people.map(r => `<span class="ph-chip">${esc(r[0].PhlebotomistName)} <b>${many(r.length, 'test')}</b></span>`).join('')}</span>
                <i class="bi bi-chevron-down ph-arrow"></i>
            </button>
            <div class="ph-body" id="phleboHeldBody"${open ? '' : ' hidden'}>${people.map(person).join('')}</div>`;
        box.classList.toggle('d-none', !people.length);
        window.dispatchEvent(new Event('resize'));   // the two panes below take the space that is left (Index.js)
    }

    async function load() {
        try {
            const res = await (await fetch(box.dataset.url, { headers: { 'X-Requested-With': 'XMLHttpRequest' } })).json();
            if (!res.success) return;
            if (!res.isOn) { clearInterval(timer); timer = 0; }   // switched off for this branch: no need to ask again
            const now = JSON.stringify(res.tests);
            if (now !== last) { last = now; render(res.tests); }
        } catch { /* the next refresh tries again; what is shown stays */ }
    }

    box.addEventListener('click', e => {
        const head = e.target.closest('.ph-head');
        if (!head) return;
        open = !open;
        head.setAttribute('aria-expanded', open);
        document.getElementById('phleboHeldBody').hidden = !open;
        try { localStorage.setItem(KEY, open ? 'open' : 'closed'); } catch { /* storage not available */ }
        window.dispatchEvent(new Event('resize'));
    });
    document.getElementById('btnRefreshList')?.addEventListener('click', load);
    timer = setInterval(() => { if (!document.hidden) load(); }, EVERY_MS);
    load();
})();
