// Help Center > Patient Flow Chart: one chart at a time (tabs, arrow keys, the dark "continues in" boxes), and full screen.
(function () {
    const page = document.getElementById('pfPage');
    if (!page) return;
    const tabs = [...page.querySelectorAll('[role=tab]')];
    const panels = [...page.querySelectorAll('[role=tabpanel]')];

    function show(id, focus) {
        const tab = tabs.find(t => t.dataset.chart === id) || tabs[0];
        tabs.forEach(t => { t.setAttribute('aria-selected', t === tab); t.tabIndex = t === tab ? 0 : -1; });
        panels.forEach(p => { p.hidden = p.id !== tab.getAttribute('aria-controls'); });
        tab.scrollIntoView({ block: 'nearest', inline: 'nearest' });
        if (focus) tab.focus();
        history.replaceState(null, '', '#' + tab.dataset.chart);
    }

    tabs.forEach((t, i) => {
        t.addEventListener('click', () => show(t.dataset.chart));
        t.addEventListener('keydown', e => {
            const step = { ArrowRight: 1, ArrowLeft: -1 }[e.key];
            if (!step) return;
            e.preventDefault();
            show(tabs[(i + step + tabs.length) % tabs.length].dataset.chart, true);
        });
    });

    // a dark box in a chart opens the chart it names
    page.querySelector('.pf-body').addEventListener('click', e => {
        const a = e.target.closest('a[href^="#"]');
        if (!a) return;
        e.preventDefault();
        show(a.getAttribute('href').slice(1), true);
        if (document.fullscreenElement === page) page.scrollTop = 0; else window.scrollTo(0, 0);
    });

    const full = document.getElementById('pfFull');
    if (!page.requestFullscreen) full.hidden = true;
    full.addEventListener('click', () => document.fullscreenElement ? document.exitFullscreen() : page.requestFullscreen().catch(() => { }));
    document.addEventListener('fullscreenchange', () => {
        const on = document.fullscreenElement === page;
        full.querySelector('i').className = on ? 'bi bi-fullscreen-exit' : 'bi bi-arrows-fullscreen';
        full.querySelector('span').textContent = on ? 'Exit full screen' : 'Full screen';
    });

    window.addEventListener('hashchange', () => show(location.hash.slice(1)));
    show(location.hash.slice(1));
})();
