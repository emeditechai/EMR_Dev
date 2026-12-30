/* Utility > Print Templates designer (Views/PrintTemplates/Designer.cshtml), Bill templates: the Patient Information
   section (EMR.Common/PrintPatientInfo) designed on the page as a grid of places - N places a row, a place = a label
   and its value, a detail one or more places wide, an empty place a gap.
     on the page: drag a detail onto another place (onto a detail = the two swap; onto a gap = it moves there); drag a
       "Not printed" detail from the right onto a place; ✕ on a label removes it; click a place to select it, then
       arrows move it (← → ↑ ↓), Delete removes it
     on the right: the selected place (label, bold, leave out when empty, width, move, remove, row tools) or the section
       (heading, places a row, text size, close the gaps, printed / not printed details)
   Paths: "p" = the section, "p.r1.c2" = row 2, place 3. layout.patientInfo null = the bills print their own grid. */
(function () {
    'use strict';
    var ctx = null;   // { get, change, esc, fields, canManage, select, selected }

    function pi() { return ctx.get().patientInfo; }
    function field(key) { return ctx.fields.find(function (f) { return f.key === key; }); }
    function item(p, key) { return p.items.find(function (x) { return x.key === key; }); }
    function docs(f) { return f.docs === 'LAB OPD' ? 'LAB · OPD' : f.docs === 'RX' ? 'prescription' : f.docs === 'REPORT' ? 'lab report' : f.docs + ' only'; }
    function autoPairs() { var t = document.querySelector('#pdCanvas .ptpl-pinfo'); return +(t && t.dataset.autoPairs) || 3; }
    function pairsOf(p) { return p.pairsPerRow || autoPairs(); }
    function empty() { return { key: null, span: 1 }; }

    function chunk(keys, n) {
        var rows = [];
        for (var i = 0; i < keys.length; i += n) {
            var cells = keys.slice(i, i + n).map(function (k) { return { key: k, span: 1 }; });
            while (cells.length < n) cells.push(empty());
            rows.push({ cells: cells });
        }
        return rows;
    }
    function defaults() {
        if (ctx.start) return JSON.parse(JSON.stringify(ctx.start));   // the lab report's own grid (PrintPatientInfo.Default)
        return { doc: ctx.doc || null, items: ctx.fields.map(function (f) { return { key: f.key, show: f.shownByDefault, bold: f.bold, hideWhenEmpty: f.hideWhenEmpty }; }), pairsPerRow: ctx.doc === 'REPORT' ? 3 : 0, size: 0, closeGaps: true };
    }
    // the grid as designed (made from the printed details in order the first time a place is changed)
    function grid(p) { return p.rows || chunk(p.items.filter(function (x) { return x.show && field(x.key); }).map(function (x) { return x.key; }), pairsOf(p)); }
    function ensureRows(p) { if (!p.rows) { p.pairsPerRow = pairsOf(p); p.rows = grid(p); } return p.rows; }
    function sync(p) {   // printed = placed
        var placed = {};
        (p.rows || []).forEach(function (r) { r.cells.forEach(function (c) { if (c.key) placed[c.key] = true; }); });
        if (p.rows) p.items.forEach(function (x) { x.show = !!placed[x.key]; });
    }
    function find(p, key) {
        var rows = grid(p);
        for (var r = 0; r < rows.length; r++) for (var c = 0; c < rows[r].cells.length; c++) if (rows[r].cells[c].key === key) return { r: r, c: c };
        return null;
    }
    function cellAt(p, r, c) { var rows = grid(p); return rows[r] && rows[r].cells[c]; }
    function parsePath(path) { var m = /^p\.r(\d+)\.c(\d+)$/.exec(path || ''); return m ? { r: +m[1], c: +m[2] } : null; }

    // ── grid operations (inside ctx.change) ──
    function firstGapAfter(rows, r, c) {
        for (var i = r; i < rows.length; i++) for (var j = (i === r ? c + 1 : 0); j < rows[i].cells.length; j++) if (!rows[i].cells[j].key) return { r: i, c: j };
        return null;
    }
    function put(p, key, r, c) {      // key placed at (r, c); a detail already there moves to the next gap (else a new row)
        var rows = ensureRows(p), cell = rows[r] && rows[r].cells[c]; if (!cell) return;
        var was = find(p, key); if (was) rows[was.r].cells[was.c].key = null;
        var bumped = cell.key; cell.key = key;
        if (bumped) {
            var g = firstGapAfter(rows, r, c);
            if (g) rows[g.r].cells[g.c].key = bumped;
            else { var nr = chunk([bumped], p.pairsPerRow)[0]; rows.push(nr); }
        }
        sync(p);
    }
    function swap(p, a, b) {
        var rows = ensureRows(p), x = rows[a.r] && rows[a.r].cells[a.c], y = rows[b.r] && rows[b.r].cells[b.c];
        if (!x || !y) return;
        var k = x.key; x.key = y.key; y.key = k; sync(p);
    }
    function addKey(p, key) {
        var rows = ensureRows(p);
        var g = firstGapAfter(rows, 0, -1);
        if (g) rows[g.r].cells[g.c].key = key; else rows.push(chunk([key], p.pairsPerRow)[0]);
        sync(p);
    }
    function removeKey(p, key) {
        var rows = ensureRows(p);
        rows.forEach(function (r) { r.cells.forEach(function (c) { if (c.key === key) c.key = null; }); });
        sync(p);
    }
    function maxSpan(p, r, c) {       // its own width + the gaps right after it
        var cells = grid(p)[r].cells, n = cells[c].span || 1;
        for (var j = c + 1; j < cells.length && !cells[j].key; j++) n += cells[j].span || 1;
        return n;
    }
    function setSpan(p, r, c, span) {
        var cells = ensureRows(p)[r].cells, cell = cells[c], cur = cell.span || 1;
        span = Math.max(1, Math.min(span, maxSpan(p, r, c)));
        if (span > cur) {                 // takes the gaps after it
            var need = span - cur, j = c + 1;
            while (need > 0 && j < cells.length && !cells[j].key) {
                var s = cells[j].span || 1;
                if (s <= need) { need -= s; cells.splice(j, 1); } else { cells[j].span = s - need; need = 0; }
            }
        } else if (span < cur) {          // gives the rest back as gaps
            for (var i = 0; i < cur - span; i++) cells.splice(c + 1, 0, empty());
        }
        cell.span = span;
    }
    function setPairs(p, n) {         // the details keep their reading order in rows of the new width
        var keys = [];
        grid(p).forEach(function (r) { r.cells.forEach(function (c) { if (c.key) keys.push(c.key); }); });
        p.pairsPerRow = n; p.rows = chunk(keys, n); sync(p);
    }

    // ── the properties pane ──
    function opt(v, t, cur) { return '<option value="' + v + '"' + (String(v) === String(cur) ? ' selected' : '') + '>' + t + '</option>'; }
    function btn(act, text, title, cls, extra) { return '<button type="button" class="btn btn-sm ' + (cls || 'btn-outline-secondary') + '" data-pi-act="' + act + '"' + (extra || '') + ' title="' + (title || '') + '">' + text + '</button>'; }
    function notPrinted(p) {
        var esc = ctx.esc, hidden = p.items.filter(function (x) { return !x.show && field(x.key); });
        if (!hidden.length) return '';
        return '<div class="pi-sub">Not printed <span class="text-muted fw-normal text-lowercase">- drag one onto a place on the page, or + Add</span></div><div class="pi-list mb-2">' +
            hidden.map(function (x) {
                var f = field(x.key);
                return '<div class="pi-item off" draggable="true" data-pi-key="' + esc(x.key) + '"><span class="pi-grip">⋮⋮</span><span class="pi-name">' + esc(x.label || f.label) + '</span><span class="pi-docs">' + docs(f) + '</span>' +
                    '<button type="button" class="btn btn-outline-primary" data-pi-act="add" data-key="' + esc(x.key) + '" title="Print it (in the first gap)">+ Add</button></div>';
            }).join('') + '</div>';
    }

    // the wording of the panes for the template kind: bills, the prescription pad or the lab report
    function rep() { return ctx.doc === 'REPORT'; }
    function sectionPane(p) {
        var esc = ctx.esc, rows = grid(p), n = pairsOf(p);
        var placed = [];
        rows.forEach(function (r, ri) { r.cells.forEach(function (c, ci) { if (c.key) placed.push({ key: c.key, r: ri, c: ci }); }); });
        return '<label class="form-label">Heading <span class="text-muted fw-normal">(optional)</span></label>' +
            '<input type="text" class="form-control form-control-sm mb-2" data-pi="title" maxlength="80" placeholder="e.g. Patient Information" value="' + esc(p.title || '') + '">' +
            '<div class="row g-2 mb-2"><div class="col-6"><label class="form-label">Places a row</label><select class="form-select form-select-sm" data-pi="pairsPerRow">' +
            (p.rows ? '' : opt(0, 'Auto (A4 2, A5 3)', p.pairsPerRow || 0)) + [1, 2, 3, 4].map(function (v) { return opt(v, String(v), p.rows ? n : p.pairsPerRow); }).join('') + '</select></div>' +
            '<div class="col-6"><label class="form-label">Text size</label><select class="form-select form-select-sm" data-pi="size">' +
            opt(0, rep() ? "The report's own (7.5 pt)" : "The bill's own", p.size || 0) + [6.5, 7, 7.5, 8, 8.5, 9, 10].map(function (v) { return opt(v, v + ' pt', p.size); }).join('') + '</select></div></div>' +
            '<div class="form-check form-switch small mb-2"><input class="form-check-input" type="checkbox" id="piGaps" data-pi="closeGaps"' + (p.closeGaps !== false ? ' checked' : '') + '>' +
            '<label class="form-check-label" for="piGaps">' + (rep() ? 'Auto adjust: a detail left out when empty (Lab Serial No, Token, Sample Barcode) - the details after it move up to fill its place. Off = its place stays empty.'
                : 'Auto adjust: a detail a bill does not have (LAB only / OPD only, or left out when empty) - the details after it move up to fill its place. Off = its place stays empty.') + '</label></div>' +
            '<div class="pi-sub">Printed <span class="text-muted fw-normal text-lowercase">- click one to select it on the page</span></div><div class="pi-list mb-2">' +
            (placed.length ? placed.map(function (x) {
                var f = field(x.key), it = item(p, x.key);
                return '<div class="pi-item"><a href="#" class="pi-name" data-pi-act="pick" data-path="p.r' + x.r + '.c' + x.c + '">' + esc((it && it.label) || f.label) + '</a>' +
                    '<span class="pi-docs">row ' + (x.r + 1) + ' · ' + docs(f) + '</span>' +
                    '<button type="button" class="btn btn-outline-danger" data-pi-act="remove" data-key="' + esc(x.key) + '" title="Remove from the print">✕</button></div>';
            }).join('') : '<div class="small text-muted p-2">Nothing is printed - add details below.</div>') + '</div>' +
            notPrinted(p) +
            '<div class="d-flex flex-wrap gap-1">' + btn('addrow', '+ Row', 'Add an empty row at the end') + btn('all', 'Add all', 'Print every detail') +
            (rep() ? btn('reset', 'Start again', "The report's current details: patient | specimen | centre, three a row") + btn('classic', "Report's own boxes", 'The report prints its own Patient / Specimen / Centre boxes again', 'btn-outline-danger')
                   : btn('reset', 'Start again', "The bills' current details, in their order") + btn('classic', "Bills' own grid", 'The bills print their own grid again', 'btn-outline-danger')) + '</div>' +
            '<div class="small text-muted mt-2">On the page: drag a detail onto another place (onto a detail they swap), click a place to select it - arrows move it, Delete removes it.</div>';
    }

    function placePane(p, at) {
        var esc = ctx.esc, rows = grid(p), cell = rows[at.r] && rows[at.r].cells[at.c];
        if (!cell) return sectionPane(p);
        var where = '<div class="small text-muted mb-2">Row ' + (at.r + 1) + ' · place ' + (at.c + 1) + ' of ' + rows[at.r].cells.length + ' · <a href="#" data-pi-act="pick" data-path="p">section settings</a></div>';
        var h;
        if (cell.key) {
            var f = field(cell.key), it = item(p, cell.key) || {}, ms = maxSpan(p, at.r, at.c);
            h = '<div class="pd-pane-title">' + esc(it.label || f.label) + ' <span class="text-muted fw-normal text-lowercase">(' + docs(f) + ')</span></div>' + where +
                '<label class="form-label">Label <span class="text-muted fw-normal">(blank = ' + esc(f.label) + ')</span></label>' +
                '<input type="text" class="form-control form-control-sm mb-2" data-pi-item="label" data-key="' + esc(cell.key) + '" maxlength="60" value="' + esc(it.label || '') + '" placeholder="' + esc(f.label) + '">' +
                '<div class="form-check form-switch small mb-1"><input class="form-check-input" type="checkbox" id="piBold" data-pi-item="bold" data-key="' + esc(cell.key) + '"' + (it.bold ? ' checked' : '') + '><label class="form-check-label" for="piBold">Value in bold</label></div>' +
                '<div class="form-check form-switch small mb-2"><input class="form-check-input" type="checkbox" id="piEmpty" data-pi-item="hideWhenEmpty" data-key="' + esc(cell.key) + '"' + (it.hideWhenEmpty ? ' checked' : '') + '><label class="form-check-label" for="piEmpty">Leave it out when the ' + (rep() ? 'report' : 'bill') + ' has no value (else —)</label></div>' +
                (f.isDateTime ? '<label class="form-label">Show</label><select class="form-select form-select-sm mb-2" data-pi-item="dateTime" data-key="' + esc(cell.key) + '">' +
                    opt('', 'Date and time', it.dateTime || '') + opt('DATE', 'Date only', it.dateTime || '') + opt('TIME', 'Time only', it.dateTime || '') + '</select>' : '') +
                '<label class="form-label">Width <span class="text-muted fw-normal">(places; it takes the gaps after it)</span></label><select class="form-select form-select-sm mb-2" data-pi-span="1">' +
                Array.from({ length: ms }, function (_, i) { return opt(i + 1, (i + 1) + (i + 1 === rows[at.r].cells.reduce(function (a, c) { return a + (c.span || 1); }, 0) ? ' (whole row)' : ''), cell.span || 1); }).join('') + '</select>' +
                '<label class="form-label">Move <span class="text-muted fw-normal">(or drag it on the page; arrow keys)</span></label><div class="d-flex flex-wrap gap-1 mb-2">' +
                btn('mv-left', '←', 'Swap with the place on the left') + btn('mv-right', '→', 'Swap with the place on the right') + btn('mv-up', '↑', 'Swap with the place above') + btn('mv-down', '↓', 'Swap with the place below') +
                btn('remove', '✕ Remove', 'Remove from the print (Delete)', 'btn-outline-danger', ' data-key="' + esc(cell.key) + '"') + '</div>';
        } else {
            var hidden = p.items.filter(function (x) { return !x.show && field(x.key); });
            h = '<div class="pd-pane-title">Empty place</div>' + where +
                '<div class="small text-muted mb-2">Prints as a gap. Put a detail here - or drag one onto it on the page (a printed one moves here).</div>' +
                (hidden.length ? '<select class="form-select form-select-sm mb-2" data-pi-fill="1"><option value="">Put a detail here…</option>' +
                    hidden.map(function (x) { var f = field(x.key); return '<option value="' + esc(x.key) + '">' + esc(x.label || f.label) + ' (' + docs(f) + ')</option>'; }).join('') + '</select>'
                    : '<div class="small mb-2">Every detail is printed - drag one here to move it.</div>');
        }
        h += '<div class="pi-sub">Row ' + (at.r + 1) + '</div><div class="d-flex flex-wrap gap-1 mb-2">' +
            btn('row-above', '+ Row above', 'Insert an empty row above') + btn('row-below', '+ Row below', 'Insert an empty row below') +
            btn('row-up', 'Row ↑', 'Move this row up') + btn('row-down', 'Row ↓', 'Move this row down') +
            btn('row-del', '✕ Row', 'Delete this row (its details are no longer printed)', 'btn-outline-danger') + '</div>' + notPrinted(p);
        return h;
    }

    function props() {
        var p = pi(), el = document.getElementById('pdProps');
        var h = '<div class="pd-pane-title">Patient information</div>';
        if (!p) {
            h += (rep() ? '<div class="small text-muted mb-2">The details above the tests of the lab report. The report prints its own Patient / Specimen / Centre boxes now (as today).</div>'
                        : '<div class="small text-muted mb-2">The details under the bill title of the LAB and OPD bills. The bills print their own grid now (as today).</div>') +
                (ctx.canManage ? '<button type="button" class="btn btn-sm btn-primary w-100" data-pi-act="start"><i class="bi bi-ui-checks-grid me-1"></i>Design the patient information</button>' +
                    '<div class="small text-muted mt-1">Starts from the details the ' + (rep() ? 'report prints today (patient | specimen | centre, three a row)' : 'bills print today') + '; then place each one where you want it.</div>' : '');
            el.innerHTML = h; return;
        }
        var at = parsePath(ctx.selected());
        el.innerHTML = at ? placePane(p, at) : h + (rep() ? '<div class="small text-muted mb-2">Every lab report, its PDF by e-mail / WhatsApp and the patient app print this section in place of the three boxes. The centre labels follow the bill (Branch / Partner Code ...) unless you give your own.</div>'
            : '<div class="small text-muted mb-2">A bill prints the details it has (LAB only / OPD only are left out of the other).</div>') + sectionPane(p);
    }

    // ── events ──
    function act(a, data) {
        var at = parsePath(ctx.selected());
        if (a === 'pick') { ctx.select(data.path); ctx.change(function () { }); return; }
        ctx.change(function () {
            var l = ctx.get(), p = l.patientInfo;
            if (a === 'start' || a === 'reset') { l.patientInfo = defaults(); ctx.select('p'); return; }
            if (a === 'classic') { l.patientInfo = null; ctx.select('p'); return; }
            if (!p) return;
            if (a === 'all') { p.items.forEach(function (x) { if (!x.show && field(x.key)) addKey(p, x.key); }); return; }
            if (a === 'add') { addKey(p, data.key); var w = find(p, data.key); if (w) ctx.select('p.r' + w.r + '.c' + w.c); return; }
            if (a === 'remove') { removeKey(p, data.key); return; }
            if (a === 'addrow') { var rows = ensureRows(p); rows.push(chunk([], p.pairsPerRow)[0] || { cells: [] }); fill(p, rows.length - 1); return; }
            if (!at) return;
            var rows2 = ensureRows(p), r = at.r, c = at.c;
            if (a.indexOf('mv-') === 0) {
                var to = a === 'mv-left' ? { r: r, c: c - 1 } : a === 'mv-right' ? { r: r, c: c + 1 } : a === 'mv-up' ? { r: r - 1, c: c } : { r: r + 1, c: c };
                if (to.r < 0 || to.r >= rows2.length) return;
                to.c = Math.min(to.c, rows2[to.r].cells.length - 1); if (to.c < 0) return;
                swap(p, at, to); ctx.select('p.r' + to.r + '.c' + to.c); return;
            }
            if (a === 'row-above' || a === 'row-below') { var i = a === 'row-above' ? r : r + 1; rows2.splice(i, 0, { cells: [] }); fill(p, i); ctx.select('p.r' + i + '.c0'); return; }
            if (a === 'row-up' && r > 0) { var t = rows2[r - 1]; rows2[r - 1] = rows2[r]; rows2[r] = t; ctx.select('p.r' + (r - 1) + '.c' + c); return; }
            if (a === 'row-down' && r < rows2.length - 1) { var d = rows2[r + 1]; rows2[r + 1] = rows2[r]; rows2[r] = d; ctx.select('p.r' + (r + 1) + '.c' + c); return; }
            if (a === 'row-del') { rows2.splice(r, 1); sync(p); ctx.select('p'); return; }
        });
    }
    function fill(p, r) { var n = p.pairsPerRow, cells = p.rows[r].cells; while (cells.length < n) cells.push(empty()); }

    function onClick(e) {
        var b = e.target.closest('[data-pi-act]');
        if (!b || !ctx.canManage && b.dataset.piAct !== 'pick') return;
        e.preventDefault();
        act(b.dataset.piAct, { key: b.dataset.key, path: b.dataset.path });
    }
    function onChange(e) {
        var el = e.target, p = pi();
        if (!p || !ctx.canManage) return;
        if (el.dataset.pi) {
            var k = el.dataset.pi;
            ctx.change(function () {
                var q = pi();
                if (k === 'pairsPerRow') { if (q.rows || +el.value > 0) setPairs(q, +el.value || autoPairs()); else q.pairsPerRow = 0; ctx.select('p'); }
                else if (k === 'closeGaps') q.closeGaps = el.checked;
                else q[k] = k === 'title' ? el.value : +el.value;
            });
        } else if (el.dataset.piItem) {
            var key = el.dataset.key, prop = el.dataset.piItem, val = el.type === 'checkbox' ? el.checked : el.value.trim();
            ctx.change(function () { var it = item(pi(), key); if (it) it[prop] = prop === 'label' || prop === 'dateTime' ? (val || null) : val; });
        } else if (el.dataset.piSpan) {
            var at = parsePath(ctx.selected()); if (!at) return;
            ctx.change(function () { setSpan(pi(), at.r, at.c, +el.value); });
        } else if (el.dataset.piFill && el.value) {
            var at2 = parsePath(ctx.selected()); if (!at2) return;
            var k2 = el.value;
            ctx.change(function () { put(pi(), k2, at2.r, at2.c); });
        }
    }

    // drag and drop: a placed detail (cell:r.c) or a not printed one (key:k) onto a place of the page
    var dragSrc = null;
    function onDragStart(e) {
        var cell = e.target.closest && e.target.closest('[data-pi-cell]'), k = e.target.closest && e.target.closest('[data-pi-key]');
        if (!ctx.canManage || (!cell && !k)) return;
        dragSrc = cell ? 'cell:' + cell.getAttribute('data-pi-cell') : 'key:' + k.getAttribute('data-pi-key');
        e.dataTransfer.effectAllowed = 'move';
        try { e.dataTransfer.setData('text/plain', dragSrc); } catch (x) { /* some browsers */ }
    }
    function clearOver() { document.querySelectorAll('#pdCanvas .pi-over').forEach(function (x) { x.classList.remove('pi-over'); }); }
    function onDragOver(e) {
        if (!dragSrc) return;
        var t = e.target.closest && e.target.closest('[data-pi-cell]'); if (!t) return;
        e.preventDefault(); e.dataTransfer.dropEffect = 'move';
        clearOver();
        var rc = t.getAttribute('data-pi-cell');
        document.querySelectorAll('#pdCanvas [data-pi-cell="' + rc + '"]').forEach(function (x) { x.classList.add('pi-over'); });
    }
    function onDrop(e) {
        var t = e.target.closest && e.target.closest('[data-pi-cell]'), src = dragSrc; dragSrc = null; clearOver();
        if (!t || !src) return;
        e.preventDefault();
        var d = t.getAttribute('data-pi-cell').split('.'), dst = { r: +d[0], c: +d[1] };
        ctx.change(function () {
            var p = pi(); if (!p) return;
            if (src.indexOf('cell:') === 0) {
                var s = src.slice(5).split('.'), from = { r: +s[0], c: +s[1] };
                if (from.r === dst.r && from.c === dst.c) return;
                swap(p, from, dst);
            } else put(p, src.slice(4), dst.r, dst.c);
            ctx.select('p.r' + dst.r + '.c' + dst.c);
        });
    }

    // keys on a selected place: arrows move it, Delete removes it
    function key(e) {
        if (/INPUT|TEXTAREA|SELECT/.test(document.activeElement.tagName) || !ctx.canManage) return;
        var at = parsePath(ctx.selected()), p = pi(); if (!at || !p) return;
        var m = { ArrowLeft: 'mv-left', ArrowRight: 'mv-right', ArrowUp: 'mv-up', ArrowDown: 'mv-down' }[e.key];
        if (m) { e.preventDefault(); act(m, {}); return; }
        if (e.key === 'Delete' || e.key === 'Backspace') { var c = cellAt(p, at.r, at.c); if (c && c.key) { e.preventDefault(); act('remove', { key: c.key }); } return; }
        if (e.key === 'Escape') { e.preventDefault(); act('pick', { path: 'p' }); }
    }

    window.PdPatient = {
        init: function (c) {
            ctx = c;
            var pane = document.getElementById('pdProps'), canvas = document.getElementById('pdCanvas');
            pane.addEventListener('change', function (e) { if (e.target.closest('[data-pi], [data-pi-item], [data-pi-span], [data-pi-fill]')) onChange(e); });
            pane.addEventListener('click', onClick);
            // ✕ on a label on the page (before the canvas selects the place)
            canvas.addEventListener('click', function (e) {
                var x = e.target.closest('[data-pi-remove]');
                if (!x || !ctx.canManage) return;
                e.preventDefault(); e.stopPropagation();
                act('remove', { key: x.getAttribute('data-pi-remove') });
            }, true);
            [canvas, pane].forEach(function (el) { el.addEventListener('dragstart', onDragStart); });
            canvas.addEventListener('dragover', onDragOver);
            canvas.addEventListener('drop', onDrop);
            document.addEventListener('dragend', function () { dragSrc = null; clearOver(); });
        },
        props: props,
        key: key,
        owns: function (path) { return /^p(\.|$)/.test(path || ''); }
    };
})();
