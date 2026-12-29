/* EMR Investigation > Edit: "Linked LAB test", a search over the active LAB tests (SQLScripts/2724) */
$(function () {
    'use strict';
    const $s = $('#LabTestId');
    if (!$s.length) return;
    const line = t => t.testCode + ' - ' + t.testName;
    $s.select2({
        theme: 'bootstrap-5', width: '100%', allowClear: true, placeholder: $s.data('placeholder'),
        ajax: {
            url: $s.data('url'), delay: 250, dataType: 'json',
            data: p => ({ q: p.term || '' }),
            processResults: rows => ({ results: (rows || []).map(t => ({ id: t.labTestId, text: line(t), category: t.category })) })
        },
        // plain text only: select2 escapes strings, and jQuery .text() does here
        templateResult: o => o.category ? $('<div>').text(o.text).append($('<small class="text-muted ms-2">').text(o.category)) : o.text
    });
    $s.on('select2:open', () => document.querySelector('.select2-container--open .select2-search__field')?.focus());
});
