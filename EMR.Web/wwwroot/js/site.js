// Please see documentation at https://learn.microsoft.com/aspnet/core/client-side/bundling-and-minification
// for details on configuring this project to bundle and minify static web assets.

function encryptQs(params) {
    return $.ajax({
        url: '/Home/EncryptQs',
        type: 'POST',
        contentType: 'application/json',
        data: JSON.stringify(params)
    }).then(function (res) { return res.q; });
}

function encryptedUrl(baseUrl, params) {
    return encryptQs(params).then(function (q) {
        return baseUrl + '?q=' + encodeURIComponent(q);
    });
}

// ── Dropdowns inside a table / any scrolling or clipping box (e.g. the Action menu of a list in .table-responsive) ──
// A container with overflow auto / hidden clips a menu that opens past its edge (the last rows of a list). Such a
// dropdown is drawn with a FIXED popup instead - above the page, never clipped, still placed under its button and
// flipped up near the bottom of the window. Every page, every dropdown (Bootstrap 5.3: the popup is made right after
// this event). Dropdowns outside such a box are not touched.
(function () {
    'use strict';
    function clipped(el) {
        for (var p = el.parentElement; p && p !== document.body; p = p.parentElement) {
            var cs = getComputedStyle(p);
            if (/(auto|scroll|hidden|clip)/.test(cs.overflow + cs.overflowX + cs.overflowY)) return true;
        }
        return false;
    }
    document.addEventListener('show.bs.dropdown', function (e) {
        var toggle = e.target;
        if (!toggle || !window.bootstrap || !bootstrap.Dropdown || toggle.closest('.navbar')) return;
        var dd = bootstrap.Dropdown.getInstance(toggle);
        if (!dd || !dd._config || !clipped(toggle)) return;
        // a fixed popup is not clipped by the box (Popper lets it escape a parent that is not its containing block)
        dd._config.popperConfig = function (cfg) { return Object.assign({}, cfg, { strategy: 'fixed' }); };
        if (dd._popper) { dd._popper.destroy(); dd._popper = null; }   // made again with the fixed popup
    });
})();
