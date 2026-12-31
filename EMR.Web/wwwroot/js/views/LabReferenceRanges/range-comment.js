/* Comment of the test (SQLScripts/2725) on Create and Edit Reference Range: popup with the Word-style editor of the
   Descriptive Test Template (emr-word-editor.js). OK puts the HTML into #hfCommentHtml; the page's Save stores it. */
(function () {
    var MAX = 3000000;   // same limit as the view model
    var field = document.getElementById('hfCommentHtml'), modalEl = document.getElementById('modalRangeComment');
    if (!field || !modalEl) return;
    document.body.appendChild(modalEl);   // out of the page form: the editor's link / picture popups have forms of their own

    var modal = new bootstrap.Modal(modalEl), editor = null;
    var preview = document.getElementById('commentPreview'), btn = document.getElementById('btnComment'),
        btnRemove = document.getElementById('btnCommentRemove');
    // OK / Remove only change the page: say so in place until the reference range is saved
    var saved = field.value, unsaved = document.getElementById('commentUnsaved'), submitting = false;

    // plain text only, read from an inert document: nothing of the saved HTML runs on the page
    function plainText(html) {
        var doc = new DOMParser().parseFromString((html || '').replace(/<\/(p|div|li|tr|h[1-6])>|<br\s*\/?>/gi, '$& ').replace(/<\/t[dh]>/gi, '$& '), 'text/html');
        return (doc.body.textContent || '').replace(/\s+/g, ' ').trim();
    }

    function showState() {
        var html = field.value, has = !!html, text = has ? plainText(html) : '';
        preview.textContent = has ? (text ? (text.length > 220 ? text.slice(0, 220) + '…' : text) : '(picture or table only)') : '';
        preview.style.display = has ? '' : 'none';
        btnRemove.style.display = has ? '' : 'none';
        if (unsaved) unsaved.style.display = field.value !== saved ? '' : 'none';
        btn.querySelector('span').textContent = has ? 'Edit Comment' : 'Add Comment';
    }

    btn.addEventListener('click', function () {
        var ddl = document.getElementById('ddlTestId'), opt = ddl && ddl.value ? ddl.options[ddl.selectedIndex] : null;
        document.getElementById('commentTestName').textContent = opt ? ' - ' + opt.text.trim() : '';
        modal.show();
    });

    modalEl.addEventListener('shown.bs.modal', function () {
        if (!editor) {
            editor = EmrWordEditor.create(document.getElementById('rangeCommentEditor'), {
                placeholder: 'Enter the comment for this test...', height: 320, maxHeight: 520, popupRoot: modalEl
            });
        }
        EmrWordEditor.setHtml(editor, field.value);   // always the current comment, so Cancel leaves nothing behind
        editor.s.focus();
    });

    document.getElementById('btnCommentApply').addEventListener('click', function () {
        if (!editor) return;
        var html = EmrWordEditor.getHtml(editor);
        if (html.length > MAX) { alert('The comment is too large. Use smaller or fewer pictures.'); return; }
        field.value = html;
        showState();
        modal.hide();
    });

    btnRemove.addEventListener('click', function () {
        if (!confirm('Remove the comment of this test?')) return;
        field.value = '';
        showState();
    });

    // on window: after the form's own checks, so a stopped save still counts as unsaved
    window.addEventListener('submit', function (e) { submitting = e.target === field.form && !e.defaultPrevented; });
    window.addEventListener('beforeunload', function (e) {
        if (submitting || field.value === saved) return;
        e.preventDefault();
        e.returnValue = '';
    });

    showState();
})();
