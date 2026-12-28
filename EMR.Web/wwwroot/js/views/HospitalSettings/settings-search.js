// Hospital Settings (view and edit): the search box filters the parameters of all tabs - and, on the edit page, of the cards
// above them - by title, description, section and shown value. Every word must match. Nothing is changed in the form:
// parameters are only hidden, with a class of their own (hs-off), so fields hidden by a switch stay hidden.
(function () {
    const box = document.getElementById('hsSearchBox'), tabs = document.querySelector('.tab-content');
    if (!box || !tabs) return;
    const info = document.getElementById('hsSearchInfo'), clearBtn = document.getElementById('hsSearchClear');
    const nav = document.getElementById('moduleTabs'), form = document.getElementById('hsForm');
    const norm = s => s.toLowerCase().replace(/\s+/g, ' ');
    const isHeading = e => e.matches('.lab-section-title, .col-12.small.fw-bold, .col-12.small.fw-semibold');

    // a group = a tab or a card: its sections (heading + parameters) and the intro lines that only make sense unfiltered
    const readGroup = (el, body, title) => {
        const g = { el, title, sections: [], extra: [] };
        let sec = null;
        const open = head => { sec = { head, items: [] }; g.sections.push(sec); };
        const add = e => { if (!sec) open(null); sec.items.push(e); };
        [...body.children].forEach(c => {
            if (c.matches('script, input[type=hidden]')) return;
            if (isHeading(c)) open(c);
            else if (c.classList.contains('row')) [...c.children].forEach(x => { if (x.matches('script')) return; if (isHeading(x)) open(x); else add(x); });
            else if (c.matches('p, .d-flex, .lab-soon-row')) g.extra.push(c);   // planned parameters are not results
            else add(c);
        });
        return g;
    };
    const groups = [...tabs.querySelectorAll(':scope > .tab-pane')].map(p => {
        const btn = nav.querySelector(`[data-bs-target="#${p.id}"]`), title = btn.textContent.trim();
        p.dataset.hsTitle = title;
        return Object.assign(readGroup(p, p, title), { btn });
    });
    if (form) form.querySelectorAll(':scope > .card').forEach(c => {
        const body = c.querySelector(':scope > .card-body'), head = c.querySelector(':scope > .card-header');
        if (body) groups.push(readGroup(c, body, head ? head.textContent.trim() : ''));
    });

    // text nodes of an element, without scripts and the choices of a list
    const textNodes = el => {
        const w = document.createTreeWalker(el, NodeFilter.SHOW_TEXT, { acceptNode: n => n.parentElement.closest('script, option') ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT });
        const out = []; while (w.nextNode()) out.push(w.currentNode); return out;
    };
    const textOf = el => textNodes(el).map(n => n.data).join(' ') + ' ' +
        [...el.querySelectorAll('select')].map(s => s.selectedOptions[0]?.text || '').join(' ');
    // hidden by its own switch (loyalty type, scheduled time...): not a result
    const switchedOff = e => e.classList.contains('d-none') || e.style.display === 'none';

    const highlight = (els, words) => {
        if (!window.CSS || !CSS.highlights || !window.Highlight) return;
        CSS.highlights.delete('hs-match');
        const ranges = [];
        els.forEach(el => textNodes(el).forEach(n => {
            const t = n.data.toLowerCase();
            if (t.length !== n.data.length) return;
            words.forEach(w => { for (let i = t.indexOf(w); i >= 0; i = t.indexOf(w, i + w.length)) { const r = new Range(); r.setStart(n, i); r.setEnd(n, i + w.length); ranges.push(r); } });
        }));
        if (ranges.length) CSS.highlights.set('hs-match', new Highlight(...ranges));
    };

    let first = null;
    const run = () => {
        const words = norm(box.value).trim().split(' ').filter(Boolean), on = words.length > 0;
        let total = 0; const hits = [];
        first = null;
        groups.forEach(g => {
            let n = 0;
            g.sections.forEach(s => {
                const head = s.head ? s.head.textContent : '';
                let k = 0;
                s.items.forEach(e => {
                    const text = on ? norm(`${head} ${g.btn ? '' : g.title} ${textOf(e)}`) : '';
                    const ok = !on || words.every(w => text.includes(w));
                    e.classList.toggle('hs-off', !ok);
                    if (on && ok && !switchedOff(e)) { k++; hits.push(e); }
                });
                if (s.head) s.head.classList.toggle('hs-off', on && !k);
                if (on && k && s.head) hits.push(s.head);
                n += k;
            });
            g.extra.forEach(e => e.classList.toggle('hs-off', on));
            g.el.classList.toggle('hs-off', on && !n);
            if (g.btn) {
                g.btn.querySelector('.hs-count')?.remove();
                if (on) g.btn.insertAdjacentHTML('beforeend', `<span class="hs-count">${n}</span>`);
            }
            total += n;
        });
        tabs.classList.toggle('hs-searching', on);
        clearBtn.classList.toggle('d-none', !on);
        info.classList.toggle('d-none', !on);
        info.textContent = total ? `${total} parameter${total === 1 ? '' : 's'} found` : 'No parameter found. Try another word.';
        highlight(on ? hits : [], words);
        first = hits.filter(e => !isHeading(e)).sort((a, b) => a.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING ? -1 : 1)[0] || null;
    };
    const clear = () => { clearTimeout(timer); if (box.value || tabs.classList.contains('hs-searching')) { box.value = ''; run(); } };

    let timer;
    box.addEventListener('input', () => { clearTimeout(timer); timer = setTimeout(run, 120); });
    box.addEventListener('keydown', e => {
        if (e.key === 'Escape') { e.preventDefault(); clear(); }
        else if (e.key === 'Enter') {   // to the first result (its field on the edit page)
            e.preventDefault(); clearTimeout(timer); run();
            if (!first) return;
            first.scrollIntoView({ block: 'center', behavior: 'smooth' });
            first.querySelector('input:not([type=hidden]):not(:disabled), select:not(:disabled), textarea:not(:disabled)')?.focus({ preventScroll: true });
        }
    });
    clearBtn.addEventListener('click', () => { clear(); box.focus(); });
    // a tab clicked while searching: go to its results
    nav.addEventListener('click', e => {
        const g = groups.find(x => x.btn && x.btn === e.target.closest('[data-bs-target]'));
        if (g && tabs.classList.contains('hs-searching') && !g.el.classList.contains('hs-off')) g.el.scrollIntoView({ block: 'start', behavior: 'smooth' });
    });
    // Save shows a refused field on its tab (Edit-2.js): every parameter is back before that check runs
    if (form) form.addEventListener('submit', clear, true);
    if (box.value) run();   // text kept by the browser on Back / reload
})();
