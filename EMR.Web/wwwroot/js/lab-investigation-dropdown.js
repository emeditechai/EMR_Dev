/* LAB B2C / B2B booking: rows, group headings and search of the "Search & Add Investigation / Profile" list.
   Use: $('#ddlInvestigations').select2({ ..., ...LabInvestigationDropdown({ b2b: true }) }) - reads the data-* of each option. */
window.LabInvestigationDropdown = function (cfg) {
    'use strict';
    const b2b = !!(cfg && cfg.b2b);
    const esc = v => String(v ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
    const money = v => window.emrMoney ? window.emrMoney(v) : (window.emrCurrency?.symbol ?? '') + Number(v).toFixed(2);
    const low = v => String(v ?? '').trim().toLowerCase();

    function row(o) {
        if (o.children) return $(`<span>${esc(o.text)}</span><span class="inv-count">${o.children.length}</span>`);
        if (!o.id || !o.element) return o.text;     // "Searching...", "No results found"
        const d = o.element.dataset, mrp = parseFloat(d.price) || 0, rate = b2b ? (parseFloat(d.b2bRate) || mrp) : mrp;
        const tag = (cls, text) => `<span class="inv-tag ${cls}">${text}</span>`;
        return $(`<div class="inv-row">
            <span class="inv-code">${esc(d.code)}</span>
            <span class="inv-name">${esc(d.name || o.text)}${d.isPackage === '1' ? tag('pkg', 'Package') : d.isProfile === '1' ? tag('prof', 'Profile') : ''}${d.outsourced === '1' ? tag('out', 'Outsourced') : ''}</span>
            <span class="inv-meta inv-sample">${d.sample ? '<i class="bi bi-droplet me-1"></i>' + esc(d.sample) : ''}</span>
            <span class="inv-meta inv-tat">${Number(d.tat) > 0 ? '<i class="bi bi-clock me-1"></i>' + esc(d.tat) + ' hrs' : ''}</span>
            <span class="inv-price">${money(rate)}${b2b && mrp !== rate ? `<span class="inv-mrp">MRP ${money(mrp)}</span>` : ''}</span>
        </div>`);
    }

    // every typed word must be in the code, name or sample; codes and names that start with the text come first
    function matcher(params, data) {
        const q = low(params.term);
        if (!q) return data;
        if (!data.children) return null;
        const words = q.split(/\s+/);
        const hits = data.children.filter(o => {
            const d = o.element?.dataset || {}, t = low(`${d.code} ${d.name} ${d.sample}`);
            return words.every(w => t.includes(w));
        });
        if (!hits.length) return null;
        const first = o => low(o.element.dataset.code).startsWith(q) || low(o.element.dataset.name).startsWith(q) ? 0 : 1;
        return $.extend({}, data, { children: hits.sort((a, b) => first(a) - first(b)) });
    }

    return { templateResult: row, matcher: matcher, dropdownCssClass: 'inv-dd' };
};

/* The list always opens under the search box - select2 opens it upwards when there is little room, over the tests already
   added - and the page scrolls just enough to show the whole list above the fixed Save bar. Call once after select2(). */
window.LabInvestigationDropdown.keepBelow = function (sel) {
    'use strict';
    const $s = $(sel), s2 = $s.data('select2'), dd = s2 && s2.dropdown;
    if (!dd || !dd._positionDropdown) return;
    const place = dd._positionDropdown;
    dd._positionDropdown = function () {
        place.apply(this, arguments);
        if (!this.$dropdown.hasClass('select2-dropdown--above')) return;
        this.$dropdown.add(this.$container).removeClass('select2-dropdown--above select2-container--above');
        this.$dropdown.addClass('select2-dropdown--below'); this.$container.addClass('select2-container--below');
        this.$dropdownContainer.css('top', this.$container.offset().top + this.$container.outerHeight(false) - ($(document.body).css('position') === 'static' ? 0 : $(document.body).offset().top));
    };
    function show() {
        if (!s2.isOpen()) return;
        const box = s2.$container[0].getBoundingClientRect(), list = s2.dropdown.$dropdown[0].getBoundingClientRect();
        const bar = document.querySelector('.action-bar'), nav = document.querySelector('header');
        const bottom = window.innerHeight - (bar && getComputedStyle(bar).position === 'sticky' ? bar.offsetHeight : 0) - 8;
        const top = (nav && /sticky|fixed/.test(getComputedStyle(nav).position) ? nav.offsetHeight : 0) + 8;
        // down until the list is in view, but never so far that the search box goes under the menu; up when it is above
        const by = Math.min(list.bottom - bottom, box.top - top);
        if (by > 0 || box.top < top) window.scrollBy({ top: by, behavior: 'instant' });
    }
    $s.on('select2:open', () => setTimeout(show, 0));
};
