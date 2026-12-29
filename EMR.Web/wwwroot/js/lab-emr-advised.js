/* LAB B2C booking (SQLScripts/2723): the loaded patient's last OPD bill beside the membership badge, and the tests the doctor
   advised in the EMR under "Suggested for this bill". Nothing is added without a click; adding goes through the page's own
   addInvestigationOption() checks. The page tells the loaded patient with the 'lab:patient' event. */
$(function () {
    'use strict';
    const box = document.getElementById('emrSuggest'), badge = document.getElementById('loadedOpdBadge'), list = document.getElementById('ddlInvestigations');
    if (!box || !list) return;
    const cur = () => window.emrCurrency || {};
    const esc = v => String(v ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
    const money = v => (cur().symbol || '') + Number(v).toLocaleString(cur().culture, { maximumFractionDigits: cur().decimals ?? 2 });
    const day = d => { const x = d ? new Date(d) : null; return x && !isNaN(x) ? x.toLocaleDateString('en-GB', { day: '2-digit', month: 'short', year: 'numeric' }) : ''; };
    const dr = n => !n ? 'the doctor' : /^dr\b/i.test(n) ? n : 'Dr. ' + n;
    const option = t => t.labTestId ? list.querySelector(`option[value="I_${t.labTestId}"]`) : null;
    const inBill = t => (window.getOrderItemKeys?.() || []).includes('I_' + t.labTestId);
    let patient = 0, tests = [], hidden = new Set(), seq = 0, busy = false;

    // the AI suggestions below leave out what is already shown here
    window.emrAdvisedKeys = () => tests.filter(t => t.labTestId && !hidden.has(t.investigationId)).map(t => 'I_' + t.labTestId);

    async function load(id) {
        const my = ++seq;
        patient = id; tests = []; hidden = new Set();
        badge?.classList.add('d-none');
        render();
        if (!(id > 0)) return;
        try {
            const r = await fetch(box.dataset.url + '?patientId=' + id, { headers: { 'X-Requested-With': 'XMLHttpRequest' } });
            const d = r.ok ? await r.json() : null;
            if (my !== seq || !d) return;
            const b = d.lastBill;
            if (b && badge) {
                badge.innerHTML = `<i class="bi bi-receipt me-1"></i>Last OPD: <span class="font-monospace">${esc(b.opdBillNo)}</span>`;
                badge.title = [`Last OPD bill ${b.opdBillNo}`, day(b.visitDate), b.doctorName && dr(b.doctorName), b.emrDone ? 'EMR completed' : 'EMR not done'].filter(Boolean).join(' · ');
                badge.classList.remove('d-none');
            }
            tests = d.tests || [];
            render();
        } catch { /* billing goes on without it */ }
    }

    function render() {
        const show = tests.filter(t => !hidden.has(t.investigationId) && !inBill(t));
        if (!show.length) { box.style.display = 'none'; box.innerHTML = ''; }
        else {
            const t0 = show[0], ready = show.filter(option);
            const chips = show.map(t => {
                const o = option(t);
                const name = o ? (o.dataset.name || t.investigationName) : t.investigationName;
                const why = o || (t.labTestId && list.options.length < 2) ? 'Advised by ' + dr(t.doctorName) :   // (the search list may still be loading)
                    t.labTestId ? 'Not bookable for this patient here' : 'Not linked to a LAB test: search and add it';
                return `<span class="ais-chip"><span><span class="n">${esc(name)}</span>${o ? ` <span class="p">${esc(money(o.dataset.price || 0))}</span>` : ''}<br><span class="why">${esc(why)}</span></span>`
                    + (o ? `<button type="button" class="ais-add" data-id="${t.investigationId}"><i class="bi bi-plus-lg"></i> Add</button>`
                        : t.labTestId ? '' : `<button type="button" class="ais-add ais-find" data-id="${t.investigationId}"><i class="bi bi-search"></i> Search</button>`)
                    + `<button type="button" class="ais-x" data-id="${t.investigationId}" title="Not for this bill">&times;</button></span>`;
            }).join('');
            box.innerHTML = `<div class="ais-head"><span class="ais-badge ais-emr"><i class="bi bi-clipboard2-pulse"></i>EMR</span>
                <span class="ais-title">Suggested for this bill</span><span>advised by ${esc(dr(t0.doctorName))}</span>
                ${ready.length > 1 ? `<button type="button" class="ais-add ais-all">Add all ${ready.length}</button>` : ''}
                <span class="ais-note">${esc([t0.opdBillNo, day(t0.advisedOn)].filter(Boolean).join(' · '))}</span></div><div class="ais-list">${chips}</div>`;
            box.style.display = 'block';
        }
        document.dispatchEvent(new CustomEvent('lab:emr-advised'));
    }

    const byId = b => tests.find(t => String(t.investigationId) === b.dataset.id);
    box.addEventListener('click', async e => {
        const b = e.target.closest('button'); if (!b || busy) return;
        if (b.classList.contains('ais-x')) { hidden.add(byId(b).investigationId); render(); return; }
        if (b.classList.contains('ais-find')) {
            // the short name in brackets finds more than the full name: "Complete Blood Count (CBC)" -> CBC
            const n = byId(b).investigationName, m = /\(([^()]{2,12})\)\s*$/.exec(n);
            $(list).select2('open');
            const s = document.querySelector('.select2-container--open .select2-search__field');
            if (s) { s.value = m ? m[1] : n; $(s).trigger('input'); s.focus(); }
            return;
        }
        const add = b.classList.contains('ais-all') ? tests.filter(t => !hidden.has(t.investigationId) && !inBill(t) && option(t)) : [byId(b)];
        busy = true;
        try { for (const t of add) if (!inBill(t)) await window.addInvestigationOption('I_' + t.labTestId, { keepClosed: true }); }
        finally { busy = false; render(); }
    });

    // the search list reloads for the patient's gender / age, and the bill changes: what can be added changes too
    let timer = null;
    const again = () => { if (!tests.length || busy) return; clearTimeout(timer); timer = setTimeout(render, 150); };
    new MutationObserver(again).observe(list, { childList: true });
    const body = document.querySelector('#tblLineItems tbody');
    if (body) new MutationObserver(again).observe(body, { childList: true });

    document.addEventListener('lab:patient', e => load(e.detail || 0));
    load(parseInt(document.getElementById('PatientId')?.value, 10) || 0);   // a page opened for a patient
});
