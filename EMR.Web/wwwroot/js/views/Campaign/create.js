/* Utility > Campaigns wizard (Views/Campaign/Create.cshtml; SQLScripts/2299, 2665).
 * Channel (EMAIL / WHATSAPP / BOTH), recipients with a live count per channel, the email designer, an optional picture
 * (JPEG / PNG, made smaller in the browser when big), the WhatsApp message (made from the email or written by hand),
 * previews of both, a test to an email and / or a mobile number, and send now / schedule / draft.
 * Page URLs come from the server (data-* on #cwRoot); the page's own parameters are read from window.emrQuery. */
(function () {
    'use strict';
    const root = document.getElementById('cwRoot');
    if (!root) return;
    const URL = root.dataset;
    const readJson = id => { try { return JSON.parse(document.getElementById(id).textContent || 'null'); } catch (e) { return null; } };
    const FORM = readJson('cwFormData') || {};
    const AUD = readJson('cwAudData') || [];
    const SAVED_IMAGE = readJson('cwImageData');

    const H = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]);
    const NUM = new Intl.NumberFormat(window.emrCurrency?.culture || undefined);
    const n = v => NUM.format(v || 0);
    const token = () => $('#cwForm input[name="__RequestVerificationToken"]').val();
    const qs = window.emrQuery || new URLSearchParams(location.search);
    const MAX_BYTES = 2 * 1024 * 1024, MAX_SIDE = 1600, CAPTION = 1024, WA_MAX = 4096;

    let type = FORM.audienceType || 'P';
    let channel = FORM.channel || 'EMAIL';
    let filter = {};
    try { filter = JSON.parse(FORM.filterJson || '{}') || {}; } catch (e) { filter = {}; }
    let mode = filter.mode || 'ALL';
    let options = null, asNames = false, tPrev = null, tCount = null, templateId = FORM.templateId || null;
    let counts = { reachable: 0, emailReachable: 0, whatsAppReachable: 0 };
    let tab = channel === 'WHATSAPP' ? 'wa' : 'email';
    let lastPreview = null;
    const aud = () => AUD.find(a => a.type === type) || AUD[0];
    const starterJson = t => JSON.stringify((AUD.find(a => a.type === t) || AUD[0]).starter);
    const hasEmail = () => channel !== 'WHATSAPP';
    const hasWa = () => channel !== 'EMAIL';

    // picture: { mode: 'none' | 'new' | 'saved', blob, name, type, size, w, h, dataUrl, from, resizedFrom }
    let img = { mode: 'none' };
    let placement = (FORM.imagePlacement || SAVED_IMAGE?.placement || 'TOP').toUpperCase() === 'BOTTOM' ? 'BOTTOM' : 'TOP';

    // WhatsApp text: null = made from the email ("Same as email"), otherwise written by hand
    let design = null;
    try { design = FORM.designJson ? JSON.parse(FORM.designJson) : null; } catch (e) { design = null; }
    let waOwn = !!(design && design.whatsAppText);
    const composer = EmailComposer.init({ fields: aud().fields, design: design || aud().starter, onChange: changed });
    if (waOwn) $('#cwWaText').val(design.whatsAppText);

    $('#cwName').val(FORM.name || '');
    $('#cwSubject').val(FORM.subject || '');
    if (FORM.scheduledAt) { $('#cwLater').prop('checked', true); $('#cwAt').prop('disabled', false).val(FORM.scheduledAt.substring(0, 16)); }

    // ── inline validation (mark the field, say why, focus it) ──
    const FIELD = {
        name: '#cwName', branch: '#cwBranch', subject: '#cwSubject', people: '#cwPick', message: '#cwEmailBlock .ec-wrap',
        whatsapp: '#cwWaText', image: '#cwDrop', schedule: '#cwAt', channel: '#cwChannels'
    };
    function clearErrors() {
        $('.cw-invalid').removeClass('cw-invalid');
        $('.cw-field-err').remove();
        $('#cwError').addClass('d-none');
    }
    function markError(field, message) {
        const sel = FIELD[field];
        const $el = sel ? $(sel).first() : $();
        if (!$el.length || !$el.is(':visible')) { $('#cwError').text(message).removeClass('d-none'); return; }
        $el.addClass('cw-invalid');
        const $after = $el.closest('.input-group').length ? $el.closest('.input-group') : $el;
        $after.after($('<div class="cw-field-err"></div>').html('<i class="bi bi-exclamation-circle me-1"></i>' + H(message)));
        const target = $el.is('input,select,textarea') ? $el[0] : $el.find('input,select,textarea,[contenteditable],button').first()[0] || $el[0];
        target.scrollIntoView({ behavior: 'smooth', block: 'center' });
        setTimeout(() => target.focus?.({ preventScroll: true }), 250);
    }
    $(document).on('input change', '.cw-invalid, .cw-invalid *', function () {
        const $f = $(this).closest('.cw-invalid');
        $f.removeClass('cw-invalid');
        ($f.closest('.input-group').length ? $f.closest('.input-group') : $f).nextAll('.cw-field-err').first().remove();
    });

    // ── 1. send from and channel ──
    const branch = () => (options?.branches || []).find(x => String(x.id) === $('#cwBranch').val());
    function paintAccounts() {
        const b = branch();
        if (!b) { $('#cwAccounts').empty(); return; }
        const row = (ok, ico, label, value, fix) => `<div class="acc ${ok ? 'ok' : 'no'}"><i class="bi ${ico}"></i><span>${label}</span>
            ${ok ? `<strong>${H(value)}</strong>` : `<em>${fix}</em>`}</div>`;
        $('#cwAccounts').html(
            row(!!b.senderEmail, 'bi-envelope', 'Email', b.senderEmail, 'not set up (Settings &rsaquo; SMTP)') +
            row(!!b.whatsAppSender, 'bi-whatsapp', 'WhatsApp', b.whatsAppSender, 'not set up (Settings &rsaquo; WhatsApp)'));
        $('#cwWaFrom').text(b.hospitalName || b.name);
        $('.cw-ch').each(function () {
            const ch = this.dataset.ch;
            const miss = (ch !== 'WHATSAPP' && !b.senderEmail) || (ch !== 'EMAIL' && !b.whatsAppSender);
            $(this).toggleClass('warn', miss).find('.ch-state').html(miss ? '<i class="bi bi-exclamation-triangle"></i> Not set up for this branch' : '');
        });
    }
    $('#cwBranch').on('change', function () { paintAccounts(); changed(); });

    function selectChannel(ch) {
        channel = ch;
        $('.cw-ch').removeClass('active').attr('aria-checked', 'false').filter(`[data-ch="${ch}"]`).addClass('active').attr('aria-checked', 'true');
        $('#cwSubjectRow').toggle(hasEmail());
        $('#cwPlace').toggle(hasEmail());
        $('#cwWaBlock').toggle(hasWa());
        $('#cwEmailBlock').toggleClass('cw-source', !hasEmail());
        $('.cw-tab[data-tab="email"]').toggle(hasEmail());
        $('.cw-tab[data-tab="wa"]').toggle(hasWa());
        $('#cwTestEmailGrp').toggle(hasEmail());
        $('#cwTestPhoneGrp').toggle(hasWa());
        $('#cwPickHelp').text('Tick people in the list, or search by name, ID, mobile or email (Enter adds a single match). ' + (channel === 'EMAIL' ? 'People without an email address cannot be picked.'
            : channel === 'WHATSAPP' ? 'People without a mobile number cannot be picked.' : 'People with neither an email address nor a mobile number cannot be picked.'));
        showTab(hasEmail() && (tab === 'email' || !hasWa()) ? 'email' : 'wa');
        if (mode === 'PICK') searchPeople(true);
        count(); changed(); summary();
    }
    $('#cwChannels').on('click', '.cw-ch', function () { selectChannel(this.dataset.ch); });

    // ── 2. audience ──
    function selectType(t, keepDesign) {
        const before = type;
        type = t;
        $('.cw-aud').removeClass('active').filter(`[data-type="${t}"]`).addClass('active');
        $('.cw-filter').hide();
        if (mode === 'FILTER') $('#cwFilter' + t).show();
        if (before !== t && !keepDesign) {
            // a message still as started fits the new audience; a written one keeps its text
            const cur = JSON.stringify(composer.getDesign());
            composer.setFields(aud().fields);
            if (cur === starterJson(before)) composer.setDesign(aud().starter);
            picked.clear(); renderPicked();
            templateId = null;
        }
        composer.setFields(aud().fields);
        loadTemplates();
        if (mode === 'PICK') searchPeople(true);
        count(); changed();
    }
    $('#cwAudiences').on('click keydown', '.cw-aud', function (e) {
        if (e.type === 'keydown' && e.key !== 'Enter' && e.key !== ' ') return;
        e.preventDefault(); selectType(this.dataset.type);
    });
    function selectMode(m) {
        mode = m;
        $('#cwModes .btn-seg').removeClass('active').filter(`[data-mode="${m}"]`).addClass('active');
        $('.cw-filter').hide();
        if (m === 'FILTER') $('#cwFilter' + type).show();
        $('#cwPick').toggle(m === 'PICK');
        if (m === 'PICK' && !lastPeople) searchPeople(true);
        count();
    }
    $('#cwModes').on('click', '.btn-seg', function () { selectMode(this.dataset.mode); });
    $('.cw-filter').on('input change', 'input, select', count);

    // ── the people picker: search as you type (or browse before typing), tick people, paste a list ──
    const picked = new Map();   // id -> { id, name, code, email, phone }
    let lastPeople = null, tPeople = null, peopleSeq = 0;
    const digits = v => String(v || '').replace(/\D/g, '');
    function mark(text, term) {
        const t = H(text || '');
        if (!term) return t;
        const i = t.toLowerCase().indexOf(H(term).toLowerCase());
        return i < 0 ? t : t.slice(0, i) + '<mark>' + t.slice(i, i + H(term).length) + '</mark>' + t.slice(i + H(term).length);
    }
    function searchPeople(now) {
        clearTimeout(tPeople);
        tPeople = setTimeout(function () {
            const seq = ++peopleSeq, term = $('#cwPeopleSearch').val().trim();
            $('#cwPeopleBusy').prop('hidden', false);
            $.get(URL.search, { audienceType: type, term, channel, top: 50 }).done(r => {
                if (seq !== peopleSeq) return;
                lastPeople = r.results || [];
                renderPeople(term);
            }).always(() => { if (seq === peopleSeq) $('#cwPeopleBusy').prop('hidden', true); });
        }, now ? 0 : 250);
    }
    function renderPeople(term) {
        const list = lastPeople || [];
        $('#cwPeopleList').html(list.length ? list.map(p => {
            const on = picked.has(p.id);
            const mail = p.email ? `<span class="pc ${p.canEmail && hasEmail() ? 'ok' : 'off'}"><i class="bi bi-envelope"></i>${mark(p.email, term)}</span>`
                : (hasEmail() ? '<span class="pc off"><i class="bi bi-envelope"></i>no email</span>' : '');
            const wa = p.phone ? `<span class="pc ${hasWa() ? 'ok wa' : 'off'}"><i class="bi bi-whatsapp"></i>${mark(p.phone, term)}</span>`
                : (hasWa() ? '<span class="pc off"><i class="bi bi-whatsapp"></i>no mobile</span>' : '');
            return `<label class="cw-person${p.disabled ? ' off' : ''}${on ? ' on' : ''}" role="option" aria-selected="${on}">
                <input type="checkbox" class="form-check-input" data-id="${p.id}" ${on ? 'checked' : ''} ${p.disabled ? 'disabled' : ''} />
                <span class="p-main"><span class="p-name">${mark(p.name, term)}</span>${p.code ? `<span class="p-code">${mark(p.code, term)}</span>` : ''}</span>
                <span class="p-contact">${mail}${wa}${p.unsubscribed ? '<span class="pc off">unsubscribed</span>' : ''}</span></label>`;
        }).join('') : `<div class="cw-pick-empty"><i class="bi bi-person-x"></i>${term ? 'No one matches "' + H(term) + '".' : 'No people found.'}</div>`);
        const usable = list.filter(p => !p.disabled).length;
        $('#cwPeopleInfo').text(list.length ? `${n(list.length)} shown${list.length >= 50 ? ' (first 50 - type more to narrow down)' : ''} · ${n(usable)} can be picked` : '');
        $('#cwSelectShown').prop('disabled', !list.some(p => !p.disabled && !picked.has(p.id)));
    }
    function renderPicked() {
        $('#cwPickedCount').text(picked.size ? `${n(picked.size)} ${picked.size === 1 ? aud().single.toLowerCase() : aud().name.toLowerCase()} chosen` : 'No one chosen yet');
        $('#cwClearPicked').prop('hidden', !picked.size);
        $('#cwPickedChips').html([...picked.values()].map(p => `<span class="cw-chip" title="${H([p.code, p.email, p.phone].filter(Boolean).join(' · '))}">${H(p.name || '#' + p.id)}
            <button type="button" data-id="${p.id}" aria-label="Remove ${H(p.name || '')}"><i class="bi bi-x"></i></button></span>`).join(''));
        $('#cwPick').toggleClass('has-picked', picked.size > 0);
        if (lastPeople) renderPeople($('#cwPeopleSearch').val().trim());
    }
    const pickPerson = p => picked.set(p.id, { id: p.id, name: p.name, code: p.code, email: p.email, phone: p.phone });
    function pickedChanged() { renderPicked(); count(); }
    $('#cwPeopleSearch').on('input', () => searchPeople()).on('keydown', function (e) {
        if (e.key === 'ArrowDown') { e.preventDefault(); $('#cwPeopleList input:enabled').first().trigger('focus'); }
        if (e.key === 'Enter') {
            e.preventDefault();
            const ok = (lastPeople || []).filter(p => !p.disabled);
            if (ok.length === 1) { pickPerson(ok[0]); pickedChanged(); this.select(); }
        }
    });
    $('#cwPeopleList').on('change', 'input[data-id]', function () {
        const id = Number(this.dataset.id), p = (lastPeople || []).find(x => x.id === id);
        if (this.checked && p) pickPerson(p); else picked.delete(id);
        pickedChanged();
    }).on('keydown', 'input[data-id]', function (e) {
        const all = $('#cwPeopleList input:enabled'), i = all.index(this);
        if (e.key === 'ArrowDown') { e.preventDefault(); all.eq(Math.min(i + 1, all.length - 1)).trigger('focus'); }
        if (e.key === 'ArrowUp') { e.preventDefault(); if (i <= 0) $('#cwPeopleSearch').trigger('focus'); else all.eq(i - 1).trigger('focus'); }
    });
    $('#cwSelectShown').on('click', () => { (lastPeople || []).filter(p => !p.disabled).forEach(pickPerson); pickedChanged(); });
    $('#cwPickedChips').on('click', 'button[data-id]', function () { picked.delete(Number(this.dataset.id)); pickedChanged(); });
    $('#cwClearPicked').on('click', () => { picked.clear(); pickedChanged(); });

    // paste a list: each line / comma = a mobile number, email or ID; the best match of each is added
    $('#cwPasteBtn').on('click', () => { const $p = $('#cwPaste'); $p.prop('hidden', !$p.prop('hidden')); if (!$p.prop('hidden')) $('#cwPasteText').trigger('focus'); });
    $('#cwPasteAdd').on('click', async function () {
        const items = [...new Set($('#cwPasteText').val().split(/[\n,;\t]+/).map(x => x.trim()).filter(Boolean))].slice(0, 300);
        if (!items.length) { $('#cwPasteResult').text('Paste mobile numbers, emails or IDs first.'); return; }
        const $b = $(this).prop('disabled', true);
        let added = 0; const missing = [], cannot = [];
        const best = (item, rows) => {
            const d = digits(item), low = item.toLowerCase();
            return rows.find(p => p.email && p.email.toLowerCase() === low) || rows.find(p => p.code && p.code.toLowerCase() === low)
                || (d.length >= 7 ? rows.find(p => p.phone && digits(p.phone).slice(-9) === d.slice(-9)) : null)
                || (rows.length === 1 ? rows[0] : null);
        };
        for (let i = 0; i < items.length; i += 4) {
            $('#cwPasteResult').text(`Looking up ${n(Math.min(i + 4, items.length))} of ${n(items.length)}...`);
            await Promise.all(items.slice(i, i + 4).map(item => $.get(URL.search, { audienceType: type, term: item, channel, top: 5 }).then(r => {
                const p = best(item, r.results || []);
                if (!p) missing.push(item); else if (p.disabled) cannot.push(item); else { if (!picked.has(p.id)) added++; pickPerson(p); }
            }, () => missing.push(item))));
        }
        pickedChanged();
        $('#cwPasteResult').html(`<span class="text-success">${n(added)} added</span>`
            + (cannot.length ? ` · <span class="text-warning">${n(cannot.length)} cannot get this channel</span>` : '')
            + (missing.length ? ` · <span class="text-danger" title="${H(missing.join(', '))}">not found: ${H(missing.slice(0, 5).join(', '))}${missing.length > 5 ? '...' : ''}</span>` : ''));
        if (!missing.length && !cannot.length) $('#cwPasteText').val('');
        $b.prop('disabled', false);
    });

    function currentFilter() {
        const f = { mode: mode, ids: [] };
        if (mode === 'PICK') f.ids = [...picked.keys()];
        if (mode === 'FILTER') {
            const $p = $('#cwFilter' + type), v = sel => $p.find(sel).val() || null;
            f.branchId = v('.f-branch') ? Number(v('.f-branch')) : null;
            if (type === 'P') Object.assign(f, {
                gender: v('.f-gender'), ageFrom: v('.f-agefrom') ? Number(v('.f-agefrom')) : null, ageTo: v('.f-ageto') ? Number(v('.f-ageto')) : null,
                visitFrom: v('.f-visitfrom'), visitTo: v('.f-visitto'), registeredFrom: v('.f-regfrom'), registeredTo: v('.f-regto')
            });
            if (type === 'U') f.roleId = v('.f-role') ? Number(v('.f-role')) : null;
            if (type === 'D') Object.assign(f, { specialityId: v('.f-speciality') ? Number(v('.f-speciality')) : null, doctorKind: v('.f-kind') });
        }
        return f;
    }
    let countSeq = 0;
    function count() {
        clearTimeout(tCount);
        tCount = setTimeout(function () {
            const seq = ++countSeq;
            $('#cwReach').addClass('loading');
            $('#cwReachInfo').text('Counting...');
            $.post(URL.count, { __RequestVerificationToken: token(), audienceType: type, channel, filterJson: JSON.stringify(currentFilter()) })
                .done(r => {
                    if (seq !== countSeq) return;
                    counts = r;
                    $('#cwReachable').text(n(r.reachable));
                    $('#cwReachLabel').text(`of ${n(r.total)} ${aud().name.toLowerCase()} will get the campaign`);
                    const chip = (ico, cls, v, label) => `<span class="rc ${cls}"><i class="bi ${ico}"></i><strong>${n(v)}</strong> ${label}</span>`;
                    $('#cwReachCh').html((hasEmail() ? chip('bi-envelope', 'rc-mail', r.emailReachable, r.emailReachable === 1 ? 'email' : 'emails') : '')
                        + (hasWa() ? chip('bi-whatsapp', 'rc-wa', r.whatsAppReachable, r.whatsAppReachable === 1 ? 'WhatsApp message' : 'WhatsApp messages') : ''));
                    const parts = [];
                    if (hasEmail() && r.noEmail) parts.push(`${n(r.noEmail)} without an email address`);
                    if (hasEmail() && r.unsubscribed) parts.push(`${n(r.unsubscribed)} unsubscribed from emails`);
                    if (hasEmail() && r.sharedEmail) parts.push(`${n(r.sharedEmail)} share an email (sent once)`);
                    if (hasWa() && r.noPhone) parts.push(`${n(r.noPhone)} without a valid mobile number`);
                    if (hasWa() && r.whatsAppStopped) parts.push(`${n(r.whatsAppStopped)} stopped WhatsApp messages`);
                    if (hasWa() && r.sharedPhone) parts.push(`${n(r.sharedPhone)} share a mobile number (sent once)`);
                    $('#cwReachInfo').html(parts.length ? '<i class="bi bi-info-circle me-1"></i>' + parts.map(H).join(' &middot; ') : '');
                    $('#cwSample').html((r.sample || []).map(p => `<span class="chip">${H(p.name)}</span>`).join('')
                        + (r.reachable > (r.sample || []).length ? ` <span class="cw-help">and ${n(r.reachable - r.sample.length)} more</span>` : ''));
                    summary();
                })
                .fail(() => { if (seq === countSeq) $('#cwReachInfo').text('Could not count the recipients.'); })
                .always(() => { if (seq === countSeq) $('#cwReach').removeClass('loading'); });
        }, 350);
    }

    // ── 4. summary, send label ──
    function duration(sec) {
        if (sec < 90) return 'about a minute';
        const m = Math.round(sec / 60);
        if (m < 90) return `about ${m} minutes`;
        const h = Math.floor(m / 60), r = m % 60;
        return `about ${h} hour${h > 1 ? 's' : ''}${r ? ' ' + r + ' min' : ''}`;
    }
    /** The sender's pace per channel (E / W) from the server: so many a minute, a few seconds apart. */
    const pace = code => (options?.pace || {})[code] || { perMinute: 10, gapSeconds: code === 'W' ? 6 : 5 };
    const minutes = (code, count) => { const p = pace(code); return count <= 0 ? 0 : Math.ceil(count / p.perMinute) * Math.max(1, p.perMinute * p.gapSeconds / 60); };
    function summary() {
        const later = $('#cwLater').is(':checked');
        const who = counts.reachable === 1 ? aud().single.toLowerCase() : aud().name.toLowerCase();
        $('#cwSend span').text((later ? 'Schedule for ' : 'Send to ') + n(counts.reachable) + ' ' + who);
        const lines = [];
        if (hasEmail()) lines.push(`<div><i class="bi bi-envelope"></i>${n(counts.emailReachable)} email${counts.emailReachable === 1 ? '' : 's'}
                - ${n(pace('E').perMinute)} a minute, ${n(pace('E').gapSeconds)} s apart, ${duration(minutes('E', counts.emailReachable) * 60)} in all</div>`);
        if (hasWa()) {
            const twice = img.mode !== 'none' && waLength() > CAPTION;
            const msgs = counts.whatsAppReachable * (twice ? 2 : 1);
            lines.push(`<div><i class="bi bi-whatsapp"></i>${n(counts.whatsAppReachable)} WhatsApp message${counts.whatsAppReachable === 1 ? '' : 's'}${twice ? ' (text and picture separately)' : ''}
                - ${n(pace('W').perMinute)} a minute, ${n(pace('W').gapSeconds)} s apart, ${duration(minutes('W', msgs) * 60)} in all</div>`);
        }
        if (img.mode !== 'none') lines.push(`<div><i class="bi bi-image"></i>With the picture ${H(img.name || '')}</div>`);
        if (hasEmail() && hasWa()) lines.push('<div class="text-muted"><i class="bi bi-arrow-left-right"></i>Emails and WhatsApp go out side by side.</div>');
        lines.push('<div class="text-muted"><i class="bi bi-activity"></i>Messages go out in small batches in the background; you can close this page. Watch progress, cancel or retry failed ones on the results page.</div>');
        $('#cwSummary').html(lines.join(''));
    }
    $('input[name="cwWhen"]').on('change', function () { $('#cwAt').prop('disabled', !$('#cwLater').is(':checked')); summary(); });

    // ── 3. message: templates ──
    function loadTemplates() {
        $.get(URL.templates, { audienceType: type }).done(list => {
            $('#cwTemplate').html('<option value="">Start from a template...</option>' + list.map(t => `<option value="${t.id}">${H(t.name)}</option>`).join(''));
            if (templateId) $('#cwTemplate').val(String(templateId));
        });
    }
    function useTemplate(id) {
        $.get(URL.template, { id }).done(t => {
            if (!t.success) return;
            templateId = t.templateId;
            if (t.audienceType && t.audienceType !== type) selectType(t.audienceType, true);
            $('#cwSubject').val(t.subject);
            try {
                const d = JSON.parse(t.designJson);
                composer.setDesign(d);
                setWaMode(!!d.whatsAppText, d.whatsAppText);
            } catch (e) { }
            if (!$('#cwName').val()) $('#cwName').val(t.name);
            $('#cwTemplate').val(String(t.templateId));
            changed();
        });
    }
    $('#cwTemplate').on('change', function () {
        if (!this.value) return;
        const id = this.value, go = () => useTemplate(id);
        if (window.Swal && JSON.stringify(composer.getDesign()) !== starterJson(type))
            Swal.fire({ title: 'Use this template?', text: 'The subject and message you wrote are replaced.', icon: 'question', showCancelButton: true, confirmButtonText: 'Use template' })
                .then(r => { if (r.isConfirmed) go(); else $('#cwTemplate').val(''); });
        else go();
    });
    $('#cwSubject').on('input', changed);

    // ── 3. the picture ──
    const kb = b => b >= 1048576 ? (b / 1048576).toFixed(1) + ' MB' : Math.max(1, Math.round(b / 1024)) + ' KB';
    const readDataUrl = blob => new Promise((ok, no) => { const r = new FileReader(); r.onload = () => ok(r.result); r.onerror = no; r.readAsDataURL(blob); });
    const loadImage = src => new Promise((ok, no) => { const i = new Image(); i.onload = () => ok(i); i.onerror = no; i.src = src; });
    const URL_ = window.URL;   // URL above is this page's endpoints
    const toBlob = (canvas, mime, q) => new Promise(ok => canvas.toBlob(ok, mime, q));

    /** Big pictures are drawn smaller (longest side 1600 px) so emails stay light and WhatsApp accepts them. */
    async function prepare(file) {
        const url = URL_.createObjectURL(file);
        try {
            const im = await loadImage(url);
            let w = im.naturalWidth, h = im.naturalHeight, blob = file, resizedFrom = null;
            if (file.size > MAX_BYTES || Math.max(w, h) > MAX_SIDE * 1.25) {
                const k = Math.min(1, MAX_SIDE / Math.max(w, h));
                const c = document.createElement('canvas');
                c.width = Math.round(w * k); c.height = Math.round(h * k);
                const g = c.getContext('2d');
                if (file.type === 'image/jpeg') { g.fillStyle = '#fff'; g.fillRect(0, 0, c.width, c.height); }
                g.drawImage(im, 0, 0, c.width, c.height);
                let out = await toBlob(c, file.type, 0.86);
                if (!out || out.size > MAX_BYTES) out = await toBlob(c, 'image/jpeg', 0.82);   // a heavy PNG goes as JPEG
                if (!out || out.size > MAX_BYTES) out = await toBlob(c, 'image/jpeg', 0.7);
                if (!out || out.size > MAX_BYTES) throw new Error('too big');
                resizedFrom = file.size; blob = out; w = c.width; h = c.height;
            }
            const ext = blob.type === 'image/png' ? '.png' : '.jpg';
            const name = (file.name || 'picture').replace(/\.[^.]+$/, '') + ext;
            return { mode: 'new', blob, name, type: blob.type, size: blob.size, w, h, resizedFrom, dataUrl: await readDataUrl(blob) };
        } finally { URL_.revokeObjectURL(url); }
    }
    async function pick(file) {
        $('#cwImgErr').text('');
        $('#cwDrop').removeClass('cw-invalid');
        if (!file) return;
        if (!/^image\/(jpeg|png)$/.test(file.type)) { $('#cwImgErr').html('<i class="bi bi-exclamation-circle me-1"></i>Only JPEG or PNG pictures can be attached.'); $('#cwDrop').addClass('cw-invalid'); return; }
        $('#cwDrop').addClass('busy');
        try { img = await prepare(file); paintImage(); changed(); summary(); }
        catch (e) { $('#cwImgErr').html('<i class="bi bi-exclamation-circle me-1"></i>This picture could not be read or made small enough. Try another one.'); $('#cwDrop').addClass('cw-invalid'); }
        finally { $('#cwDrop').removeClass('busy'); $('#cwFile').val(''); }
    }
    function paintImage() {
        const has = img.mode !== 'none';
        $('#cwDrop').toggleClass('has', has);
        if (!has) { $('#cwThumb').attr('src', ''); return; }
        $('#cwThumb').attr('src', img.dataUrl || img.url || '');
        $('#cwImgName').text(img.name || 'Picture');
        const meta = [img.type === 'image/png' ? 'PNG' : 'JPEG', kb(img.size)];
        if (img.w) meta.push(`${img.w} × ${img.h} px`);
        if (img.resizedFrom) meta.push(`made smaller from ${kb(img.resizedFrom)}`);
        $('#cwImgMeta').text(meta.join(' · '));
        $('[data-place]').removeClass('active').filter(`[data-place="${placement}"]`).addClass('active');
    }
    // the file input sits outside the drop zone, so its own click cannot bubble back and cancel the file dialog
    const browse = () => document.getElementById('cwFile').click();
    $('#cwBrowse').on('click', function (e) { e.preventDefault(); e.stopPropagation(); browse(); });
    $('#cwDrop').on('click', function (e) { if (!$(e.target).closest('button').length && !$(this).hasClass('has')) browse(); })
        .on('keydown', function (e) { if (e.target === this && (e.key === 'Enter' || e.key === ' ') && !$(this).hasClass('has')) { e.preventDefault(); browse(); } })
        .on('dragover dragenter', function (e) { e.preventDefault(); $(this).addClass('over'); })
        .on('dragleave dragend drop', function (e) { e.preventDefault(); $(this).removeClass('over'); })
        .on('drop', function (e) { pick(e.originalEvent.dataTransfer?.files?.[0]); });
    $('#cwFile').on('change', function () { pick(this.files[0]); });
    $('#cwImgChange').on('click', browse);
    $('#cwImgRemove').on('click', () => { img = { mode: 'none' }; paintImage(); changed(); summary(); });
    $('[data-place]').on('click', function () { placement = this.dataset.place; paintImage(); changed(); });
    // paste a copied picture anywhere on the page
    document.addEventListener('paste', e => {
        const f = [...(e.clipboardData?.files || [])].find(x => /^image\/(jpeg|png)$/.test(x.type));
        if (f && !/^(INPUT|TEXTAREA)$/.test(document.activeElement?.tagName) && !document.activeElement?.isContentEditable) { e.preventDefault(); pick(f); }
    });

    async function loadSavedImage() {
        if (!SAVED_IMAGE?.url) return;
        img = { mode: 'saved', from: SAVED_IMAGE.from, url: SAVED_IMAGE.url, name: SAVED_IMAGE.fileName, size: SAVED_IMAGE.size };
        try {
            const r = await fetch(SAVED_IMAGE.url, { credentials: 'same-origin' });
            if (!r.ok) throw new Error();
            const b = await r.blob();
            img.type = b.type; img.dataUrl = await readDataUrl(b);
            const im = await loadImage(img.dataUrl); img.w = im.naturalWidth; img.h = im.naturalHeight;
        } catch (e) { /* the thumbnail falls back to the URL */ }
        paintImage(); changed(); summary();
    }

    // ── 3. the WhatsApp message ──
    function setWaMode(own, text) {
        waOwn = own;
        $('#cwWaMode .btn-seg').removeClass('active').filter(`[data-wa="${own ? 'own' : 'auto'}"]`).addClass('active');
        $('#cwWaText').prop('readonly', !own).toggleClass('auto', !own);
        $('#cwWaTools').toggleClass('off', !own);
        if (own && text != null) $('#cwWaText').val(text);
        if (!own && lastPreview) $('#cwWaText').val(lastPreview.whatsAppAuto || '');
        $('#cwWaHint').html(own ? 'Your own WhatsApp text. *bold*, _italic_, ~strike~ work in WhatsApp.'
            : 'Made from the email above (heading in bold, details as lines). Choose <em>Write my own</em> to change it.');
        waCount();
    }
    $('#cwWaMode').on('click', '.btn-seg', function () {
        const own = this.dataset.wa === 'own';
        if (own === waOwn) return;
        if (!own && $('#cwWaText').val().trim() && lastPreview && $('#cwWaText').val() !== lastPreview.whatsAppAuto && window.Swal) {
            Swal.fire({ title: 'Use the email text?', text: 'The WhatsApp text you wrote is replaced by the one made from the email.', icon: 'question', showCancelButton: true, confirmButtonText: 'Use email text' })
                .then(r => { if (r.isConfirmed) { setWaMode(false); changed(); } });
            return;
        }
        setWaMode(own, own ? $('#cwWaText').val() : null);
        if (own) $('#cwWaText').trigger('focus');
        changed();
    });
    $('#cwWaText').on('input', () => { if (waOwn) { waCount(); changed(); } });
    function waLength() { return lastPreview ? lastPreview.whatsAppLength : $('#cwWaText').val().length; }
    function waCount() {
        const len = $('#cwWaText').val().length, limit = img.mode !== 'none' ? CAPTION : WA_MAX;
        const over = len > limit;
        $('#cwWaCount').toggleClass('over', over).html(over && img.mode !== 'none'
            ? `${n(len)} / ${n(CAPTION)} <span>- longer than a picture caption: text and picture go as two messages</span>`
            : `${n(len)} / ${n(limit)}`);
    }
    $('#cwWaTools').on('click', '[data-wrap],[data-line]', function () {
        const ta = document.getElementById('cwWaText');
        if (ta.readOnly) return;
        const a = ta.selectionStart, b = ta.selectionEnd, v = ta.value;
        if (this.dataset.wrap) {
            const m = this.dataset.wrap, sel = v.slice(a, b) || 'text';
            ta.value = v.slice(0, a) + m + sel.trim() + m + v.slice(b);
            ta.setSelectionRange(a + 1, a + 1 + sel.trim().length);
        } else {
            const start = v.lastIndexOf('\n', a - 1) + 1;
            ta.value = v.slice(0, start) + this.dataset.line + v.slice(start);
            ta.setSelectionRange(a + this.dataset.line.length, b + this.dataset.line.length);
        }
        ta.focus(); waCount(); changed();
    });

    /** WhatsApp formatting for the preview bubble: *bold* _italic_ ~strike~ ```mono```, "> " quotes, links. */
    function waHtml(text) {
        const fmt = s => H(s)
            .replace(/```([\s\S]+?)```/g, '<code>$1</code>')
            .replace(/(^|[\s(])\*(?!\s)([^*\n]+?)\*(?=$|[\s).,!?:;])/g, '$1<b>$2</b>')
            .replace(/(^|[\s(])_(?!\s)([^_\n]+?)_(?=$|[\s).,!?:;])/g, '$1<i>$2</i>')
            .replace(/(^|[\s(])~(?!\s)([^~\n]+?)~(?=$|[\s).,!?:;])/g, '$1<s>$2</s>')
            .replace(/(https?:\/\/[^\s<]+)/g, '<span class="wa-link">$1</span>');
        return String(text || '').split('\n').map(l => l.startsWith('&gt; ') || l.startsWith('> ')
            ? `<div class="wa-quote">${fmt(l.replace(/^>\s?/, ''))}</div>` : fmt(l) + '<br>').join('').replace(/<br>$/, '');
    }
    function paintWhatsApp() {
        if (!lastPreview) return;
        const text = lastPreview.whatsApp || '';
        const time = new Date().toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });
        const stamp = `<span class="wa-time">${H(time)} <i class="bi bi-check2-all"></i></span>`;
        const pic = img.mode !== 'none' && (img.dataUrl || img.url) ? `<img class="wa-img" src="${H(img.dataUrl || img.url)}" alt="" />` : '';
        const split = pic && text.length > CAPTION;
        $('#cwWaBubble').html(split ? `<div class="wa-text">${waHtml(text)}</div>${stamp}` : `${pic}<div class="wa-text">${text ? waHtml(text) : '<span class="text-muted">(no text)</span>'}</div>${stamp}`);
        $('#cwWaBubble2').toggleClass('d-none', !split).html(split ? pic + stamp : '');
    }

    // ── preview ──
    function designOut() {
        const d = composer.getDesign();
        if (waOwn) d.whatsAppText = $('#cwWaText').val();   // kept even when the channel is Email only, for a later WhatsApp copy
        return d;
    }
    function fields(extra) {
        return Object.assign({
            __RequestVerificationToken: token(), campaignId: FORM.campaignId || 0, name: $('#cwName').val().trim(), audienceType: type, channel,
            templateId: templateId || '', sendBranchId: $('#cwBranch').val() || '', subject: $('#cwSubject').val(),
            designJson: JSON.stringify(designOut()), filterJson: JSON.stringify(currentFilter()), imagePlacement: placement
        }, extra || {});
    }
    /** multipart form with the picture (new upload, or the saved one by its campaign). */
    function formData(extra) {
        const fd = new FormData();
        Object.entries(fields(extra)).forEach(([k, v]) => { if (v !== undefined && v !== null) fd.append(k, v); });
        if (img.mode === 'new') { fd.append('imageAction', 'set'); fd.append('image', img.blob, img.name); }
        else if (img.mode === 'saved') { fd.append('imageAction', FORM.campaignId && img.from === FORM.campaignId ? 'keep' : 'copy'); fd.append('imageFrom', img.from); }
        else fd.append('imageAction', 'remove');
        return fd;
    }
    const postForm = (url, fd) => $.ajax({ url, type: 'POST', data: fd, processData: false, contentType: false });

    function changed() { clearTimeout(tPrev); tPrev = setTimeout(preview, 450); }
    let prevSeq = 0;
    function preview() {
        const seq = ++prevSeq;
        $.post(URL.preview, fields({ asNames, imagePlacement: img.mode !== 'none' ? placement : '' })).done(r => {
            if (seq !== prevSeq) return;
            lastPreview = r;
            $('#cwPrevSubject').text(r.subject || '(no subject)');
            const pic = img.dataUrl || img.url || '';
            $('#cwFrame').attr('srcdoc', pic ? r.html.split('cid:campaign-image').join(pic) : r.html);
            $('#cwPrevWarn').toggleClass('d-none', !r.warning).text(r.warning || '');
            if (!waOwn) $('#cwWaText').val(r.whatsAppAuto || '');
            waCount(); paintWhatsApp(); summary(); progress();
        });
    }
    function showTab(t) {
        tab = t;
        $('.cw-tab').removeClass('active').attr('aria-selected', 'false').filter(`[data-tab="${t}"]`).addClass('active').attr('aria-selected', 'true');
        $('.cw-pane').hide().filter(`[data-pane="${t}"]`).show();
        $('.cw-device').toggle(t === 'email');
    }
    $('#cwTabs').on('click', '.cw-tab', function () { showTab(this.dataset.tab); });
    $('[data-names]').on('click', function () { $('[data-names]').removeClass('active'); $(this).addClass('active'); asNames = this.dataset.names === '1'; preview(); });
    $('[data-device]').on('click', function () { $('[data-device]').removeClass('active'); $(this).addClass('active'); $('#cwFrame').toggleClass('mobile', this.dataset.device === 'mobile'); });

    // step header: which steps are complete
    function progress() {
        const done = {
            1: !!$('#cwName').val().trim() && !!$('#cwBranch').val(),
            2: counts.reachable > 0,
            3: (!hasEmail() || !!$('#cwSubject').val().trim()) && !!lastPreview && (!hasWa() || !!(lastPreview.whatsApp || '').trim()),
            4: !$('#cwLater').is(':checked') || !!$('#cwAt').val()
        };
        $('#cwProgress li').each(function () { $(this).toggleClass('done', !!done[this.dataset.step]); });
    }
    $('#cwName, #cwAt').on('input change', progress);
    // highlight the step being worked on
    if ('IntersectionObserver' in window) {
        const io = new IntersectionObserver(es => es.forEach(e => { if (e.isIntersecting) $('#cwProgress li').removeClass('on').filter(`[data-step="${e.target.dataset.step}"]`).addClass('on'); }),
            { rootMargin: '-40% 0px -55% 0px' });
        document.querySelectorAll('section.cw-card[data-step]').forEach(s => io.observe(s));
    }
    $('#cwProgress').on('click', 'li', function () { document.querySelector(`section.cw-card[data-step="${this.dataset.step}"]`)?.scrollIntoView({ behavior: 'smooth', block: 'start' }); });

    // ── test ──
    $('#cwTest').on('click', function () {
        const email = hasEmail() ? $('#cwTestEmail').val().trim() : '', phone = hasWa() ? $('#cwTestPhone').val().trim() : '';
        $('#cwTestResult').empty();
        if (!email && !phone) { $('#cwTestResult').html(`<span class="text-danger">Enter ${hasEmail() && hasWa() ? 'an email address or a mobile number' : hasWa() ? 'a mobile number' : 'an email address'}.</span>`); return; }
        if (email && !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) { $('#cwTestResult').html('<span class="text-danger">Enter a valid email address.</span>'); $('#cwTestEmail').trigger('focus'); return; }
        if (phone && phone.replace(/\D/g, '').length < 7) { $('#cwTestResult').html('<span class="text-danger">Enter a valid mobile number.</span>'); $('#cwTestPhone').trigger('focus'); return; }
        const $b = $(this).prop('disabled', true).html('<span class="spinner-border spinner-border-sm me-1"></span>Sending...');
        postForm(URL.test, formData({ testEmail: email, testPhone: phone }))
            .done(r => $('#cwTestResult').html(`<span class="${r.success ? 'text-success' : 'text-danger'}"><i class="bi ${r.success ? 'bi-check-circle' : 'bi-x-circle'} me-1"></i>${H(r.message)}</span>`))
            .fail(() => $('#cwTestResult').html('<span class="text-danger">The test could not be sent.</span>'))
            .always(() => $b.prop('disabled', false).html('<i class="bi bi-send me-1"></i>Send test'));
    });

    // ── save / send ──
    function check(action) {
        clearErrors();
        if (!$('#cwName').val().trim()) return markError('name', 'Give the campaign a name.'), false;
        if (action === 'draft') return true;
        if (hasEmail() && !$('#cwSubject').val().trim()) return markError('subject', 'Enter the subject line of the email.'), false;
        if (mode === 'PICK' && !picked.size) return markError('people', 'Choose at least one person.'), false;
        if (hasWa() && !$('#cwWaText').val().trim()) return markError('whatsapp', 'The WhatsApp message is empty.'), false;
        if (hasWa() && $('#cwWaText').val().length > WA_MAX) return markError('whatsapp', `WhatsApp allows ${n(WA_MAX)} characters. Shorten the message.`), false;
        if (action === 'schedule') {
            const at = $('#cwAt').val();
            if (!at) return markError('schedule', 'Choose the date and time to send.'), false;
            if (new Date(at) < new Date(Date.now() + 60000)) return markError('schedule', 'Choose a time in the future.'), false;
        }
        if (counts.reachable === 0) return markError('people', 'Nobody in this selection can get the campaign on the chosen channel.'), false;
        return true;
    }
    function save(action) {
        const extra = { action };
        if (action === 'schedule') extra.scheduledAt = $('#cwAt').val();
        const $btns = $('#cwSend, #cwDraft').prop('disabled', true);
        const $s = $('#cwSend'), label = $s.html();
        if (action !== 'draft') $s.html('<span class="spinner-border spinner-border-sm me-1"></span>' + (action === 'schedule' ? 'Scheduling...' : 'Sending...'));
        postForm(URL.save, formData(extra))
            .done(r => { if (r.success) location.href = r.url; else { markError(r.field, r.message); $s.html(label); } })
            .fail(() => { $('#cwError').text('The campaign could not be saved. Please try again.').removeClass('d-none'); $s.html(label); })
            .always(() => $btns.prop('disabled', false));
    }
    $('#cwDraft').on('click', () => { if (check('draft')) save('draft'); });
    $('#cwSend').on('click', function () {
        const later = $('#cwLater').is(':checked');
        if (!check(later ? 'schedule' : 'send')) return;
        const who = `${n(counts.reachable)} ${counts.reachable === 1 ? aud().single.toLowerCase() : aud().name.toLowerCase()}`;
        const what = [hasEmail() ? `${n(counts.emailReachable)} email(s)` : null, hasWa() ? `${n(counts.whatsAppReachable)} WhatsApp message(s)` : null].filter(Boolean).join(' and ');
        const when = later ? new Date($('#cwAt').val()).toLocaleString([], { dateStyle: 'medium', timeStyle: 'short' }) : null;
        const html = `<div class="text-start small">${H(what)} to ${H(who)}${when ? ' on <strong>' + H(when) + '</strong>' : ', starting now'}.`
            + (img.mode !== 'none' ? '<br>With the picture.' : '') + (later ? '' : '<br><br>Messages already sent cannot be recalled.') + '</div>';
        if (window.Swal) Swal.fire({ title: later ? 'Schedule this campaign?' : 'Send this campaign?', html, icon: 'question', showCancelButton: true,
            confirmButtonText: later ? 'Schedule' : 'Send now', confirmButtonColor: '#644098' })
            .then(r => { if (r.isConfirmed) save(later ? 'schedule' : 'send'); });
        else if (confirm(`${what} to ${who}?`)) save(later ? 'schedule' : 'send');
    });

    // ── start ──
    $.get(URL.options).done(o => {
        options = o;
        $('#cwBranch').html(o.branches.map(b => `<option value="${b.id}">${H(b.name)}${b.isHo ? ' (Head Office)' : ''}</option>`).join(''))
            .val(String(FORM.sendBranchId || o.currentBranchId)).prop('disabled', !o.canChooseBranch);
        $('.f-branch').append(o.branches.map(b => `<option value="${b.id}">${H(b.name)}</option>`).join(''));
        $('.f-role').append(o.roles.map(r => `<option value="${r.id}">${H(r.name)}</option>`).join(''));
        $('.f-speciality').append(o.specialities.map(s => `<option value="${s.id}">${H(s.name)}</option>`).join(''));
        // a saved draft / copy: put its filter back
        if (mode === 'FILTER') {
            const $p = $('#cwFilter' + type);
            $p.find('.f-branch').val(filter.branchId || ''); $p.find('.f-gender').val(filter.gender || '');
            $p.find('.f-agefrom').val(filter.ageFrom ?? ''); $p.find('.f-ageto').val(filter.ageTo ?? '');
            $p.find('.f-visitfrom').val((filter.visitFrom || '').substring(0, 10)); $p.find('.f-visitto').val((filter.visitTo || '').substring(0, 10));
            $p.find('.f-regfrom').val((filter.registeredFrom || '').substring(0, 10)); $p.find('.f-regto').val((filter.registeredTo || '').substring(0, 10));
            $p.find('.f-role').val(filter.roleId || ''); $p.find('.f-speciality').val(filter.specialityId || ''); $p.find('.f-kind').val(filter.doctorKind || '');
        }
        paintAccounts();
        count(); preview();
    });
    setWaMode(waOwn, waOwn ? design.whatsAppText : null);
    selectType(type, true);
    selectMode(mode);
    selectChannel(channel);
    paintImage();
    loadSavedImage();
    if (mode === 'PICK' && (filter.ids || []).length) {
        // a saved draft / copy: show the chosen people by name (looked up in chunks)
        filter.ids.forEach(id => picked.set(id, { id }));
        renderPicked();
        for (let i = 0; i < filter.ids.length; i += 200)
            $.get(URL.search, { audienceType: type, channel, ids: filter.ids.slice(i, i + 200).join(',') }).done(r => { (r.results || []).forEach(pickPerson); renderPicked(); });
    }
    if (qs.get('template')) useTemplate(qs.get('template'));
})();
