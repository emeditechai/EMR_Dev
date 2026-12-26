// Allergy Panel form: allergens in print order; the choice follows the rule set's antibody (IgE / IgG4).
$(function () {
    $('.select2-single').each(function () {
        $(this).select2({ theme: 'bootstrap-5', width: '100%', placeholder: $(this).data('placeholder') || '-- Select --', allowClear: true });
    });

    var pick = $('#allergenPick'), body = $('#allergenTable tbody'), rules = $('#Rule_Set_Root_ID');

    function antibody() { return rules.find('option:selected').data('antibody') || ''; }

    function refresh() {
        var ab = antibody(), chosen = {}, wrong = false;
        body.children('tr').each(function (i) {
            $(this).find('.num').text(i + 1);
            chosen[$(this).data('id')] = true;
            var bad = ab !== '' && $(this).data('antibody') !== ab;
            $(this).toggleClass('table-danger', bad);
            wrong = wrong || bad;
        });
        $('#allergenCount').text(body.children('tr').length);
        $('#antibodyWarn').toggleClass('d-none', !wrong);
        pick.find('option[value!=""]').each(function () {
            this.disabled = !!chosen[this.value] || (ab !== '' && $(this).data('antibody') !== ab);
        });
    }

    function button(cls, icon, title) {
        return $('<button type="button" class="btn btn-sm btn-link p-0">').addClass(cls).attr('title', title).append($('<i class="bi">').addClass(icon));
    }

    pick.select2({ theme: 'bootstrap-5', width: '100%', placeholder: pick.data('placeholder') });
    pick.on('select2:select', function () {
        var o = pick.find('option:selected');
        body.append($('<tr>').attr({ 'data-id': o.val(), 'data-antibody': o.data('antibody') }).append(
            $('<td class="num text-muted">'),
            $('<td>').append($('<input type="hidden" name="Allergen_IDs">').val(o.val()), document.createTextNode(o.text())),
            $('<td>').text(o.data('group')),
            $('<td class="text-center text-nowrap">').append(button('me-2 up', 'bi-arrow-up', 'Move up'), button('me-2 down', 'bi-arrow-down', 'Move down'), button('text-danger del', 'bi-x-lg', 'Remove'))));
        pick.val('').trigger('change');
        refresh();
    });
    body.on('click', '.up', function () { var r = $(this).closest('tr'); r.prev().before(r); refresh(); });
    body.on('click', '.down', function () { var r = $(this).closest('tr'); r.next().after(r); refresh(); });
    body.on('click', '.del', function () { $(this).closest('tr').remove(); refresh(); });
    rules.on('change', refresh);
    refresh();
});
