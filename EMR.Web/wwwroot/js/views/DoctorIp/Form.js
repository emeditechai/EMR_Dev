// Doctor IP / Agent IP form (Views/DoctorIp/Form.cshtml). Server values come from window.DoctorIpForm.
(function () {
    var cfg = window.DoctorIpForm || { urls: {}, isEdit: false };
    var allItems = [];
    var rows = [];   // {Test_ID, Test_Code, Test_Name, Item_Type, Department_ID, Department_Name, Category_ID, Category_Name, Sub_Category_ID, Sub_Category_Name, MRP, Commission_Rate, Saved}

    function esc(s) { return $('<div>').text(s == null ? '' : String(s)).html(); }
    function alertMsg(type, text) {
        $('#pageAlert').html('<div class="alert alert-' + type + ' alert-dismissible fade show shadow-sm" role="alert">' + esc(text) +
            '<button type="button" class="btn-close" data-bs-dismiss="alert"></button></div>');
        if (type !== 'success') window.scrollTo({ top: 0, behavior: 'smooth' });
    }
    function locked(xhr) {
        if (xhr && xhr.status === 401) { window.location.href = cfg.urls.unlock; return true; }
        return false;
    }
    function rateInput() {
        var v = parseFloat($('#fRate').val());
        if (isNaN(v) || v < 0 || v > 100) { alertMsg('warning', 'Enter a Commission % between 0 and 100.'); return null; }
        return Math.round(v * 100) / 100;
    }
    // Package ids overlap with test ids, so a row is identified by type + id.
    function key(it) { return (it.Item_Type === 'Package' ? 'P' : 'T') + it.Test_ID; }
    function typeBadge(t) {
        var cls = t === 'Package' ? 'bg-warning-subtle text-warning-emphasis border-warning-subtle'
                : t === 'Profile' ? 'bg-primary-subtle text-primary border-primary-subtle'
                : 'bg-secondary-subtle text-secondary border-secondary-subtle';
        return '<span class="badge border ' + cls + '">' + esc(t || 'Test') + '</span>';
    }
    function matches(it) {
        var t = $('#fType').val(), d = $('#fDept').val(), c = $('#fCat').val(), s = $('#fSub').val();
        if (t && (it.Item_Type || 'Test') !== t) return false;
        if (d && String(it.Department_ID) !== d) return false;
        if (c && String(it.Category_ID) !== c) return false;
        if (s && String(it.Sub_Category_ID) !== s) return false;
        return true;
    }
    function inGrid(k) { return rows.some(function (r) { return key(r) === k; }); }
    function toRow(it, rate) {
        return { Test_ID: it.Test_ID, Test_Code: it.Test_Code, Test_Name: it.Test_Name, Item_Type: it.Item_Type,
                 Department_ID: it.Department_ID, Department_Name: it.Department_Name, Category_ID: it.Category_ID, Category_Name: it.Category_Name,
                 Sub_Category_ID: it.Sub_Category_ID, Sub_Category_Name: it.Sub_Category_Name, MRP: it.MRP, Commission_Rate: rate, Saved: false };
    }

    function updateMatchInfo() {
        if (!allItems.length) return;
        var m = allItems.filter(matches), notAdded = m.filter(function (i) { return !inGrid(key(i)); }).length;
        var inG = rows.filter(matches).length;
        $('#matchInfo').html('<i class="bi bi-funnel me-1"></i><strong>' + m.length + '</strong> items match the selected filters; <strong>' + notAdded +
            '</strong> not yet added; <strong>' + inG + '</strong> already in the grid.');
        $('#lblAvail, #lblAvailBtn').text(notAdded);
    }

    // The dropdown lists only tests matching the department / category / sub category that are not yet in the grid.
    function refreshOneTest() {
        var pack = '', prof = '', single = '';
        allItems.forEach(function (i) {
            if (inGrid(key(i)) || !matches(i)) return;
            var group = i.Item_Type === 'Package' ? 'Package' : (i.Category_Name || i.Department_Name || '');
            var o = '<option value="' + key(i) + '">' + esc(i.Test_Code + ' - ' + i.Test_Name + (group ? ' (' + group + ')' : '')) + '</option>';
            if (i.Item_Type === 'Package') pack += o; else if (i.Item_Type === 'Profile') prof += o; else single += o;
        });
        $('#oneTest').html('<option value=""></option>' +
            (prof ? '<optgroup label="Investigation Profiles">' + prof + '</optgroup>' : '') +
            (single ? '<optgroup label="Single Investigations">' + single + '</optgroup>' : '') +
            (pack ? '<optgroup label="Packages">' + pack + '</optgroup>' : '')).val('').trigger('change.select2');
        updateMatchInfo();
    }

    function render() {
        var q = ($('#gridSearch').val() || '').toLowerCase().trim(), html = '', n = 0, sum = 0;
        rows.sort(function (a, b) {
            return (a.Department_Name || '').localeCompare(b.Department_Name || '') || (a.Category_Name || '').localeCompare(b.Category_Name || '') || (a.Test_Name || '').localeCompare(b.Test_Name || '');
        });
        rows.forEach(function (r, idx) {
            sum += r.Commission_Rate;
            if (q && (r.Test_Name || '').toLowerCase().indexOf(q) < 0 && (r.Test_Code || '').toLowerCase().indexOf(q) < 0 &&
                (r.Department_Name || '').toLowerCase().indexOf(q) < 0 && (r.Category_Name || '').toLowerCase().indexOf(q) < 0) return;
            n++;
            var amt = (r.MRP || 0) * r.Commission_Rate / 100;
            html += '<tr data-idx="' + idx + '" class="' + (r.Saved ? '' : 'table-warning') + '">' +
                '<td class="text-muted">' + n + '</td><td>' + typeBadge(r.Item_Type) + '</td><td>' + esc(r.Department_Name) + '</td><td>' + esc(r.Category_Name) + '</td><td>' + esc(r.Sub_Category_Name) + '</td>' +
                '<td class="font-monospace small">' + esc(r.Test_Code) + '</td><td>' + esc(r.Test_Name) + '</td>' +
                '<td class="text-end">' + (r.MRP || 0).toFixed(2) + '</td>' +
                '<td class="text-end"><div class="input-group input-group-sm inp-rate"><input type="number" class="form-control text-end rate" min="0" max="100" step="0.01" value="' + r.Commission_Rate + '"><span class="input-group-text">%</span></div></td>' +
                '<td class="text-end amt">' + amt.toFixed(2) + '</td>' +
                '<td class="text-center"><button type="button" class="btn btn-sm btn-outline-danger del" title="Remove"><i class="bi bi-x-lg"></i></button></td></tr>';
        });
        if (!rows.length) html = '<tr><td colspan="11" class="text-center text-muted py-4"><i class="bi bi-inbox me-1"></i>Nothing added yet. Pick a test, profile or package above, or click "Add all available".</td></tr>';
        else if (!n) html = '<tr><td colspan="11" class="text-center text-muted py-4">No tests match "' + esc(q) + '".</td></tr>';
        $('#tblGrid tbody').html(html);
        $('#bTotal').text(rows.length + ' items');
        $('#bAvg').text('Avg ' + (rows.length ? (sum / rows.length).toFixed(2) : '0') + '%');
        updateMatchInfo();
    }

    $(function () {
        // type-to-search dropdowns, as on the rate list pages (plain Select2)
        $('.s2').each(function () {
            var $s = $(this), ph = $s.data('placeholder'), blank = $s.find('option').first();
            $s.select2(ph ? { width: '100%', placeholder: { id: blank.val(), text: ph }, allowClear: true } : { width: '100%' });
        });

        try { rows = JSON.parse($('#DetailsJson').val() || '[]').map(function (r) { r.Saved = cfg.isEdit && (r.Doctor_IP_Dtl_ID || 0) > 0; r.Commission_Rate = Number(r.Commission_Rate); return r; }); }
        catch (e) { rows = []; }
        render();

        $.ajax({ url: cfg.urls.items, headers: { 'X-Requested-With': 'XMLHttpRequest' } })
            .done(function (res) { allItems = res.data || []; refreshOneTest(); updateMatchInfo(); })
            .fail(function (x) { if (!locked(x)) $('#matchInfo').text('Could not load tests.'); });

        // IP for Doctor / Agent: doctor fields or the franchise
        function isAgent() { return $('#Ip_For').val() === 'Agent'; }
        $('.ip-for').on('change', function () {
            if (!this.checked) return;
            var agent = this.value === 'Agent';
            $('#Ip_For').val(agent ? 'Agent' : 'Doctor');
            $('.ip-doctor').toggle(!agent);
            $('.ip-agent').toggle(agent);
            $('#lblStep1').text((agent ? 'Agent' : 'Doctor') + ' & Period');
            $('#lblSave').text('Save ' + (agent ? 'Agent' : 'Doctor') + ' IP');
            if (agent && $('#Franchise_ID option').length <= 1) alertMsg('warning', 'No active franchise in this branch. Add one in Franchise Master.');
        });

        // Speciality -> doctors
        $('#Speciality_ID').on('change', function () {
            var sid = $(this).val(), $doc = $('#Doctor_ID');
            $doc.html('<option value="0"></option>').val('0').trigger('change');
            if (!sid || sid === '0') return;
            $.ajax({ url: cfg.urls.doctors, data: { specialityId: sid }, headers: { 'X-Requested-With': 'XMLHttpRequest' } })
                .done(function (res) {
                    var o = '<option value="0"></option>';
                    (res.data || []).forEach(function (d) { o += '<option value="' + d.id + '">' + esc(d.name) + '</option>'; });
                    $doc.html(o).val('0').trigger('change');
                    if (!(res.data || []).length) alertMsg('warning', 'No active referral doctors in this speciality. Mark the doctor as "Is Referral Doctor" in Doctor Master.');
                }).fail(locked);
        });

        // Department -> category -> sub category
        $('#fDept').on('change', function () {
            var d = $(this).val();
            $.ajax({ url: cfg.urls.categories, data: d ? { departmentId: d } : {}, headers: { 'X-Requested-With': 'XMLHttpRequest' } })
                .done(function (res) {
                    var o = '<option value=""></option>'; (res.data || []).forEach(function (c) { o += '<option value="' + c.id + '">' + esc(c.name) + '</option>'; });
                    $('#fCat').html(o).val('').trigger('change');
                    refreshOneTest();
                }).fail(locked);
        });
        $('#fCat').on('change', function () {
            var c = $(this).val();
            var done = function (res) {
                var o = '<option value=""></option>'; ((res && res.data) || []).forEach(function (s) { o += '<option value="' + s.id + '">' + esc(s.name) + '</option>'; });
                $('#fSub').html(o).val('').trigger('change');
                refreshOneTest();
            };
            if (!c) { done(null); return; }
            $.ajax({ url: cfg.urls.subCategories, data: { categoryId: c }, headers: { 'X-Requested-With': 'XMLHttpRequest' } }).done(done).fail(locked);
        });
        $('#fSub, #fType').on('change', refreshOneTest);

        $('#btnAddMatching').on('click', function () {
            var rate = rateInput(); if (rate === null) return;
            var add = allItems.filter(function (i) { return matches(i) && !inGrid(key(i)); });
            if (!add.length) { alertMsg('info', 'No new tests match the filters.'); return; }
            add.forEach(function (i) { rows.push(toRow(i, rate)); });
            render(); refreshOneTest();
            alertMsg('success', add.length + ' test(s) added at ' + rate + '%.');
        });
        $('#btnSetMatching').on('click', function () {
            var rate = rateInput(); if (rate === null) return;
            var hit = rows.filter(matches);
            if (!hit.length) { alertMsg('info', 'No tests in the grid match the filters.'); return; }
            hit.forEach(function (r) { r.Commission_Rate = rate; });
            render(); alertMsg('success', 'Commission set to ' + rate + '% on ' + hit.length + ' test(s).');
        });
        $('#btnSetAll').on('click', function () {
            var rate = rateInput(); if (rate === null) return;
            if (!rows.length) { alertMsg('info', 'The grid is empty.'); return; }
            if (!confirm('Set ' + rate + '% on all ' + rows.length + ' tests in the grid?')) return;
            rows.forEach(function (r) { r.Commission_Rate = rate; });
            render(); alertMsg('success', 'Commission set to ' + rate + '% on all tests.');
        });
        // Picking a test adds it straight to the grid (as in B2C / B2B booking).
        $('#oneTest').on('select2:select', function (e) {
            var id = e.params.data.id, rate = rateInput();
            if (!id || rate === null) { $(this).val('').trigger('change.select2'); return; }
            var it = allItems.find(function (i) { return key(i) === id; });
            if (it && !inGrid(id)) {
                rows.push(toRow(it, rate)); render(); refreshOneTest();
                alertMsg('success', it.Test_Name + ' added at ' + rate + '%.');
            }
        });
        $('#chkEnableCopy').on('change', function () {
            if (this.checked) { $('#divCopy').slideDown(150); }
            else { $('#divCopy').slideUp(150); $('#copySource').val('').trigger('change'); $('#copyMode').val('replace').trigger('change.select2'); }
        });
        $('#btnClear').on('click', function () {
            if (!rows.length || !confirm('Remove all ' + rows.length + ' tests from the grid?')) return;
            rows = []; render(); refreshOneTest();
        });
        $('#gridSearch').on('input', render);

        $('#tblGrid').on('change', '.rate', function () {
            var tr = $(this).closest('tr'), r = rows[tr.data('idx')], v = parseFloat($(this).val());
            if (isNaN(v) || v < 0 || v > 100) { $(this).addClass('is-invalid'); return; }
            $(this).removeClass('is-invalid');
            r.Commission_Rate = Math.round(v * 100) / 100;
            tr.find('.amt').text(((r.MRP || 0) * r.Commission_Rate / 100).toFixed(2));
            var sum = rows.reduce(function (a, x) { return a + x.Commission_Rate; }, 0);
            $('#bAvg').text('Avg ' + (sum / rows.length).toFixed(2) + '%');
        });
        $('#tblGrid').on('click', '.del', function () {
            rows.splice($(this).closest('tr').data('idx'), 1); render(); refreshOneTest();
        });

        // Copy from another Doctor IP
        $('#btnCopy').on('click', function () {
            var src = $('#copySource').val(), mode = $('#copyMode').val();
            if (!src) { alertMsg('warning', 'Select the Doctor IP to copy from.'); return; }
            if (mode === 'replace' && rows.length && !confirm('Replace the ' + rows.length + ' tests in the grid with the copied ones?')) return;
            $.ajax({ url: cfg.urls.copySource, data: { q: src }, headers: { 'X-Requested-With': 'XMLHttpRequest' } })
                .done(function (res) {
                    if (!res.success) { alertMsg('danger', res.message); return; }
                    var copied = (res.data || []).map(function (d) { var r = toRow(d, Number(d.Commission_Rate)); return r; });
                    if (mode === 'replace') rows = copied;
                    else copied.forEach(function (r) { if (!inGrid(key(r))) rows.push(r); });
                    render(); refreshOneTest();
                    alertMsg('success', copied.length + ' test(s) copied. Review the rates, then save.');
                }).fail(locked);
        });

        $('#frmDoctorIp').on('submit', function (e) {
            if (isAgent()) {
                if (!$('#Franchise_ID').val() || $('#Franchise_ID').val() === '0') { e.preventDefault(); alertMsg('warning', 'Select the franchise.'); return; }
            } else if (!$('#Doctor_ID').val() || $('#Doctor_ID').val() === '0') { e.preventDefault(); alertMsg('warning', 'Select the referral doctor.'); return; }
            if (!rows.length) { e.preventDefault(); alertMsg('warning', 'Add at least one test, profile or package.'); return; }
            if ($('#tblGrid .rate.is-invalid').length) { e.preventDefault(); alertMsg('warning', 'Fix the highlighted Commission % values (0 - 100).'); return; }
            if ($('#Effective_To').val() < $('#Effective_From').val()) { e.preventDefault(); alertMsg('warning', 'Effective To must be on or after Effective From.'); return; }
            $('#DetailsJson').val(JSON.stringify(rows.map(function (r) {
                return { Test_ID: r.Test_ID, Commission_Rate: r.Commission_Rate, Test_Code: r.Test_Code, Test_Name: r.Test_Name, Item_Type: r.Item_Type,
                         Department_ID: r.Department_ID, Department_Name: r.Department_Name, Category_ID: r.Category_ID, Category_Name: r.Category_Name,
                         Sub_Category_ID: r.Sub_Category_ID, Sub_Category_Name: r.Sub_Category_Name, MRP: r.MRP };
            })));
        });
    });
})();
