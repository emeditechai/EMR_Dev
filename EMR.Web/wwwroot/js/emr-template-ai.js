/* EMR Templates (Create / Edit / Copy): per field "Voice" and "AI role" (SQLScripts/2713, DOCTOR_AI_VOICE_PLAN.md).
   Voice   - the doctor may dictate into the field in the EMR consultation (local Whisper on the server).
   AI role - what the field holds for the Doctor AI assistant; Auto works it out from the field's name and section.
   The controls are added to every field row of the canvas - the rendered ones and the ones added or moved later - so
   the designer's own scripts stay as they are. Values post as Sections[s].Fields[f].VoiceEnabled / .AiRole. */
$(function () {
    'use strict';
    const form = document.getElementById('templateForm');
    const canvas = document.getElementById('sectionsContainer');
    if (!form || !canvas) return;

    const VOICE_TYPES = ['Text', 'TextArea', 'RichText'];
    const ROLE_TYPES = ['Text', 'TextArea', 'RichText', 'Select', 'MultiSelect'];
    const ROLES = [['', 'Auto'], ['COMPLAINT', 'Complaint'], ['HISTORY', 'History'], ['EXAM', 'Examination'], ['DIAGNOSIS', 'Diagnosis'],
                   ['ADVICE', 'Advice / plan'], ['NONE', 'Not for AI']];
    const ROLE_NAME = Object.fromEntries(ROLES.concat([['INVESTIGATION', 'Investigations'], ['MEDICATION', 'Medications']]));
    // the same words as EMR.Api EmrAiRoles (first hit wins): field name first, then the section's name
    const BY_NAME = [
        ['COMPLAINT', ['complaint', 'presenting', 'c/o', 'reason for visit']],
        ['DIAGNOSIS', ['diagnos', 'impression', 'assessment', 'icd']],
        ['ADVICE', ['advice', 'advise', 'plan', 'instruction', 'follow', 'diet', 'counsel', 'remark', 'note']],
        ['EXAM', ['exam', 'finding', 'systemic', 'general', 'cvs', 'respiratory', 'abdomen', 'cns', 'local', 'vital', 'sign']],
        ['HISTORY', ['history', 'illness', 'symptom', 'duration', 'episode', 'onset', 'allerg', 'habit', 'smok', 'alcohol', 'social', 'family', 'occupation']]
    ];
    const byWords = t => { const n = String(t || '').toLowerCase(); if (!n) return null; for (const [r, w] of BY_NAME) if (w.some(x => n.includes(x))) return r; return null; };
    const typeOf = row => row.dataset.fieldType || row.querySelector('.field-type-hidden-val')?.value || 'Text';
    function autoRole(row) {
        const t = typeOf(row);
        if (t === 'Investigation') return 'INVESTIGATION';
        if (t === 'Medication') return 'MEDICATION';
        if (!ROLE_TYPES.includes(t)) return 'NONE';
        const sec = row.closest('.section-card')?.querySelector('.section-name-input')?.value;
        return byWords(row.querySelector('.field-name-input')?.value) || byWords(sec) || 'NONE';
    }

    // ── one field row ─────────────────────────────────────────────────────────────────────────────────────────
    function enhance(row, init) {
        if (row.querySelector(':scope .eta-tools')) return;
        const type = typeOf(row);
        const canVoice = VOICE_TYPES.includes(type), canRole = ROLE_TYPES.includes(type);
        const tools = document.createElement('div');
        tools.className = 'eta-tools';
        tools.innerHTML =
            (canVoice ? `<button type="button" class="eta-voice" aria-pressed="false"><i class="bi bi-mic"></i><span>Voice</span></button>` : '')
          + (canRole ? `<label class="eta-role" title="AI role: what this field holds for the Doctor AI assistant">
                            <i class="bi bi-stars"></i><select class="eta-role-select" aria-label="AI role">${ROLES.map(([v, t]) => `<option value="${v}">${t}</option>`).join('')}</select></label>` : '')
          + `<input type="hidden" class="eta-voice-val" value="false" /><input type="hidden" class="eta-role-val" value="" />`;
        // a column of its own, before the "Required" column - inside that narrow column it pushed Required and the
        // remove button out of the card. Investigation / Medication rows have no visible controls: inputs only.
        const reqCol = row.querySelector('.field-required-checkbox')?.closest('.form-check')?.parentElement;
        if (!canVoice && !canRole) {
            tools.hidden = true;
            row.appendChild(tools);
        } else if (row.classList.contains('row') && reqCol && reqCol.parentElement === row) {
            const col = document.createElement('div');
            col.className = 'col-auto eta-col';
            col.appendChild(tools);
            row.insertBefore(col, reqCol);
            row.classList.add('eta-row');
            // the options column holds only a hidden box unless the field is a Select (fixed per field type)
            const opts = row.querySelector(':scope > .col-md-3');
            if (opts && !opts.querySelector('input:not([type="hidden"]):not(.d-none), textarea, select')) opts.classList.add('eta-spare');
        } else {
            const anchor = row.querySelector('.field-required-checkbox')?.closest('.form-check') || row.querySelector('.btn-remove-field');
            if (anchor) anchor.parentNode.insertBefore(tools, anchor); else row.appendChild(tools);
        }
        setVoice(row, !!(init && init.v) && canVoice);
        const sel = tools.querySelector('.eta-role-select');
        if (sel) { sel.value = (init && init.r && ROLE_NAME[init.r] && init.r !== 'INVESTIGATION' && init.r !== 'MEDICATION') ? init.r : ''; }
        syncRole(row);
    }
    function setVoice(row, on) {
        const b = row.querySelector('.eta-voice'), v = row.querySelector('.eta-voice-val');
        if (v) v.value = on && b ? 'true' : 'false';
        if (!b) return;
        b.setAttribute('aria-pressed', String(!!on));
        b.querySelector('i').className = on ? 'bi bi-mic-fill' : 'bi bi-mic';
        b.querySelector('span').textContent = on ? 'Voice on' : 'Voice';
        b.title = on ? 'Voice dictation is on: the doctor can speak into this field. Click to switch off.'
                     : 'Voice dictation is off. Click to let the doctor speak into this field.';
    }
    // the Auto option shows what Auto means for this field ("Auto · Complaint")
    function syncRole(row) {
        const sel = row.querySelector('.eta-role-select'), val = row.querySelector('.eta-role-val');
        if (val) val.value = sel ? sel.value : '';
        if (!sel) return;
        sel.options[0].textContent = 'Auto · ' + (ROLE_NAME[autoRole(row)] || 'Not for AI');
        sel.closest('.eta-role').classList.toggle('set', sel.value !== '');
    }

    // ── a section: "Voice on all text fields" ────────────────────────────────────────────────────────────────
    function enhanceSection(card) {
        if (card.querySelector(':scope > .card-header .eta-voice-all')) return;
        const del = card.querySelector(':scope > .card-header .btn-remove-section');
        if (!del) return;
        const b = document.createElement('button');
        b.type = 'button'; b.className = 'eta-voice-all';
        b.innerHTML = '<i class="bi bi-mic"></i><span>Voice on all text fields</span>';
        b.title = 'Switch voice dictation on (or off) for every text field of this section';
        del.parentNode.insertBefore(b, del);
        syncSection(card);
    }
    const voiceRows = card => [...card.querySelectorAll('.field-row')].filter(r => r.querySelector('.eta-voice'));
    function syncSection(card) {
        const b = card.querySelector(':scope > .card-header .eta-voice-all'); if (!b) return;
        const rows = voiceRows(card), allOn = rows.length > 0 && rows.every(r => r.querySelector('.eta-voice-val').value === 'true');
        b.hidden = rows.length === 0;
        b.classList.toggle('on', allOn);
        const text = allOn ? 'Voice on all · switch off' : 'Voice on all text fields', span = b.querySelector('span');
        if (span.textContent !== text) span.textContent = text;   // only on a change: the observer below watches the canvas
    }

    // ── wiring ───────────────────────────────────────────────────────────────────────────────────────────────
    canvas.addEventListener('click', e => {
        const v = e.target.closest('.eta-voice');
        if (v) {
            e.stopPropagation();
            const row = v.closest('.field-row');
            setVoice(row, row.querySelector('.eta-voice-val').value !== 'true');
            syncSection(row.closest('.section-card'));
            return;
        }
        const all = e.target.closest('.eta-voice-all');
        if (all) {
            e.stopPropagation();
            const card = all.closest('.section-card'), rows = voiceRows(card);
            const turnOn = !rows.every(r => r.querySelector('.eta-voice-val').value === 'true');
            rows.forEach(r => setVoice(r, turnOn));
            syncSection(card);
        }
    });
    canvas.addEventListener('change', e => { if (e.target.matches('.eta-role-select')) syncRole(e.target.closest('.field-row')); });
    canvas.addEventListener('input', e => {
        if (e.target.matches('.field-name-input')) syncRole(e.target.closest('.field-row'));
        else if (e.target.matches('.section-name-input')) e.target.closest('.section-card')?.querySelectorAll('.field-row').forEach(syncRole);
    });

    // one line above the canvas: what the two controls mean
    const legend = document.createElement('div');
    legend.className = 'eta-legend';
    legend.innerHTML = '<span><i class="bi bi-mic-fill"></i><b>Voice</b> the doctor can speak into the field in the EMR consultation</span>'
        + '<span><i class="bi bi-stars"></i><b>AI role</b> what the field holds for the Doctor AI assistant · Auto suits most fields</span>';
    canvas.parentNode.insertBefore(legend, canvas);

    // the rows on the page now: the saved values, in page order (Edit and Copy render Model.Sections in order)
    const init = (window.EmrTemplateAi && window.EmrTemplateAi.init) || [];
    canvas.querySelectorAll(':scope > .section-card').forEach((card, s) => {
        card.querySelectorAll('.fields-container > .field-row').forEach((row, f) => enhance(row, (init[s] || [])[f]));
        enhanceSection(card);
    });
    // rows and sections added or moved later
    new MutationObserver(() => {
        canvas.querySelectorAll('.section-card').forEach(card => {
            card.querySelectorAll('.field-row').forEach(row => enhance(row, null));
            enhanceSection(card);
            syncSection(card);
        });
    }).observe(canvas, { childList: true, subtree: true });

    // on save: name the two values after the row's current position (the designer renumbers rows as they move)
    $(form).on('submit', function () {
        canvas.querySelectorAll('.field-row').forEach(row => {
            const m = /^(Sections\[\d+\]\.Fields\[\d+\]\.)FieldName$/.exec(row.querySelector('.field-name-input')?.getAttribute('name') || '');
            const v = row.querySelector('.eta-voice-val'), r = row.querySelector('.eta-role-val');
            if (!v || !r) return;
            if (m) { v.name = m[1] + 'VoiceEnabled'; r.name = m[1] + 'AiRole'; } else { v.removeAttribute('name'); r.removeAttribute('name'); }
        });
    });
});
