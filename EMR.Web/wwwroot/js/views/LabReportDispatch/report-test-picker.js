/*
 * LAB > Lab Report Dispatch > Numeric Report Print (SQLScripts/2613).
 * A bill with more than one test opens this picker: every test of the report in that scope, by Department > Category, each
 * with a tick box. "Default Print" prints the whole report as always (every Test Category on a new page); "Print ticked"
 * prints only the ticked tests - "On Same Page" one after another, or "Category-wise New Page" each Test Category on a new
 * page. The server builds the PDF either way.
 *
 * window.LabReportTestPicker.open({ url, id, scope, bill, onDefault(), onSelected(sampleIds, samePage, nabl) })
 *   nabl  NABL Group Print (SQLScripts/2690): only the ticked NABL accredited tests, with NABL Logo 1
 *   url   GetReportTestsJson; the tests are read first and the picker opens only when there is a choice to make -
 *         one test, or a failed read, goes straight to the Default Print (the picker never blocks a print).
 */
(function (window, $) {
    'use strict';

    const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
    const SCOPE_CHIP = {
        approved: ['bg-success-subtle text-success border border-success-subtle', 'Approved tests'],
        pending: ['bg-warning-subtle text-warning-emphasis border border-warning-subtle', 'Not Approved copy']
    };

    let ctx = null;        // the open request
    let tests = [];        // [{ sampleIds, ... }] in report order - the index is the tick box's data-i
    let action = null;     // run once the picker has closed, so the print preview never opens over it

    function modalEl() { return document.getElementById('modalReportTests'); }

    function statusBadge(t) {
        if (t.validated === 0) return '<span class="badge rt-st rt-st-ok">Approved</span>';
        if (t.approved === 0) return '<span class="badge rt-st rt-st-val">Validated</span>';
        return '<span class="badge rt-st rt-st-val">' + t.approved + ' of ' + t.parameters + ' approved</span>';
    }

    function render(sections) {
        tests = [];
        let html = '';
        sections.forEach(function (sec, s) {
            if (!sec.tests || !sec.tests.length) return;
            html += '<div class="rt-sec" data-s="' + s + '">'
                + '<div class="rt-sec-head"><input class="form-check-input rt-sec-chk" type="checkbox" checked aria-label="Tick every test of ' + esc(sec.category) + '">'
                + '<span class="rt-dept">' + esc(sec.department) + '</span><span class="rt-sep">&rsaquo;</span><span class="rt-cat">' + esc(sec.category) + '</span>'
                + '<span class="rt-sec-count">' + sec.tests.length + ' test(s)</span></div>';
            sec.tests.forEach(function (t) {
                const i = tests.length;
                tests.push(t);
                html += '<label class="rt-row">'
                    + '<input class="form-check-input rt-chk" type="checkbox" data-i="' + i + '" checked>'
                    + '<span class="rt-name">' + esc(t.title)
                    + (t.package ? ' <span class="rt-pkg" title="Package">' + esc(t.package) + '</span>' : '')
                    + (t.nabl ? ' <span class="rt-nabl-tag" title="NABL accredited test">NABL</span>' : '')
                    // 2690: a profile with NABL and other tests is listed twice - this row is its tests that are not NABL accredited
                    + (t.split && !t.nabl ? ' <span class="rt-part-tag" title="The tests of this profile that are not NABL accredited - printed apart, under the same profile heading">Non-NABL tests</span>' : '')
                    + (t.parameters > 1 ? '<span class="rt-params">' + t.parameters + ' parameters</span>' : '') + '</span>'
                    + statusBadge(t)
                    + '</label>';
            });
            html += '</div>';
        });
        $('#rtList').html(html);
        sync();
    }

    function sync() {
        const $all = $('#rtList .rt-chk'), $on = $all.filter(':checked');
        $('#rtList .rt-sec').each(function () {
            const $c = $(this).find('.rt-chk'), n = $c.filter(':checked').length;
            const box = $(this).find('.rt-sec-chk')[0];
            box.checked = n === $c.length; box.indeterminate = n > 0 && n < $c.length;
        });
        const all = $('#rtAll')[0];
        all.checked = $on.length === $all.length; all.indeterminate = $on.length > 0 && $on.length < $all.length;
        $('#rtCount').text($on.length + ' of ' + $all.length + ' test(s) ticked');
        $('#rtSelCount').text($on.length);
        $('#rtSelected, #rtSelectedPaged').prop('disabled', $on.length === 0);
        // 2690: NABL Group Print needs at least one ticked NABL accredited test; hidden when the report has none
        const nabl = $on.filter(function () { return !!tests[+$(this).data('i')].nabl; }).length;
        const anyNabl = tests.some(function (t) { return !!t.nabl; });
        $('#rtNabl').toggleClass('d-none', !anyNabl).prop('disabled', nabl === 0);
        $('#rtNablCount').text(nabl);
    }

    function close(then) {
        action = then;
        bootstrap.Modal.getOrCreateInstance(modalEl()).hide();
    }

    function open(opts) {
        ctx = opts;
        $.get(opts.url, { labOrderId: opts.id, scope: opts.scope, reportingType: 'Numeric' })
            .done(function (res) {
                if (ctx !== opts) return;
                const sections = (res && res.success && res.sections) || null;
                const count = sections ? sections.reduce(function (n, s) { return n + ((s.tests && s.tests.length) || 0); }, 0) : 0;
                if (!sections || count <= 1) return opts.onDefault();   // nothing to choose
                $('#rtBillChip').text(opts.bill || res.billNo || '—');
                const chip = SCOPE_CHIP[opts.scope];
                $('#rtScopeChip').attr('class', 'badge fs-9 ' + (chip ? chip[0] : 'd-none')).text(chip ? chip[1] : '');
                render(sections);
                action = null;
                bootstrap.Modal.getOrCreateInstance(modalEl()).show();
            })
            .fail(function () { if (ctx === opts) opts.onDefault(); });
    }

    $(function () {
        const el = modalEl();
        if (!el) return;
        $(el).on('hidden.bs.modal', function () {
            const run = action; action = null;
            if (run) run();
        });
        $('#rtList').on('change', '.rt-chk', sync);
        $('#rtList').on('change', '.rt-sec-chk', function () {
            $(this).closest('.rt-sec').find('.rt-chk').prop('checked', this.checked);
            sync();
        });
        $('#rtAll').on('change', function () { $('#rtList .rt-chk').prop('checked', this.checked); sync(); });

        $('#rtDefault').on('click', function () {
            const c = ctx; close(function () { c.onDefault(); });
        });
        function printTicked(samePage, nabl) {
            const ids = [];
            $('#rtList .rt-chk:checked').each(function () {
                const t = tests[+$(this).data('i')];
                if (nabl && !t.nabl) return;   // 2690: NABL Group Print sends only the NABL accredited tests
                (t.sampleIds || []).forEach(function (x) { ids.push(x); });
            });
            if (!ids.length) { if (window.toastr) toastr.warning(nabl ? 'Tick at least one NABL accredited test.' : 'Tick at least one test to print.'); return; }
            const c = ctx; close(function () { c.onSelected(ids, samePage, !!nabl); });
        }
        $('#rtSelected').on('click', function () { printTicked(true); });          // one after another on the same page
        $('#rtSelectedPaged').on('click', function () { printTicked(false); });    // each Test Category on a new page
        $('#rtNabl').on('click', function () { printTicked(true, true); });        // 2690: only the NABL accredited tests, with the NABL logo
    });

    window.LabReportTestPicker = { open: open };
})(window, jQuery);
