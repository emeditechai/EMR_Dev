/* LAB bill (LabOrderBooking/PrintBill, LAB Bill Print Page Size) and OPD bill (OPD/PrintBill, OPD Bill Print Page Size, 2584) = A5 Landscape or A4 Half Page
   (SQLScripts/2581): a half sheet, 210 mm wide, the bill at true size (css/print-half-page.css). This lays the bill out on
   half sheets: every sheet starts with a copy of the head part (header, bill title, patient details) and takes as many rows
   of the bill as fit; a table is split between rows, its column header repeated on the next sheet. Each sheet ends with
   "Page x of y". A4 Half Page: A4 portrait paper with only its top half printed. Runs at once (before the print dialog and
   before headless Chrome writes the PDF sent by WhatsApp / e-mail) and before print-fit.js applies the screen zoom. */
(function () {
    'use strict';
    var me = document.currentScript;
    var wrap = document.querySelector('body.half .page-wrap');
    if (!wrap) return;
    var head = wrap.querySelector('.a4h-head');
    var bodyPart = wrap.querySelector('.a4h-body');
    if (!head || !bodyPart) return;

    // printable height of one sheet (data-sheet-mm: A5 landscape 132 mm, A4 half page 132.5 mm) less 3.5 mm of safety for
    // late web fonts and rounding; measured as the browser draws it (px, as getBoundingClientRect measures the sheets)
    var sheetMm = parseFloat((me && me.getAttribute('data-sheet-mm')) || '132') - 3.5;
    var probe = document.createElement('div');
    probe.style.cssText = 'position:absolute;left:-9999px;top:0;width:1px;height:' + sheetMm + 'mm;visibility:hidden';
    document.body.appendChild(probe);
    var limit = probe.getBoundingClientRect().height;
    probe.remove();
    if (!(limit > 0)) return;

    var units = Array.prototype.slice.call(bodyPart.childNodes);
    bodyPart.remove();
    head.remove();

    var sheets = [], inner = null, cur = [], path = [], placedHere = false;

    function isBlank(n) { return n.nodeType === 3 && !n.textContent.trim(); }
    function fits() { return inner.getBoundingClientRect().height <= limit; }

    // a container split over two sheets: an empty copy of it (a table keeps its column header)
    function shell(el) {
        var s = el.cloneNode(false);
        s.setAttribute('data-a4h-shell', '1');
        if (el.tagName === 'TABLE' && el.tHead) {
            var th = el.tHead.cloneNode(true);
            th.setAttribute('data-a4h-thead', '1');
            s.appendChild(th);
        }
        return s;
    }

    function newSheet() {
        var sheet = document.createElement('div');
        sheet.className = 'a4h-sheet';
        inner = document.createElement('div');
        inner.className = 'a4h-inner';
        inner.appendChild(sheets.length ? head.cloneNode(true) : head);
        var content = document.createElement('div');
        content.className = 'a4h-content';
        inner.appendChild(content);
        var no = document.createElement('div');
        no.className = 'a4h-pageno';
        no.innerHTML = '<span>&nbsp;</span><span>Page 0 of 0</span>';   // the real text is set at the end (same height)
        inner.appendChild(no);
        sheet.appendChild(inner);
        wrap.appendChild(sheet);
        sheets.push(sheet);
        placedHere = false;
        cur = [content];
        for (var i = 0; i < path.length; i++) {           // the containers being split go on in the new sheet
            var s = shell(path[i]);
            cur[cur.length - 1].appendChild(s);
            cur.push(s);
        }
    }

    function splittable(el) {
        if (el.nodeType !== 1) return false;
        if (/^(TR|THEAD|TFOOT|IMG|SVG|CANVAS|P|SPAN|STRONG|B)$/i.test(el.tagName)) return false;
        if (el.classList.contains('ptpl-band') || el.classList.contains('a4h-keep')) return false;
        return el.children.length > 1;
    }

    function children(el) {
        return Array.prototype.slice.call(el.childNodes).filter(function (k) { return !(el.tagName === 'TABLE' && k === el.tHead); });
    }

    function place(node) {
        var d = path.length;
        cur[d].appendChild(node);
        if (isBlank(node)) return;
        if (fits()) { placedHere = true; return; }
        cur[d].removeChild(node);
        if (splittable(node)) {
            var s = shell(node);
            cur[d].appendChild(s);
            path.push(node);
            cur.push(s);
            children(node).forEach(place);
            path.pop();
            cur.pop();
            return;
        }
        if (placedHere) newSheet();
        cur[path.length].appendChild(node);                // alone on a sheet and still too tall: it is printed as it is
        placedHere = true;
    }

    newSheet();
    units.forEach(place);

    // split containers left empty on a sheet (only their copied column header) are removed
    Array.prototype.slice.call(wrap.querySelectorAll('[data-a4h-shell]')).reverse().forEach(function (s) {
        var meaningful = Array.prototype.some.call(s.childNodes, function (c) {
            return !isBlank(c) && !(c.nodeType === 1 && c.hasAttribute('data-a4h-thead'));
        });
        if (!meaningful) s.remove();
    });

    var printed = (me && me.getAttribute('data-printed')) || '';
    var bill = (me && me.getAttribute('data-bill')) || '';
    sheets.forEach(function (sheet, i) {
        var no = sheet.querySelector('.a4h-pageno');
        no.innerHTML = '';
        var a = document.createElement('span');
        a.textContent = (printed ? 'Printed ' + printed : '') + (bill ? '  ·  Bill ' + bill : '');
        var b = document.createElement('span');
        b.textContent = 'Page ' + (i + 1) + ' of ' + sheets.length;
        no.appendChild(a);
        no.appendChild(b);
        // a Print Template footer's "Page x of y" block (Utility > Print Templates) on this sheet: its real page, and the
        // sheet's own page number is not repeated beside it
        var tpl = sheet.querySelectorAll('.ptpl-pageno');
        Array.prototype.forEach.call(tpl, function (p) {
            p.textContent = (p.getAttribute('data-label') || 'Page') + ' ' + (i + 1) + ' of ' + sheets.length;
        });
        if (tpl.length) b.textContent = '';
    });
})();
