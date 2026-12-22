// Descriptive Test Template (SQLScripts/2704): a test can have several named templates.
// Shows the templates the chosen test already has (View / Copy) and warns when the name is already used.
// The server checks the name again on save (the name is unique per test).
$(function () {
    var api = document.getElementById('templateNameApi');
    if (!api) return;
    var listUrl = api.dataset.list;
    var ownName = (api.dataset.own || '').trim().toLowerCase();   // Edit: the template's own name is not "taken"
    var $name = $('#templateNameInput');
    var $taken = $('#templateNameTaken');
    var $box = $('#existingTemplatesBox');
    var $list = $('#existingTemplatesList');
    var names = [];

    function esc(s) { return $('<span/>').text(s == null ? '' : String(s)).html(); }

    function currentTestId() { return $('#testSelect').val() || $('#Test_ID').val() || ''; }

    function isTaken() {
        var v = ($name.val() || '').trim().toLowerCase();
        return v !== '' && v !== ownName && names.indexOf(v) >= 0;
    }

    function check() {
        if (isTaken()) {
            $taken.removeClass('d-none').text('This test already has a template named "' + ($name.val() || '').trim() + '". Give this one a different name.');
            $name.addClass('is-invalid');
        } else {
            $taken.addClass('d-none').text('');
            $name.removeClass('is-invalid');
        }
    }

    function load() {
        var testId = currentTestId();
        names = [];
        if (!testId) { $box.addClass('d-none'); check(); return; }
        $.getJSON(listUrl, { testId: testId }).done(function (rows) {
            names = (rows || []).map(function (r) { return String(r.name || '').trim().toLowerCase(); });
            var others = (rows || []).filter(function (r) { return String(r.name || '').trim().toLowerCase() !== ownName; });
            if (!others.length) { $box.addClass('d-none'); check(); return; }
            $list.html(others.map(function (r) {
                return '<span class="d-inline-flex align-items-center border rounded-pill bg-white px-2 py-1 me-2 mb-1">' +
                    '<span class="fw-semibold me-1">' + esc(r.name) + '</span>' +
                    '<span class="text-muted me-2">(' + esc(r.sections) + ' sections)</span>' +
                    '<a href="' + esc(r.viewUrl) + '" target="_blank" class="me-2" title="View this template in a new tab"><i class="bi bi-eye"></i> View</a>' +
                    '<a href="' + esc(r.copyUrl) + '" class="copy-template-link" title="Start a new template from this one (all sections and content)"><i class="bi bi-files"></i> Copy</a>' +
                    '</span>';
            }).join(''));
            $box.removeClass('d-none');
            check();
        }).fail(function () { $box.addClass('d-none'); });
    }

    // Copy replaces what is typed on this page: ask first if something was entered
    $(document).on('click', '.copy-template-link', function (e) {
        if ($('#sectionsContainer .section-card').length > 0 &&
            !confirm('Copy this template? The sections entered on this page will be replaced.')) e.preventDefault();
    });

    $('#testSelect').on('change', function () {
        var text = $(this).find('option:selected').text();
        $('#testNameHidden').val($(this).val() ? text : '');
        load();
    });
    $name.on('input', check);
    $name.closest('form').on('submit', function (e) {
        if (!($name.val() || '').trim()) {
            e.preventDefault(); e.stopImmediatePropagation();
            $taken.removeClass('d-none').text('Template name is required.'); $name.addClass('is-invalid').focus();
            return false;
        }
        if (isTaken()) { e.preventDefault(); e.stopImmediatePropagation(); check(); $name.focus(); return false; }
    });

    load();
});
