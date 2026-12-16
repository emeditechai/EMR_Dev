/*
 * Word-style HTML editor (Jodit 4, wwwroot/lib/jodit, MIT) for report templates.
 * Font, size, colours, bold / italic / underline / strike, sub / superscript, paragraph styles, alignment, line height,
 * bullets and numbering, indent, tables (draw the size on a grid; add / delete rows and columns, merge, split, borders),
 * horizontal line, link, picture, special characters, paste from Word, find, undo / redo, print, full screen, source.
 * Formatting is saved as inline styles, so the saved HTML prints the same without the editor's CSS.
 *
 * Use:  var ed = EmrWordEditor.create(divElement, { placeholder: '...', height: 260, onFocus: fn });
 *       ed.value = html;  html = EmrWordEditor.getHtml(ed);  EmrWordEditor.insertText(ed, '{{TAG}}');  ed.destruct();
 */
(function (window) {
    if (!window.Jodit || window.EmrWordEditor) return;

    var FONTS = {
        'Arial,Helvetica,sans-serif': 'Arial',
        'Calibri,Carlito,sans-serif': 'Calibri',
        'Cambria,Georgia,serif': 'Cambria',
        'Georgia,serif': 'Georgia',
        "'Segoe UI',Tahoma,sans-serif": 'Segoe UI',
        'Tahoma,Geneva,sans-serif': 'Tahoma',
        "'Times New Roman',Times,serif": 'Times New Roman',
        'Verdana,Geneva,sans-serif': 'Verdana',
        "'Courier New',Courier,monospace": 'Courier New'
    };

    // a locked editor shows the content only
    var st = document.createElement('style');
    st.textContent = '.jodit-container.emr-editor-locked .jodit-toolbar__box{display:none}.jodit-container.emr-editor-locked .jodit-wysiwyg{background:#f8fafc}';
    document.head.appendChild(st);

    var BUTTONS = [
        'undo', 'redo', '|',
        'font', 'fontsize', 'paragraph', '|',
        'bold', 'italic', 'underline', 'strikethrough', 'superscript', 'subscript', '|',
        'brush', 'eraser', 'copyformat', '|',
        'ul', 'ol', 'outdent', 'indent', 'align', 'lineHeight', '|',
        'table', 'hr', 'link', 'image', 'symbols', '|',
        'cut', 'copy', 'paste', 'selectall', 'find', '|',
        'print', 'preview', 'fullsize', 'source'
    ];

    function isEmpty(html) {
        var t = (html || '').replace(/<br\s*\/?>/gi, '').replace(/&nbsp;/g, ' ');
        if (/<(img|table|hr)\b/i.test(t)) return false;
        return t.replace(/<[^>]+>/g, '').trim() === '';
    }

    window.EmrWordEditor = {
        create: function (container, opts) {
            opts = opts || {};
            // the editor is built on a textarea inside the container, so the container keeps its class and data-*
            var ta = document.createElement('textarea');
            container.innerHTML = '';
            container.appendChild(ta);
            var ed = window.Jodit.make(ta, {
                placeholder: opts.placeholder || '',
                minHeight: opts.height || 260,
                maxHeight: opts.maxHeight || undefined,
                popupRoot: opts.popupRoot || undefined,
                height: 'auto',
                toolbarAdaptive: false,
                toolbarSticky: true,
                toolbarButtonSize: 'small',
                buttons: BUTTONS,
                controls: { font: { list: window.Jodit.atom(FONTS) } },
                defaultFontSizePoints: 'pt',
                showCharsCounter: false,
                showWordsCounter: false,
                showXPathInStatusbar: false,
                askBeforePasteHTML: false,
                askBeforePasteFromWord: false,
                defaultActionOnPaste: 'insert_clear_html',
                uploader: { insertImageAsBase64URI: true },
                enter: 'p',
                language: 'en',
                table: { selectionCellStyle: 'border: 1px double #1e88e5 !important;' },
                createAttributes: {
                    table: { style: 'border-collapse:collapse;width:100%;' },
                    td: { style: 'border:1px solid #999;padding:4px 6px;vertical-align:top;' },
                    th: { style: 'border:1px solid #999;padding:4px 6px;font-weight:bold;' }
                }
            });
            if (opts.onFocus) ed.events.on('focus', opts.onFocus);
            // remember where the cursor was, so a Quick Insert button (outside the editor) inserts there, not at the start
            var keep = function () {
                try { var sel = ed.ew.getSelection(); if (sel && sel.rangeCount && ed.editor.contains(sel.getRangeAt(0).startContainer)) ed.__emrRange = sel.getRangeAt(0).cloneRange(); } catch (e) { }
            };
            ed.events.on('keyup mouseup change blur', keep);
            if (opts.onChange) {
                // user edits only: setHtml() below sets the value without calling it
                ed.events.on('change', function () { if (!ed.__emrSilent) opts.onChange(ed); });
            }
            return ed;
        },
        /** Content saved by the old Quill editor uses classes (ql-align-*, ql-size-*, ql-font-*, ql-indent-*): turn them into inline styles. */
        normalize: function (html) {
            if (!html || html.indexOf('ql-') < 0) return html || '';
            var box = document.createElement('div');
            box.innerHTML = html;
            var sizes = { small: '10px', large: '18px', huge: '28px' }, fonts = { serif: 'Georgia,serif', monospace: "'Courier New',monospace", 'sans-serif': 'Arial,sans-serif' };
            box.querySelectorAll('[class*="ql-"]').forEach(function (el) {
                Array.prototype.slice.call(el.classList).forEach(function (c) {
                    var m;
                    if ((m = /^ql-align-(\w+)$/.exec(c))) el.style.textAlign = m[1];
                    else if ((m = /^ql-size-(\w+)$/.exec(c)) && sizes[m[1]]) el.style.fontSize = sizes[m[1]];
                    else if ((m = /^ql-font-([\w-]+)$/.exec(c)) && fonts[m[1]]) el.style.fontFamily = fonts[m[1]];
                    else if ((m = /^ql-indent-(\d+)$/.exec(c))) el.style.paddingLeft = (Number(m[1]) * 3) + 'em';
                    else if ((m = /^ql-direction-(\w+)$/.exec(c))) el.style.direction = m[1];
                    else return;
                    el.classList.remove(c);
                });
                if (!el.className) el.removeAttribute('class');
            });
            return box.innerHTML;
        },
        /** Sets the content without firing onChange. */
        setHtml: function (ed, html) {
            if (!ed) return;
            ed.__emrSilent = true;
            try { ed.value = html || ''; } finally { ed.__emrSilent = false; }
        },
        /** Plain text of the content (to test whether anything is written). */
        text: function (ed) {
            if (!ed) return '';
            var d = document.createElement('div');
            d.innerHTML = ed.value || '';
            return (d.textContent || '').replace(/\u00a0/g, ' ').trim();
        },
        /** Read-only (locked report): toolbar hidden, no editing. */
        setLocked: function (ed, locked) {
            if (!ed) return;
            ed.setReadOnly(!!locked);
            ed.container.classList.toggle('emr-editor-locked', !!locked);
        },
        getHtml: function (ed) {
            var html = ed ? ed.value : '';
            return isEmpty(html) ? '' : html;
        },
        insertText: function (ed, text) {
            if (!ed) return;
            var r = ed.__emrRange;
            ed.s.focus();
            if (r && ed.editor.contains(r.startContainer)) { try { ed.s.selectRange(r); } catch (e) { } }   // back to the saved cursor
            ed.s.insertHTML(window.Jodit.modules.Helpers.htmlspecialchars(text));
            try { var sel = ed.ew.getSelection(); if (sel && sel.rangeCount) ed.__emrRange = sel.getRangeAt(0).cloneRange(); } catch (e) { }
        }
    };
    // a Quick Insert button must not take the focus (and the cursor) away from the editor
    document.addEventListener('mousedown', function (e) { if (e.target.closest && e.target.closest('.quick-insert-panel [data-insert]')) e.preventDefault(); }, true);
})(window);
