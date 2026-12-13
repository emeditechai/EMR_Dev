/* Hospital Package page: AI Assist (walk-through, questions, smart checks, learning from feedback; SQLScripts 2633-2634).
   Moved out of Form.cshtml (EMR.Web string-literal limit, CS8103). URLs come from window.PKG_ASSIST. */
    // ── AI Assist ──
    (function () {
        const $ = id => document.getElementById(id);
        const panel = new bootstrap.Offcanvas($('aiPanel'));
        $('aiBtn').addEventListener('click', () => { runChecks(); panel.show(); });
        const esc = t => String(t ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
        const target = f => f ? (document.getElementById(f) || document.querySelector('.' + f)) : null;
        function glow(el) {
            if (!el) return;
            document.querySelectorAll('.ai-glow').forEach(x => x.classList.remove('ai-glow'));
            el.scrollIntoView({ behavior: 'smooth', block: 'center' }); el.classList.add('ai-glow');
            setTimeout(() => el.classList.remove('ai-glow'), 4000);
        }
        // walk-through
        const steps = [
            ['formPackageCode', 'Package code', 'A short unique code, e.g. PKG-SURG-02.'],
            ['formPackageName', 'Package name', 'The name patients and insurers know, with the stay: "Laparoscopic Appendicectomy Package (2 Days)".'],
            ['formPackageTypeSelect', 'Package type', 'Groups packages in lists and reports: Surgery, Maternity, Cataract...'],
            ['formValidFrom', 'Validity', 'The package can be chosen only for admissions in these dates. Leave Valid To empty for no end.'],
            ['detailsTable', 'What is included', 'One line per item: head, quantity, rate. Any head listed is billed at 0 during the stay. Add Pharmacy if medicines are included.'],
            ['formTotalPackageAmount', 'Package amount', 'What a cash patient pays. Usually the sum of the lines; may be lower as a package discount.'],
            ['rp-amt', 'Price by room', 'Optional: a different price for each room category (e.g. Private costs more). Empty = package amount.'],
            ['rIncWard', 'Length of stay', 'Ward and ICU days included. Days beyond are extra days.'],
            ['rExWard', 'Extra-day rates', 'Rate for each day beyond the stay. Empty = the room tariff.'],
            ['cap-amt', 'Limits', 'How much of a head is included, e.g. Pharmacy up to 3,000. Anything above is billed as "Above package limit".'],
            ['rInc', 'Included / excluded', 'One item per line. Exclusions (implants, blood, ICU...) avoid disputes at the final bill.'],
            ['rAgeFrom', 'Who it applies to', 'Age, gender and payer types. Admission refuses a package that does not fit.'],
            ['rItemIcu', 'Complication rules', 'When to drop the package and bill item by item: any ICU day, or too many extra days.'],
            ['gst-pct', 'GST per head', 'Leave empty for exempt healthcare packages; fill only for taxable ones.'],
            ['rPre', 'Pre / post-op cover', 'Days before admission and after discharge in which tests / visits belong to the package.']
        ];
        let at = 0;
        function show(i) {
            at = Math.max(0, Math.min(steps.length - 1, i));
            const [f, t, x] = steps[at], el = target(f), box = $('aiTour');
            $('aiTourTitle').textContent = t; $('aiTourText').textContent = x; $('aiTourStep').textContent = (at + 1) + ' / ' + steps.length;
            $('aiTourNext').textContent = at === steps.length - 1 ? 'Finish' : 'Next';
            box.classList.remove('d-none'); glow(el);
            setTimeout(() => {
                const r = el ? el.getBoundingClientRect() : { bottom: 120, left: 40 };
                box.style.top = Math.min(window.innerHeight - box.offsetHeight - 10, r.bottom + 10) + 'px';
                box.style.left = Math.max(10, Math.min(window.innerWidth - 350, r.left)) + 'px';
            }, 450);
        }
        const endTour = () => { $('aiTour').classList.add('d-none'); document.querySelectorAll('.ai-glow').forEach(x => x.classList.remove('ai-glow')); };
        $('aiTourBtn').addEventListener('click', () => { panel.hide(); show(0); });
        $('aiTourNext').addEventListener('click', () => at === steps.length - 1 ? endTour() : show(at + 1));
        $('aiTourPrev').addEventListener('click', () => show(at - 1));
        $('aiTourEnd').addEventListener('click', endTour);
        // questions
        const chips = ['How do limits work?', 'What should I exclude?', 'Patient stays longer?', 'Do I charge GST?', 'Patient moved to ICU?', 'Female-only package?'];
        $('aiChips').innerHTML = chips.map(c => `<button type="button" class="btn btn-light border btn-sm py-0 ai-chip">${esc(c)}</button>`).join('');
        async function ask(q) {
            q = (q || '').trim(); if (!q) return;
            const token = document.querySelector('input[name="__RequestVerificationToken"]')?.value || '';
            const box = document.createElement('div'); box.className = 'border rounded p-2 mb-2 bg-light';
            box.innerHTML = `<div class="text-muted"><i class="bi bi-person me-1"></i>${esc(q)}</div><div class="mt-1">...</div>`;
            $('aiAnswers').prepend(box);
            try {
                const r = await fetch(PKG_ASSIST.ask, { method: 'POST', headers: { 'Content-Type': 'application/json', 'RequestVerificationToken': token }, body: JSON.stringify({ question: q }) });
                const a = await r.json();
                box.lastElementChild.innerHTML = (a.title ? `<b>${esc(a.title)}</b><br>` : '') + esc(a.answer)
                    + (a.field ? ` <a href="#" class="ai-show" data-f="${esc(a.field)}">Show me</a>` : '')
                    + ((a.suggestions || []).length ? `<div class="mt-1 text-muted">Related: ${a.suggestions.map(x => `<a href="#" class="ai-rel">${esc(x)}</a>`).join(' · ')}</div>` : '')
                    + (a.logId ? `<div class="mt-2 ai-fb" data-log="${a.logId}">Was this helpful?
                        <button type="button" class="btn btn-sm btn-light border py-0 ai-yes"><i class="bi bi-hand-thumbs-up"></i></button>
                        <button type="button" class="btn btn-sm btn-light border py-0 ai-no"><i class="bi bi-hand-thumbs-down"></i></button></div>` : '');
            } catch (e) { box.lastElementChild.textContent = 'Could not get an answer.'; }
        }
        $('aiAsk').addEventListener('click', () => { ask($('aiQ').value); $('aiQ').value = ''; });
        $('aiQ').addEventListener('keydown', e => { if (e.key === 'Enter') { e.preventDefault(); $('aiAsk').click(); } });
        // learning: thumbs up teaches this phrasing; thumbs down asks for the right topic
        let topics = [];
        async function loadTopics() {
            try {
                const d = await (await fetch(PKG_ASSIST.topics)).json(); topics = d.topics || [];
                $('aiStats').textContent = `Knows ${d.stats.topics} topics · ${d.stats.seed + d.stats.learned} ways of asking (${d.stats.learned} learned from users) · ${d.stats.asked} questions so far`;
            } catch (e) { }
        }
        async function feedback(box, body) {
            const token = document.querySelector('input[name="__RequestVerificationToken"]')?.value || '';
            const r = await fetch(PKG_ASSIST.feedback, { method: 'POST', headers: { 'Content-Type': 'application/json', 'RequestVerificationToken': token }, body: JSON.stringify(body) });
            const d = await r.json().catch(() => ({}));
            box.innerHTML = d.success ? '<span class="text-success"><i class="bi bi-mortarboard me-1"></i>Thanks - learned.</span>' : '<span class="text-muted">Feedback already recorded.</span>';
            loadTopics();
        }
        document.addEventListener('click', e => {
            const y = e.target.closest('.ai-yes'); if (y) { const f = y.closest('.ai-fb'); feedback(f, { logId: Number(f.dataset.log), helpful: true }); return; }
            const n = e.target.closest('.ai-no');
            if (n) {
                const f = n.closest('.ai-fb');
                f.innerHTML = `Which topic was it? <select class="form-select form-select-sm mt-1 ai-pick"><option value="">Choose...</option>${topics.map(t => `<option value="${t.id}">${esc(t.title)}</option>`).join('')}<option value="0">None of these</option></select>`;
                return;
            }
        });
        document.addEventListener('change', e => {
            const p = e.target.closest('.ai-pick'); if (!p || p.value === '') return;
            const f = p.closest('.ai-fb'), id = Number(p.value);
            feedback(f, { logId: Number(f.dataset.log), helpful: false, correctEntryId: id > 0 ? id : null });
            if (id > 0) setTimeout(() => ask(f.closest('.border')?.querySelector('.text-muted')?.textContent || ''), 300);
        });
        loadTopics();
        document.addEventListener('click', e => {
            const c = e.target.closest('.ai-chip, .ai-rel'); if (c) { e.preventDefault(); ask(c.textContent); }
            const s = e.target.closest('.ai-show'); if (s) { e.preventDefault(); panel.hide(); glow(target(s.dataset.f)); }
        });
        // smart checks
        const num = id => { const v = $(id)?.value; return v === '' || v == null ? null : Number(v); };
        function runChecks() {
            const out = [], amt = num('formTotalPackageAmount') || 0, name = ($('formPackageName')?.value || '').toLowerCase();
            const add = (lvl, text, f) => out.push({ lvl, text, f });
            if (num('rAgeFrom') != null && num('rAgeTo') != null && num('rAgeFrom') > num('rAgeTo')) add('danger', 'Age from is above age to.', 'rAgeFrom');
            if (/matern|deliver|lscs|caesar|hysterect/.test(name) && $('rGender')?.value !== 'Female') add('warning', 'This looks like a women\'s package: set Gender to Female.', 'rGender');
            if (/cataract|phaco/.test(name) && !num('rAgeFrom')) add('info', 'Cataract packages are usually for age 40+.', 'rAgeFrom');
            document.querySelectorAll('.cap-amt').forEach(c => { if (c.value !== '' && amt > 0 && Number(c.value) > amt) add('warning', `The ${c.dataset.head} limit is above the package amount.`, 'cap-amt'); });
            document.querySelectorAll('.rp-amt').forEach(c => { if (c.value !== '' && Number(c.value) <= 0) add('danger', 'A room price must be above 0.', 'rp-amt'); });
            if (num('rIncWard') != null && num('rExWard') == null) add('info', 'No extra ward-day rate: extra days will bill at the room tariff.', 'rExWard');
            if (num('rIncIcu') > 0 && $('rItemIcu')?.checked) add('warning', 'ICU days are included but "any ICU day" switches to item by item: pick one.', 'rItemIcu');
            if (!($('rExc')?.value || '').trim()) add('info', 'No exclusions written: listing them avoids disputes at the final bill.', 'rExc');
            if ((num('rPre') || num('rPost')) && !document.querySelector('.r-cover:checked')) add('warning', 'Pre / post cover days are set but nothing is ticked under Covers.', 'rPre');
            document.querySelectorAll('.gst-pct').forEach(c => { if (c.value !== '' && Number(c.value) > 28) add('danger', 'GST cannot be above 28%.', 'gst-pct'); });
            if (/surg|ectomy|plasty/.test(name) && !$('rItemIcu')?.checked && num('rItemAfter') == null) add('info', 'Surgical package without complication rules: consider "any ICU day".', 'rItemIcu');
            $('aiChecks').innerHTML = out.length ? out.map(o => `<div class="alert alert-${o.lvl} py-1 px-2 mb-1">${esc(o.text)} <a href="#" class="ai-show" data-f="${o.f}">Show</a></div>`).join('')
                : '<div class="text-success"><i class="bi bi-check-circle me-1"></i>Everything looks fine.</div>';
            $('aiBtn').innerHTML = '<i class="bi bi-stars me-1"></i>AI Assist' + (out.some(o => o.lvl !== 'info') ? ` <span class="badge text-bg-warning">${out.filter(o => o.lvl !== 'info').length}</span>` : '');
        }
        document.addEventListener('input', () => { clearTimeout(window.__aiT); window.__aiT = setTimeout(runChecks, 400); });
        document.addEventListener('change', () => { clearTimeout(window.__aiT); window.__aiT = setTimeout(runChecks, 400); });
        setTimeout(runChecks, 800);
    })();
