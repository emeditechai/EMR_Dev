// Allergy Rule Set form: class band rows, with the same checks as the database shows on Submit.
$(function () {
    $('.select2-single').each(function () {
        $(this).select2({ theme: 'bootstrap-5', width: '100%', placeholder: $(this).data('placeholder') || '-- Select --', allowClear: true });
    });

    var body = $('#bandTable tbody');

    function renumber() {
        body.children('tr').each(function (i) {
            $(this).find('[data-f]').each(function () { this.name = 'Bands[' + i + '].' + $(this).data('f'); });
        });
        check();
    }

    function val(row, f) { return $(row).find('[data-f="' + f + '"]').val().trim(); }

    function check() {
        var bands = body.children('tr').get().map(function (r) {
            return { cls: val(r, 'Class_Code') || '?', from: parseFloat(val(r, 'Lower_Incl')), to: val(r, 'Upper_Excl') === '' ? null : parseFloat(val(r, 'Upper_Excl')), label: val(r, 'Label') };
        });
        var msg = '';
        if (!bands.length) msg = 'Add the class bands.';
        else if (bands.some(function (b) { return isNaN(b.from); })) msg = 'Every band needs a From value.';
        else {
            bands.sort(function (a, b) { return a.from - b.from; });
            bands.some(function (b, i) {
                var next = bands[i + 1];
                if (i === 0 && b.from !== 0) msg = 'The first band must start at 0.';
                else if (!b.label) msg = 'Class ' + b.cls + ' has no label.';
                else if (!next) { if (b.to !== null) msg = 'The last band (class ' + b.cls + ') must have no upper limit.'; }
                else if (b.to === null) msg = 'Class ' + b.cls + ' has no upper limit but class ' + next.cls + ' follows it.';
                else if (b.to < next.from) msg = 'There is a gap between ' + b.to + ' and ' + next.from + '.';
                else if (b.to > next.from) msg = 'Class ' + b.cls + ' and class ' + next.cls + ' overlap between ' + next.from + ' and ' + b.to + '.';
                return msg !== '';
            });
        }
        $('#bandCheck').toggleClass('text-danger', msg !== '').toggleClass('text-success', msg === '').text(msg || 'The bands are complete: no gap and no overlap.');
    }

    $('#addBand').on('click', function () {
        var last = body.children('tr').last(), row;
        if (last.length) {
            row = last.clone();
            row.find('input').not('[type=checkbox],[type=color]').val('');
            row.find('[data-f="Lower_Incl"]').val(val(last, 'Upper_Excl'));
            var n = parseInt(val(last, 'Class_Code'), 10);
            if (!isNaN(n)) row.find('[data-f="Class_Code"]').val(n + 1);
            row.find('[data-f="Is_Positive"]').prop('checked', true);
            body.append(row);
        }
        renumber();
        body.children('tr').last().find('[data-f="Upper_Excl"]').trigger('focus');
    });
    body.on('click', '.del-band', function () {
        if (body.children('tr').length === 1) return;   // one row stays: Add copies it
        $(this).closest('tr').remove();
        renumber();
    });
    body.on('input change', 'input', check);
    check();
});
