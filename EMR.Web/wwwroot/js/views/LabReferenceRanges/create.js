/* Moved from Views/LabReferenceRanges/Create.cshtml (CS8103 string-literal limit). Config: window.LabRefRangePage */
        $(document).ready(function () {
            // Internal array to hold multi-range grid items
            var rangeGridList = [];

            // Initialize DataTables
            var dt = $('#dtRanges').DataTable({
                paging: false,
                searching: false,
                info: false,
                ordering: false,
                language: {
                    emptyTable: "No reference ranges added yet. Use the fields above to add age/gender brackets."
                }
            });

            // Initialize Select2 for auto-suggest search
            $('.select2-test').select2({
                placeholder: '-- Type to search Investigation Test... --',
                allowClear: true,
                width: '100%'
            });

            $('.select2-unit').select2({
                placeholder: '-- Select Unit --',
                allowClear: true,
                width: '100%'
            });

            // Toggle Common For All vs Multi-Range Grid
            function toggleRangeMode() {
                var isCommon = $('#chkCommonForAll').is(':checked');
                if (isCommon) {
                    $('#singleRangeSection').slideDown(200);
                    $('#multiRangeSection').slideUp(200);
                    // Single range inputs mandatory
                    $('#txtSingleAgeFrom, #txtSingleAgeTo').prop('required', true);
                } else {
                    $('#singleRangeSection').slideUp(200);
                    $('#multiRangeSection').slideDown(200);
                    $('#txtSingleAgeFrom, #txtSingleAgeTo').prop('required', false);
                }
            }

            $('#chkCommonForAll').on('change', function () {
                toggleRangeMode();
            });

            toggleRangeMode();

            // Auto-fetch test method and unit when Investigation Test changes
            $('#ddlTestId').on('select2:select change', function () {
                var testId = $(this).val();
                if (!testId) {
                    $('#hfMethodId').val('');
                    $('#txtMethodName').val('');
                    return;
                }

                $.ajax({
                    url: window.LabRefRangePage.testDetailsUrl,
                    type: 'GET',
                    data: { testId: testId },
                    success: function (res) {
                        if (res && res.success) {
                            $('#hfMethodId').val(res.methodId || '');
                            $('#txtMethodName').val(res.methodName || 'N/A');

                            // Set default unit if not already chosen
                            if (res.unitId && !$('#ddlUnitId').val()) {
                                $('#ddlUnitId').val(res.unitId).trigger('change');
                            }

                            // If test has specific gender applicability and current is "All", set it
                            if (res.gender && res.gender !== 'All') {
                                $('#gridGender').val(res.gender);
                                $('#ddlSingleGender').val(res.gender);
                            }
                        }
                    },
                    error: function () {
                        console.warn('Could not fetch test details.');
                    }
                });
            });

            var editingRowIndex = -1;

            function resetGridEntryForm() {
                editingRowIndex = -1;
                $('#gridAgeFrom').val('0');
                $('#gridAgeTo').val('100');
                $('#gridAgeUnit').val('Years');
                $('#gridGender').val('All');
                $('#gridTrimester').val('Not Applicable');
                $('#gridLowValue').val('');
                $('#gridHighValue').val('');
                $('#gridTier').val('');
                $('#gridLowThreshold').val('');
                $('#gridHighThreshold').val('');
                $('#gridRemarks').val('');
                $('#gridImpression').val('');

                $('#gridCardTitle').html('<i class="bi bi-plus-circle me-1 text-success"></i>Add Age & Gender Bracket Row');
                $('#editRowBadge').addClass('d-none');
                $('#btnAddGridRow').html('<i class="bi bi-plus-lg me-1"></i> Add to Table').removeClass('btn-primary').addClass('btn-success');
                $('#btnCancelEditRow').addClass('d-none');
                $('#dtRanges tbody tr').removeClass('table-primary');
            }

            // Render Table Rows
            function renderGridTable() {
                dt.clear();
                rangeGridList.forEach(function (item, idx) {
                    var editBtn = '<button type="button" class="btn btn-outline-primary btn-sm p-1 me-1 btn-edit-row" data-index="' + idx + '" title="Edit Row"><i class="bi bi-pencil"></i></button>';
                    var delBtn = '<button type="button" class="btn btn-outline-danger btn-sm p-1 btn-delete-row" data-index="' + idx + '" title="Remove Row"><i class="bi bi-trash"></i></button>';
                    
                    var genderBadge = '<span class="badge bg-secondary-subtle text-dark border">' + item.Gender + '</span>';
                    if (item.Gender === 'Male') genderBadge = '<span class="badge bg-primary-subtle text-primary border border-primary-subtle">Male</span>';
                    else if (item.Gender === 'Female') genderBadge = '<span class="badge bg-danger-subtle text-danger border border-danger-subtle">Female</span>';
                    else if (item.Gender === 'Transgender') genderBadge = '<span class="badge bg-purple-subtle text-purple border border-purple-subtle">Transgender</span>';

                    var ageDisp = '<strong>' + item.Age_From + ' - ' + item.Age_To + '</strong> <small class="text-muted">' + item.Age_Unit + '</small>';

                    var minMaxDisp = '-';
                    if (item.Low_Value !== null && item.Low_Value !== undefined && item.High_Value !== null && item.High_Value !== undefined) {
                        minMaxDisp = '<span class="text-success fw-bold">' + item.Low_Value + ' - ' + item.High_Value + '</span>';
                    } else if (item.Low_Value !== null && item.Low_Value !== undefined) {
                        minMaxDisp = '<span class="text-success fw-bold">&ge; ' + item.Low_Value + '</span>';
                    } else if (item.High_Value !== null && item.High_Value !== undefined) {
                        minMaxDisp = '<span class="text-success fw-bold">&le; ' + item.High_Value + '</span>';
                    }

                    var tierBadge = '<span class="text-muted">-</span>';
                    if (item.Tier === 'Critical Value') {
                        tierBadge = '<span class="badge bg-warning-subtle text-warning-emphasis border border-warning-subtle"><i class="bi bi-exclamation-triangle me-1"></i>Critical</span>';
                    } else if (item.Tier === 'Panic Value') {
                        tierBadge = '<span class="badge bg-danger-subtle text-danger border border-danger-subtle"><i class="bi bi-exclamation-octagon me-1"></i>Panic</span>';
                    } else if (item.Tier === 'Reportable Range') {
                        tierBadge = '<span class="badge bg-info-subtle text-info border border-info-subtle">Reportable</span>';
                    }

                    var thresholdDisp = '-';
                    if (item.Low_Threshold !== null && item.Low_Threshold !== undefined && item.High_Threshold !== null && item.High_Threshold !== undefined) {
                        thresholdDisp = '<small class="text-dark fw-semibold">' + item.Low_Threshold + ' - ' + item.High_Threshold + '</small>';
                    } else if (item.Low_Threshold !== null && item.Low_Threshold !== undefined) {
                        thresholdDisp = '<small class="text-dark fw-semibold">&lt; ' + item.Low_Threshold + '</small>';
                    } else if (item.High_Threshold !== null && item.High_Threshold !== undefined) {
                        thresholdDisp = '<small class="text-dark fw-semibold">&gt; ' + item.High_Threshold + '</small>';
                    }

                    var rowNode = dt.row.add([
                        (idx + 1),
                        ageDisp,
                        genderBadge,
                        item.Pregnancy_Trimester || 'Not Applicable',
                        minMaxDisp,
                        tierBadge,
                        thresholdDisp,
                        item.Impression_Text ? $('<div>').text(item.Impression_Text).html() : '-',
                        item.Special_Remarks || '-',
                        '<div class="text-center text-nowrap">' + editBtn + delBtn + '</div>'
                    ]).node();

                    if (editingRowIndex === idx) {
                        $(rowNode).addClass('table-primary');
                    }
                });
                dt.draw();
                $('#rangeCount').text(rangeGridList.length);
                $('#hfRangeItemsJson').val(JSON.stringify(rangeGridList));
            }

            // Add or Update Row in Grid
            $('#btnAddGridRow').on('click', function () {
                var ageFrom = parseFloat($('#gridAgeFrom').val());
                var ageTo = parseFloat($('#gridAgeTo').val());
                var ageUnit = $('#gridAgeUnit').val();
                var gender = $('#gridGender').val();
                var trimester = $('#gridTrimester').val();
                var lowValStr = $('#gridLowValue').val();
                var highValStr = $('#gridHighValue').val();
                var tier = $('#gridTier').val();
                var lowThreshStr = $('#gridLowThreshold').val();
                var highThreshStr = $('#gridHighThreshold').val();
                var remarks = $('#gridRemarks').val();
                // SQLScripts/2616: an Impression range has its own text on each age / gender bracket
                var impression = ($('#gridImpression').val() || '').trim();
                if ($('#ddlRangeType').val() === '3' && !impression) {
                    alert('Enter the impression for this bracket.');
                    $('#gridImpression').focus();
                    return;
                }

                if (isNaN(ageFrom) || ageFrom < 0) {
                    alert('Please enter a valid non-negative Age From.');
                    $('#gridAgeFrom').focus();
                    return;
                }

                if (isNaN(ageTo) || ageTo < 0) {
                    alert('Please enter a valid non-negative Age To.');
                    $('#gridAgeTo').focus();
                    return;
                }

                if (ageFrom > ageTo) {
                    alert('Age To must be greater than or equal to Age From.');
                    $('#gridAgeTo').focus();
                    return;
                }

                var lowVal = lowValStr !== '' ? parseFloat(lowValStr) : null;
                var highVal = highValStr !== '' ? parseFloat(highValStr) : null;

                if (lowVal !== null && highVal !== null && lowVal > highVal) {
                    alert('High Value must be greater than or equal to Low Value.');
                    $('#gridHighValue').focus();
                    return;
                }

                var lowThresh = lowThreshStr !== '' ? parseFloat(lowThreshStr) : null;
                var highThresh = highThreshStr !== '' ? parseFloat(highThreshStr) : null;

                if (lowThresh !== null && highThresh !== null && lowThresh > highThresh) {
                    alert('High Threshold must be greater than or equal to Low Threshold.');
                    $('#gridHighThreshold').focus();
                    return;
                }

                var rowItem = {
                    Age_From: ageFrom,
                    Age_To: ageTo,
                    Age_Unit: ageUnit,
                    Gender: gender,
                    Pregnancy_Trimester: trimester,
                    Low_Value: lowVal,
                    High_Value: highVal,
                    Tier: tier || null,
                    Low_Threshold: lowThresh,
                    High_Threshold: highThresh,
                    Special_Remarks: remarks,
                    Impression_Text: $('#ddlRangeType').val() === '3' ? impression : null
                };

                if (editingRowIndex >= 0 && editingRowIndex < rangeGridList.length) {
                    rangeGridList[editingRowIndex] = rowItem;
                } else {
                    rangeGridList.push(rowItem);
                }

                resetGridEntryForm();
                renderGridTable();
                $('#gridAgeFrom').focus();
            });

            // Edit Row from Grid
            $('#dtRanges').on('click', '.btn-edit-row', function () {
                var idx = parseInt($(this).data('index'));
                if (!isNaN(idx) && idx >= 0 && idx < rangeGridList.length) {
                    editingRowIndex = idx;
                    var item = rangeGridList[idx];

                    $('#gridAgeFrom').val(item.Age_From);
                    $('#gridAgeTo').val(item.Age_To);
                    $('#gridAgeUnit').val(item.Age_Unit);
                    $('#gridGender').val(item.Gender);
                    $('#gridTrimester').val(item.Pregnancy_Trimester || 'Not Applicable');
                    $('#gridLowValue').val(item.Low_Value !== null && item.Low_Value !== undefined ? item.Low_Value : '');
                    $('#gridHighValue').val(item.High_Value !== null && item.High_Value !== undefined ? item.High_Value : '');
                    $('#gridTier').val(item.Tier || '');
                    $('#gridLowThreshold').val(item.Low_Threshold !== null && item.Low_Threshold !== undefined ? item.Low_Threshold : '');
                    $('#gridHighThreshold').val(item.High_Threshold !== null && item.High_Threshold !== undefined ? item.High_Threshold : '');
                    $('#gridRemarks').val(item.Special_Remarks || '');
                    $('#gridImpression').val(item.Impression_Text || '');

                    $('#gridCardTitle').html('<i class="bi bi-pencil-square me-1 text-primary"></i>Edit Age & Gender Bracket Row');
                    $('#editingRowNum').text(idx + 1);
                    $('#editRowBadge').removeClass('d-none');
                    $('#btnAddGridRow').html('<i class="bi bi-check-lg me-1"></i> Update Row').removeClass('btn-success').addClass('btn-primary');
                    $('#btnCancelEditRow').removeClass('d-none');

                    $('#dtRanges tbody tr').removeClass('table-primary');
                    $('#dtRanges tbody tr').eq(idx).addClass('table-primary');

                    $('html, body').animate({
                        scrollTop: $('.grid-entry-card').offset().top - 80
                    }, 200);

                    $('#gridAgeFrom').focus();
                }
            });

            // Cancel Edit
            $('#btnCancelEditRow').on('click', function () {
                resetGridEntryForm();
                renderGridTable();
            });

            // Delete Row from Grid
            $('#dtRanges').on('click', '.btn-delete-row', function () {
                var idx = parseInt($(this).data('index'));
                if (!isNaN(idx) && idx >= 0 && idx < rangeGridList.length) {
                    if (editingRowIndex === idx) {
                        resetGridEntryForm();
                    } else if (editingRowIndex > idx) {
                        editingRowIndex--;
                    }
                    rangeGridList.splice(idx, 1);
                    renderGridTable();
                }
            });

            // Clear All Rows
            $('#btnClearGrid').on('click', function () {
                if (rangeGridList.length > 0 && confirm('Are you sure you want to clear all added range brackets?')) {
                    rangeGridList = [];
                    renderGridTable();
                }
            });

            // Form Submit Validation
            $('#refRangeForm').on('submit', function (e) {
                var testId = $('#ddlTestId').val();
                if (!testId) {
                    alert('Please select an Investigation Test.');
                    $('#ddlTestId').focus();
                    e.preventDefault();
                    return false;
                }

                var unitId = $('#ddlUnitId').val();
                if (!unitId && $('#ddlRangeType').val() === '1') {   // a unit is needed only for a quantitative range (2616)
                    alert('Please select a Unit.');
                    $('#ddlUnitId').focus();
                    e.preventDefault();
                    return false;
                }

                var effFrom = $('#txtEffectiveFrom').val();
                var effTo = $('#txtEffectiveTo').val();
                if (effFrom && effTo && effFrom > effTo) {
                    alert('Effective From date cannot be after Effective To date.');
                    $('#txtEffectiveTo').focus();
                    e.preventDefault();
                    return false;
                }

                var isCommon = $('#chkCommonForAll').is(':checked');
                if (isCommon) {
                    var sAgeFrom = parseFloat($('#txtSingleAgeFrom').val());
                    var sAgeTo = parseFloat($('#txtSingleAgeTo').val());
                    if (!isNaN(sAgeFrom) && !isNaN(sAgeTo) && sAgeFrom > sAgeTo) {
                        alert('Age From must be less than or equal to Age To.');
                        $('#txtSingleAgeTo').focus();
                        e.preventDefault();
                        return false;
                    }

                    var sLow = parseFloat($('#txtSingleLowValue').val());
                    var sHigh = parseFloat($('#txtSingleHighValue').val());
                    if (!isNaN(sLow) && !isNaN(sHigh) && sLow > sHigh) {
                        alert('Low Value must be less than or equal to High Value.');
                        $('#txtSingleHighValue').focus();
                        e.preventDefault();
                        return false;
                    }

                    var sLowThresh = parseFloat($('#txtSingleLowThreshold').val());
                    var sHighThresh = parseFloat($('#txtSingleHighThreshold').val());
                    if (!isNaN(sLowThresh) && !isNaN(sHighThresh) && sLowThresh > sHighThresh) {
                        alert('Low Threshold must be less than or equal to High Threshold.');
                        $('#txtSingleHighThreshold').focus();
                        e.preventDefault();
                        return false;
                    }
                } else {
                    // Check if table has at least one row
                    if (rangeGridList.length === 0) {
                        alert('Please add at least one reference range bracket to the table before saving.');
                        $('#btnAddGridRow').focus();
                        e.preventDefault();
                        return false;
                    }

                    $('#hfRangeItemsJson').val(JSON.stringify(rangeGridList));
                }

                $('#btnSubmit').prop('disabled', true).html('<span class="spinner-border spinner-border-sm me-1" role="status" aria-hidden="true"></span> Saving...');
                return true;
            });
        });
    
