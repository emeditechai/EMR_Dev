$(function () {
    $('.select2-single').each(function () {
        $(this).select2({ theme: 'bootstrap-5', width: '100%', placeholder: $(this).data('placeholder') || '-- Select --', allowClear: true });
    });
});
