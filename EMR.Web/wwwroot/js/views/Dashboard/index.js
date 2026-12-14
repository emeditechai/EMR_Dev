/* Home (Dashboard/Index): "Go to" a screen (Ctrl/⌘ K), module tiles that open "Go to" on a module's screens, a live clock and
   the idle sign-out countdown. Moved from the view (EMR.Web string-literal limit, CS8103). Config: window.HomeDash = { pages }
   - every page the user may open: { t: title, p: menu path, u: url, i: icon class, x: target }. No business data here. */
(function () {
    'use strict';
    var cfg = window.HomeDash || {}, pages = cfg.pages || [];
    var isMac = /Mac|iPhone|iPad/.test(navigator.platform || navigator.userAgent);
    function esc(s) { return String(s || '').replace(/[&<>"']/g, function (c) { return ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]; }); }

    // ---- Go to: every page the user may open (the navbar's own list), filtered as they type ----
    var box = document.getElementById('homeGoTo');
    var input = document.getElementById('homeGoToInput');
    var list = document.getElementById('homeGoToResults');
    var shown = [], active = -1, moduleOnly = null;
    ['homeGoToKey', 'homeTipKey'].forEach(function (id) { var k = document.getElementById(id); if (k) k.textContent = isMac ? '⌘ K' : 'Ctrl K'; });

    function show(items, emptyText) {
        shown = items; active = shown.length ? 0 : -1;
        list.innerHTML = shown.length
            ? shown.map(function (p, i) {
                return '<a class="home-goto-item' + (i === active ? ' active' : '') + '" role="option" href="' + esc(p.u) + '"' +
                    (p.x ? ' target="' + esc(p.x) + '"' : '') + ' data-i="' + i + '"><i class="' + esc(p.i) + '"></i>' +
                    '<span><span>' + esc(p.t) + '</span><small>' + esc(p.p) + '</small></span></a>';
            }).join('')
            : '<div class="home-goto-empty">' + esc(emptyText) + '</div>';
        list.hidden = false;
        input.setAttribute('aria-expanded', 'true');
    }
    function render() {
        if (!input) return;
        var words = input.value.toLowerCase().split(/\s+/).filter(Boolean);
        var pool = moduleOnly ? pages.filter(function (p) { return (p.p || '').split('›')[0].trim() === moduleOnly; }) : pages;
        if (!words.length && !moduleOnly) { close(); return; }
        var found = pool.filter(function (p) {
            var hay = (p.t + ' ' + p.p).toLowerCase();
            return words.every(function (w) { return hay.indexOf(w) >= 0; });
        }).sort(function (a, b) {
            var w = words[0] || '', at = w && a.t.toLowerCase().indexOf(w) === 0 ? 0 : 1, bt = w && b.t.toLowerCase().indexOf(w) === 0 ? 0 : 1;
            return at - bt || a.t.localeCompare(b.t);
        }).slice(0, moduleOnly ? 60 : 12);
        show(found, 'No screen matches "' + input.value + '".');
    }
    function close() {
        if (!list) return;
        list.hidden = true; list.innerHTML = ''; shown = []; active = -1; moduleOnly = null;
        if (input) { input.setAttribute('aria-expanded', 'false'); input.placeholder = 'Go to a screen…'; }
        document.querySelectorAll('.home-mod.on').forEach(function (b) { b.classList.remove('on'); });
    }
    function highlight(i) {
        var items = list.querySelectorAll('.home-goto-item');
        if (!items.length) return;
        active = (i + items.length) % items.length;
        items.forEach(function (el, k) { el.classList.toggle('active', k === active); });
        items[active].scrollIntoView({ block: 'nearest' });
    }
    if (box && input && list) {
        input.addEventListener('input', render);
        input.addEventListener('focus', function () { if (input.value || moduleOnly) render(); });
        input.addEventListener('keydown', function (e) {
            if (e.key === 'ArrowDown') { e.preventDefault(); highlight(active + 1); }
            else if (e.key === 'ArrowUp') { e.preventDefault(); highlight(active - 1); }
            else if (e.key === 'Enter') {
                var p = shown[active];
                if (p) { e.preventDefault(); if (p.x === '_blank') window.open(p.u, '_blank'); else window.location.href = p.u; }
            }
            else if (e.key === 'Escape') { input.value = ''; close(); input.blur(); }
        });
        document.addEventListener('click', function (e) { if (!box.contains(e.target) && !e.target.closest('.home-mod')) close(); });
        document.addEventListener('keydown', function (e) {
            if ((e.ctrlKey || e.metaKey) && !e.altKey && (e.key === 'k' || e.key === 'K')) { e.preventDefault(); input.focus(); input.select(); }
        });
    }

    // ---- module tiles: "Go to" lists that module's screens ----
    document.querySelectorAll('.home-mod').forEach(function (btn) {
        btn.addEventListener('click', function () {
            if (!input) return;
            var name = btn.getAttribute('data-module');
            if (moduleOnly === name) { close(); return; }
            close();
            moduleOnly = name;
            btn.classList.add('on');
            input.value = '';
            input.placeholder = 'Screens of ' + name + ' - type to narrow…';
            box.scrollIntoView({ behavior: 'smooth', block: 'center' });
            input.focus();
            render();
        });
    });

    // ---- live clock in the greeting ----
    var clock = document.getElementById('homeClock');
    if (clock) {
        var tickClock = function () { clock.textContent = new Date().toLocaleTimeString('en-US', { hour: '2-digit', minute: '2-digit', hour12: true }); };
        tickClock(); setInterval(tickClock, 15000);
    }

    // ---- Idle sign-out countdown: the same shared timer the layout signs out with (its script runs after this one) ----
    document.addEventListener('DOMContentLoaded', function () {
        var idleEl = document.getElementById('homeIdle'), bar = document.getElementById('homeIdleBar');
        var idle = window.emrIdle;
        if (!idleEl || !idle || !idle.limitMs) return;
        var minutes = Math.round(idle.limitMs / 60000);
        function tick() {
            var lastAt = 0;
            try { lastAt = +(localStorage.getItem(idle.activityKey) || 0); } catch (e) { }
            if (!lastAt) { idleEl.textContent = 'After ' + minutes + ' minutes without activity in any tab'; if (bar) bar.style.width = '100%'; return; }
            var left = Math.max(0, idle.limitMs - (Date.now() - lastAt));
            var m = Math.floor(left / 60000), s = Math.floor((left % 60000) / 1000);
            idleEl.innerHTML = 'After ' + minutes + ' min idle &middot; <span class="fw-semibold" style="font-variant-numeric:tabular-nums">' +
                m + ':' + (s < 10 ? '0' : '') + s + '</span> left';
            if (bar) {
                var pct = left / idle.limitMs * 100;
                bar.style.width = pct.toFixed(1) + '%';
                bar.className = pct < 15 ? 'low' : pct < 40 ? 'mid' : '';
            }
        }
        tick();
        setInterval(tick, 1000);
    });
})();
