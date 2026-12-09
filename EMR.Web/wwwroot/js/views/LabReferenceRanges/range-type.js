/* Reference Range Type (SQLScripts/2616) on Reference Range Create / Edit (_RangeTypeFields.cshtml).
 * 1 Quantitative: Unit, Min / Max, Tier and Thresholds as before.
 * 2 Qualitative:  expected values ticked from Negative / Positive / Absent / Present, saved comma separated.
 * 3 Impression:   free text, max 50 characters - on each age / gender bracket row (grid), or in the block above
 *                  for a single common range.
 * Min / Max show for types 1 and 3; Tier and Thresholds for type 1 only; type 2 has no numbers. The unit is
 * required only for type 1.
 * Load before the page's own script, so its submit check runs first. */
$(function () {
    var $block = $('#rangeTypeBlock');
    if (!$block.length) return;
    var $type = $('#ddlRangeType');

    // numeric inputs of the single range and of the grid entry row (their column wrappers are hidden)
    var minMaxIds = ['#txtSingleLowValue', '#txtSingleHighValue', '#gridLowValue', '#gridHighValue'];
    var quantOnlyIds = ['#ddlSingleTier', '#txtSingleLowThreshold', '#txtSingleHighThreshold', '#gridTier', '#gridLowThreshold', '#gridHighThreshold'];
    var gridMinMaxColumn = 4, gridQuantOnlyColumns = [5, 6];   // Min - Max | Tier, Thresholds
    var gridImpressionColumn = 7;
    function common() { return $('#chkCommonForAll').is(':checked'); }

    function type() { return parseInt($type.val(), 10) || 1; }

    function syncQualitative() {
        var v = $('.rr-qual:checked').map(function () { return this.value; }).get();
        $('#hfQualitativeValues').val(v.join(', '));
    }

    function apply() {
        var t = type(), numeric = t === 1;
        $block.find('.rr-type').hide();
        $block.find('.rr-type-' + t).not(t === 3 && !common() ? '.rr-type-3' : '').show();
        $('.rr-row-impression').toggle(t === 3);

        function show(ids, on) {
            ids.forEach(function (id) {
                var $el = $(id);
                if (!$el.length) return;
                $el.closest('[class*="col-md-"]').toggle(on);
                if (!on) $el.val('');
            });
        }
        show(minMaxIds, t !== 2);
        show(quantOnlyIds, numeric);
        if ($.fn.dataTable && $.fn.dataTable.isDataTable('#dtRanges')) {
            var dt = $('#dtRanges').DataTable();
            dt.column(gridMinMaxColumn).visible(t !== 2, false);
            gridQuantOnlyColumns.forEach(function (c) { dt.column(c).visible(numeric, false); });
            dt.column(gridImpressionColumn).visible(t === 3, false);
            dt.columns.adjust().draw(false);
        }

        // unit: required only for a quantitative range
        var $unit = $('#ddlUnitId');
        $unit.prop('required', numeric);
        $unit.closest('[class*="col-md-"]').find('label .text-danger').toggle(numeric);

        // Qualitative: one range for all ages and genders - no brackets, no "Common for all" choice
        var $commonBanner = $('#chkCommonForAll').closest('.p-3.mb-4');
        $commonBanner.toggle(t !== 2);
        if (t === 2) {
            $('#txtSingleAgeFrom').val('0'); $('#txtSingleAgeTo').val('150');
            $('#ddlSingleAgeUnit').val('Years'); $('#ddlSingleGender').val('All'); $('#ddlSingleTrimester').val('Not Applicable');
            $('#singleRangeSection, #multiRangeSection').hide();
            $('#txtSingleAgeFrom, #txtSingleAgeTo').prop('required', false);
        } else if (!$('#singleRangeSection').is(':visible') && !$('#multiRangeSection').is(':visible')) {
            $('#chkCommonForAll').trigger('change');   // back from Qualitative: show the section of the current mode
        }

        if (t !== 2) { $('.rr-qual').prop('checked', false); syncQualitative(); }
        if (t !== 3 || !common()) $('#txtImpression').val('');
        if (t !== 3) $('#gridImpression').val('');
        $('#impressionCount').text(($('#txtImpression').val() || '').length);
    }

    $type.on('change', apply);
    $('#chkCommonForAll').on('change', function () { setTimeout(apply, 0); });
    $(document).on('change', '.rr-qual', syncQualitative);
    $('#txtImpression').on('input', function () { $('#impressionCount').text(this.value.length); });

    // a new range always starts as Quantitative (1); the user changes the type when needed

    // runs before the page's own submit check: stop the save when the type's value is missing
    $('#refRangeForm').on('submit', function (e) {
        var t = type();
        syncQualitative();
        var msg = null;
        if (t === 2 && !$('#chkCommonForAll').is(':checked')) $('#chkCommonForAll').prop('checked', true);   // saved as one range
        if (t === 2 && !$('#hfQualitativeValues').val()) msg = 'Select at least one expected value (Negative, Positive, Absent, Present).';
        if (t === 3 && common()) {
            var text = ($('#txtImpression').val() || '').trim();
            if (!text) msg = 'Enter the impression.';
            else if (text.length > 50) msg = 'The impression can be at most 50 characters.';
        }
        if (t === 3 && !common()) {
            var rows = [];
            try { rows = JSON.parse($('#hfRangeItemsJson').val() || '[]'); } catch (x) { rows = []; }
            rows.forEach(function (r, i) {
                var v = (r.Impression_Text || '').trim();
                if (!msg && (!v || v.length > 50)) msg = 'Bracket ' + (i + 1) + ': enter an impression of at most 50 characters (Edit the row).';
            });
        }
        if (msg) {
            alert(msg);
            e.preventDefault();
            e.stopImmediatePropagation();
            return false;
        }
    });

    // the page builds its DataTable in its own ready handler: apply once that has run
    setTimeout(apply, 0);
});
