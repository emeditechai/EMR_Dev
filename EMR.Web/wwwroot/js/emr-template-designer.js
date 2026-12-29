/* EMR template designer (Create, Copy, Edit): any field type - also Investigation and Medication lists - in any section, as
   often as needed. Every section has its own "Add field"; fields and sections can be dragged, moved, copied. What is missing
   is marked on the form when saving. Core (building the rows, input names): emr-templates-edit.js. */
$(function () {
    'use strict';
    const D = window.EmrTemplateDesigner, canvas = document.getElementById('sectionsContainer'), form = document.getElementById('templateForm');
    if (!D || !canvas || !form) return;
    const target = document.getElementById('etTarget');
    const esc = v => String(v ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
    const cards = () => [...canvas.querySelectorAll(':scope > .section-card')];
    const rowsOf = card => [...card.querySelectorAll('.fields-container > .field-row')];
    const nameOf = card => card.querySelector('.section-name-input').value.trim() || `Section ${cards().indexOf(card) + 1} (no name)`;

    // ── the toolbox's field types are the one list: the section palettes are built from it ───────────────────────────
    const tools = [...document.querySelectorAll('.toolbox-card .tool-item')];
    const groups = [];
    document.querySelectorAll('.toolbox-card .card-body > *').forEach(el => {
        if (el.classList.contains('text-uppercase')) groups.push({ name: el.textContent.trim(), items: [] });
        else if (el.classList.contains('tool-item') && groups.length)
            groups[groups.length - 1].items.push({ type: el.dataset.type, icon: el.querySelector('i').className, label: el.querySelector('.fw-semibold').textContent.trim() });
    });
    const paletteHtml = groups.map(g => `<div class="et-pal-group">${esc(g.name)}</div><div class="et-pal-items">${g.items.map(t =>
        `<button type="button" data-add-type="${t.type}"><i class="${t.icon} me-1"></i>${esc(t.label)}</button>`).join('')}</div>`).join('');

    // ── add, show where it went ──────────────────────────────────────────────────────────────────────────────────────
    function show(el, focusSel) {
        const r = el.getBoundingClientRect();
        if (r.top < 70 || r.bottom > window.innerHeight - 20) el.scrollIntoView({ block: 'center', behavior: 'smooth' });
        el.classList.remove('et-flash'); void el.offsetWidth; el.classList.add('et-flash');
        setTimeout(() => el.classList.remove('et-flash'), 1700);
        const f = focusSel && el.querySelector(focusSel);
        if (f) { f.focus({ preventScroll: true }); f.select?.(); }
    }
    function add(card, type, before) {
        expand(card, true);
        D.selectSection(card);
        const row = D.addField($(card), '', type, false, before)[0];
        clearErr(card.querySelector('.empty-fields-msg'));
        refresh();
        show(row, '.field-name-input');
        return row;
    }
    function newSection(after) {
        const card = D.addSection('', after ? $(after) : null)[0];
        refresh();
        show(card, '.section-name-input');
        return card;
    }
    const activeCard = () => (D.activeSection() || [])[0] || cards().at(-1) || newSection();

    document.getElementById('btnAddSection').addEventListener('click', () => newSection());
    tools.forEach(t => {
        t.setAttribute('role', 'button'); t.tabIndex = 0;
        t.addEventListener('click', () => add(activeCard(), t.dataset.type));
        t.addEventListener('keydown', e => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); add(activeCard(), t.dataset.type); } });
    });
    target?.addEventListener('change', () => { const c = cards()[target.value]; if (c) { D.selectSection(c); expand(c, true); show(c); } });
    canvas.addEventListener('focusin', e => {
        const c = e.target.closest('.section-card');
        if (c && !c.classList.contains('active-section')) D.selectSection(c);
    });
    document.addEventListener('et:section', () => syncTarget());

    function syncTarget() {
        if (!target) return;
        const list = cards();
        target.innerHTML = list.length ? list.map((c, i) => `<option value="${i}">${esc(nameOf(c))}</option>`).join('') : '<option value="">A new section</option>';
        const i = list.indexOf((D.activeSection() || [])[0]);
        if (i >= 0) target.value = String(i);
    }

    // ── controls of a section and of a field row ─────────────────────────────────────────────────────────────────────
    const btn = (act, icon, title) => `<button type="button" class="et-btn" data-et="${act}" title="${title}" aria-label="${title}"><i class="bi ${icon}"></i></button>`;
    function enhance() {
        cards().forEach(card => {
            const del = card.querySelector(':scope > .card-header .btn-remove-section');
            if (del && !card.querySelector('[data-et="sec-up"]')) {
                del.insertAdjacentHTML('beforebegin', `<span class="et-target-badge align-self-center">New fields go here</span>`
                    + btn('sec-up', 'bi-arrow-up', 'Move section up') + btn('sec-down', 'bi-arrow-down', 'Move section down')
                    + btn('sec-copy', 'bi-copy', 'Copy section') + btn('sec-fold', 'bi-chevron-up', 'Collapse or open section'));
                card.querySelector('.section-name-input').maxLength = 100;
                card.querySelector(':scope > .card-body').insertAdjacentHTML('beforeend',
                    `<div class="et-add"><button type="button" data-et="pal" aria-expanded="false"><i class="bi bi-plus-lg me-1"></i>Add field</button><div class="et-pal" hidden></div></div>`);
            }
            rowsOf(card).forEach(row => {
                const x = row.querySelector('.btn-remove-field');
                if (!x || row.querySelector('.et-menu')) return;
                row.querySelector('.field-name-input').maxLength = 100;
                x.insertAdjacentHTML('beforebegin', `<span class="dropdown et-menu d-inline-block">
                    <button type="button" class="et-btn" data-bs-toggle="dropdown" data-bs-popper-config='{"strategy":"fixed"}' aria-expanded="false" title="Move or copy field" aria-label="Move or copy field"><i class="bi bi-three-dots-vertical"></i></button>
                    <ul class="dropdown-menu dropdown-menu-end shadow small"></ul></span>`);
                x.parentElement.classList.add('et-row-end');
            });
        });
    }
    // the field menu is filled when it opens: the sections change
    canvas.addEventListener('show.bs.dropdown', e => {
        const m = e.target.closest('.et-menu'); if (!m) return;
        const row = m.closest('.field-row'), card = row.closest('.section-card'), rows = rowsOf(card), i = rows.indexOf(row);
        const it = (act, icon, text, off) => `<li><button type="button" class="dropdown-item" data-et="${act}" ${off ? 'disabled' : ''}><i class="bi ${icon} me-2"></i>${text}</button></li>`;
        m.querySelector('.dropdown-menu').innerHTML = it('up', 'bi-arrow-up', 'Move up', i === 0) + it('down', 'bi-arrow-down', 'Move down', i === rows.length - 1)
            + it('copy', 'bi-copy', 'Copy field')
            + (cards().length > 1 ? '<li><hr class="dropdown-divider"></li><li><h6 class="dropdown-header">Move to section</h6></li>'
                + cards().map((c, n) => c === card ? '' : `<li><button type="button" class="dropdown-item" data-et="to" data-to="${n}">${esc(nameOf(c))}</button></li>`).join('') : '');
    });

    function expand(card, open) {
        card.classList.toggle('et-collapsed', !open);
        const i = card.querySelector('[data-et="sec-fold"] i'); if (i) i.className = 'bi ' + (open ? 'bi-chevron-up' : 'bi-chevron-down');
    }
    function palette(card, open) {
        const b = card.querySelector('[data-et="pal"]'), p = card.querySelector('.et-pal'); if (!b) return;
        if (open && !p.innerHTML) p.innerHTML = paletteHtml;
        p.hidden = !open; b.setAttribute('aria-expanded', String(open));
    }
    function moved(el) { D.updateIndices(); refresh(); show(el); }

    canvas.addEventListener('click', e => {
        const t = e.target.closest('[data-add-type]');
        if (t) { const card = t.closest('.section-card'); palette(card, false); add(card, t.dataset.addType); return; }
        const b = e.target.closest('[data-et]'); if (!b) return;
        const card = b.closest('.section-card'), row = b.closest('.field-row');
        switch (b.dataset.et) {
            case 'pal': palette(card, card.querySelector('.et-pal').hidden); break;
            case 'sec-fold': expand(card, card.classList.contains('et-collapsed')); break;
            case 'sec-up': card.previousElementSibling?.before(card); moved(card); break;
            case 'sec-down': card.nextElementSibling?.after(card); moved(card); break;
            case 'sec-copy': copySection(card); break;
            case 'up': row.previousElementSibling?.before(row); moved(row); break;
            case 'down': row.nextElementSibling?.after(row); moved(row); break;
            case 'copy': { const c = copyRow(row, card, row.nextElementSibling); refresh(); show(c, '.field-name-input'); break; }
            case 'to': { const to = cards()[b.dataset.to]; expand(to, true); to.querySelector('.fields-container').append(row); D.selectSection(to); moved(row); break; }
        }
    });

    // ── copy: a new row (no field id - a new field) with the same settings ───────────────────────────────────────────
    function copyRow(src, card, before, keepName) {
        const $s = $(src), type = src.dataset.fieldType, name = src.querySelector('.field-name-input').value.trim();
        const $n = D.addField($(card), keepName ? name : (name ? name + ' (copy)' : '').slice(0, 100), type, !!src.querySelector('.field-required-checkbox')?.checked, before);
        const n = $n[0], opts = $s.find('.field-options-input').val() || '';
        if (type === 'Investigation' || type === 'Medication') {
            const wire = $x => $x.find('.btn-close, .item-remove-btn').on('click', function () { $(this).closest('.selected-item-tag').remove(); D.updateIndices(); });
            if (type === 'Medication') {
                ['med-freq-options-store', 'med-proc-options-store'].forEach(k => {
                    $n.find('.' + k).val($s.find('.' + k).val());
                    const $chips = $s.find(`[data-target="${k}"] .tag-chip`).clone(), $box = $n.find(`[data-target="${k}"] .tag-display`).empty().append($chips);
                    $chips.find('.btn-close').on('click', function () {
                        $(this).closest('.tag-chip').remove();
                        $n.find('.' + k).val($box.find('.tag-chip').map((_, c) => c.textContent.trim()).get().join(', '));
                        D.updateIndices();
                    });
                });
            }
            $s.find('.selected-item-tag').each(function () {
                const $c = $(this).clone();
                $(this).find('select, input').each((i, x) => $c.find('select, input').eq(i).val(x.value));
                wire($c);
                $n.find('.selected-items-container').append($c);
            });
        } else if (type === 'RichText') {
            const a = $s.find('.rich-text-editor').data('quill-instance'), b = $n.find('.rich-text-editor').data('quill-instance');
            if (a && b) b.setContents(a.getContents());
        } else {
            $n.find('.field-options-input').val(opts);
            if (type === 'Paint') $n.find('.paint-canvas')[0].getContext('2d').drawImage($s.find('.paint-canvas')[0], 0, 0, $n.find('.paint-canvas')[0].width, $n.find('.paint-canvas')[0].height);
            else if (type === 'ImageUpload' && opts) $n.find('.image-preview').attr('src', opts).removeClass('d-none');
            else if (type === 'FileUpload') $n.find('.selected-files-list').html($s.find('.selected-files-list').html());
        }
        D.updateIndices();
        // Voice and AI role: their controls are added to the new row a moment later (emr-template-ai.js)
        const voice = src.querySelector('.eta-voice-val')?.value === 'true', role = src.querySelector('.eta-role-select')?.value || '';
        setTimeout(() => {
            if (voice && n.querySelector('.eta-voice-val')?.value !== 'true') n.querySelector('.eta-voice')?.click();
            const sel = n.querySelector('.eta-role-select');
            if (sel && role) { sel.value = role; sel.dispatchEvent(new Event('change', { bubbles: true })); }
        }, 0);
        return n;
    }
    function copySection(card) {
        const name = card.querySelector('.section-name-input').value.trim();
        const c = D.addSection((name ? name + ' (copy)' : '').slice(0, 100), $(card))[0];
        rowsOf(card).forEach(r => copyRow(r, c, null, true));
        refresh();
        show(c, '.section-name-input');
    }

    // ── drag and drop: a field type, a field or a section - to the place of the blue line ─────────────────────────────
    let drag = null;
    const line = document.createElement('div'); line.className = 'et-line';
    const endDrag = () => { line.remove(); drag?.el?.classList.remove('dragging'); cards().forEach(c => c.classList.remove('et-drop')); drag = null; };
    tools.forEach(t => {
        t.addEventListener('dragstart', e => { drag = { type: t.dataset.type }; e.dataTransfer.setData('text/plain', t.dataset.type); e.dataTransfer.effectAllowed = 'copy'; });
        t.addEventListener('dragend', endDrag);
    });
    // typing, selecting text and drawing inside a field must not start a drag; a section is dragged by its handle
    canvas.addEventListener('mousedown', e => {
        const row = e.target.closest('.field-row'), card = e.target.closest('.section-card');
        if (row) row.draggable = !e.target.closest('input, select, textarea, button, label, .dropdown-menu, .field-media-content');
        if (card) card.draggable = !row && !!e.target.closest('.card-header .bi-grip-vertical');
    }, true);
    canvas.addEventListener('dragstart', e => {
        const el = e.target; if (!el.matches || !el.matches('.field-row, .section-card')) return;
        drag = { el, section: el.classList.contains('section-card') };
        e.dataTransfer.setData('text/plain', ''); e.dataTransfer.effectAllowed = 'move';
        setTimeout(() => el.classList.add('dragging'), 0);
    });
    canvas.addEventListener('dragend', endDrag);
    const firstBelow = (els, y) => els.find(x => { const r = x.getBoundingClientRect(); return y < r.top + r.height / 2; }) || null;
    // capture: the image and file boxes have drop handlers of their own
    canvas.addEventListener('dragover', e => {
        if (!drag) return;
        e.preventDefault(); e.stopPropagation();
        e.dataTransfer.dropEffect = drag.type ? 'copy' : 'move';
        if (drag.section) { canvas.insertBefore(line, firstBelow(cards().filter(c => c !== drag.el), e.clientY)); return; }
        const card = e.target.closest('.section-card') || firstBelow(cards(), e.clientY) || cards().at(-1);
        if (!card) return;
        cards().forEach(c => c.classList.toggle('et-drop', c === card));
        card.querySelector('.fields-container').insertBefore(line, firstBelow(rowsOf(card).filter(r => r !== drag.el), e.clientY));
    }, true);
    canvas.addEventListener('drop', e => {
        if (!drag) return;
        e.preventDefault(); e.stopPropagation();
        const d = drag, at = line.isConnected ? line : null, card = at && at.closest('.section-card');
        let next = at && at.nextElementSibling;
        if (next === d.el) next = next.nextElementSibling;
        const place = at && at.parentElement;
        endDrag();
        if (!place) { if (d.type) add(activeCard(), d.type); return; }
        if (d.type) { add(card, d.type, next); return; }
        place.insertBefore(d.el, next);
        if (!d.section) { expand(card, true); D.selectSection(card); }
        moved(d.el);
    }, true);

    // ── save: what is missing is marked on the form, the first one gets the focus ─────────────────────────────────────
    function clearErr(el) { if (!el) return; el.classList.remove('is-invalid', 'et-bad'); if (el.nextElementSibling?.classList.contains('et-err')) el.nextElementSibling.remove(); }
    function mark(el, text) {
        clearErr(el);
        el.classList.add(el.matches('input') ? 'is-invalid' : 'et-bad');
        el.insertAdjacentHTML('afterend', `<div class="et-err">${esc(text)}</div>`);
        return el;
    }
    canvas.addEventListener('input', e => {
        if (e.target.matches('.is-invalid')) clearErr(e.target);
        if (e.target.matches('.section-name-input')) syncTarget();
    });
    form.addEventListener('submit', e => {
        D.updateIndices();
        const bad = [];
        if (!cards().length) { newSection(); }
        cards().forEach(card => {
            const n = card.querySelector('.section-name-input'), empty = card.querySelector('.empty-fields-msg'), rows = rowsOf(card);
            clearErr(empty); clearErr(n);
            if (!n.value.trim()) bad.push(mark(n, 'Give the section a name.'));
            if (!rows.length) bad.push(mark(empty, 'Add at least one field, or delete the section.'));
            rows.forEach(r => {
                const f = r.querySelector('.field-name-input'), o = r.querySelector('input.field-options-input'); clearErr(f);
                if (!f.value.trim()) bad.push(mark(f, 'Give the field a label.'));
                if (/^(Select|MultiSelect)$/.test(r.dataset.fieldType) && o) { clearErr(o); if (!o.value.trim()) bad.push(mark(o, 'Enter the choices, separated by commas.')); }
            });
        });
        if (!bad.length) return;
        e.preventDefault(); e.stopImmediatePropagation();
        bad.forEach(x => expand(x.closest('.section-card'), true));
        bad[0].scrollIntoView({ block: 'center', behavior: 'smooth' });
        bad[0].focus?.({ preventScroll: true });
    }, true);

    // ── keep the controls and the "Add to section" list in step ──────────────────────────────────────────────────────
    function refresh() {
        enhance(); syncTarget();
        const list = cards();
        list.forEach((c, i) => {
            c.querySelector('[data-et="sec-up"]').disabled = i === 0;
            c.querySelector('[data-et="sec-down"]').disabled = i === list.length - 1;
        });
    }
    new MutationObserver(refresh).observe(canvas, { childList: true });   // a section added or deleted
    refresh();
});
