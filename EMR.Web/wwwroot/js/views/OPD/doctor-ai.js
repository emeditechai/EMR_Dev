/* ============================================================================================================
   Voice dictation + Doctor AI assistant for the EMR consultation popup of the Doctor Dashboard
   (DOCTOR_AI_VOICE_PLAN.md). Everything runs on the hospital's own server, in its one AI server (EMR.AiServer, an
   MCP server): speech and the language model. Suggestions run as a job the popup checks every second; the
   diagnoses show as soon as they are written.

   - Voice: a mic in every field whose template field has Voice on (EMR Templates). Speak; each phrase is written at
     the cursor about a second after a pause. Esc or the mic stops. English / Hindi-Hinglish / Bengali (Hindi and
     Bengali are written in English, with what was heard shown underneath to check).
   - Doctor AI (Hospital Settings > OPD): red flags from vitals / allergies / duplicates, "Your usual" from the
     doctor's own past visits, and "Suggest" - diagnoses, tests and medicines matched to the EMR masters, one click
     to add. Suggestions only: nothing is added without a click. Silent when switched off or not set up.

   DoctorDashboard.js calls DoctorAi.attach(data) after the popup opens.
   ============================================================================================================ */
(function () {
    'use strict';

    const MODAL = '#emrConsultationModal';
    const WORKLET = '/js/views/OPD/doctor-ai-worklet.js';
    const LANGS = [
        { code: 'en', label: 'English', short: 'EN' },
        { code: 'hi', label: 'Hindi / Hinglish', short: 'हि' },
        { code: 'bn', label: 'Bengali', short: 'বা' }
    ];
    const ROLE_TEXT = ['COMPLAINT', 'HISTORY', 'EXAM', 'DIAGNOSIS', 'ADVICE'];

    const S = {
        data: null, ctx: null, opd: 0, doctor: 0, fields: [], byId: {},
        rec: null, lang: localStorage.getItem('emrVoiceLang') || 'en',
        habitsTimer: null, flagsTimer: null, observer: null, logId: null, suggesting: false
    };

    // ── helpers ──────────────────────────────────────────────────────────────────────────────────────────────
    const esc = v => String(v ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
    // the languages the branch's voice engine understands (Lite AI: no Bengali)
    const langs = () => { const l = LANGS.filter(x => !S.ctx?.voiceLanguages?.length || S.ctx.voiceLanguages.includes(x.code)); return l.length ? l : LANGS; };
    const token = () => document.querySelector('input[name="__RequestVerificationToken"]')?.value || '';
    const $modal = () => $(MODAL);

    async function getJson(url) {
        try {
            const r = await fetch(url, { headers: { 'X-Requested-With': 'XMLHttpRequest', 'Accept': 'application/json' } });
            return await r.json();
        } catch { return { success: false, message: 'The assistant is not reachable right now.' }; }
    }

    async function postJson(url, body) {
        try {
            const r = await fetch(url, {
                method: 'POST',
                headers: { 'Content-Type': 'application/json', 'RequestVerificationToken': token(), 'X-Requested-With': 'XMLHttpRequest', 'Accept': 'application/json' },
                body: JSON.stringify(body)
            });
            return await r.json();
        } catch { return { success: false, message: 'The assistant is not reachable right now.' }; }
    }

    async function postForm(url, form) {
        try {
            const r = await fetch(url, {
                method: 'POST', body: form,
                headers: { 'RequestVerificationToken': token(), 'X-Requested-With': 'XMLHttpRequest', 'Accept': 'application/json' }
            });
            return await r.json();
        } catch { return { success: false, message: 'Voice dictation is not reachable right now.' }; }
    }

    // ── attach / detach ──────────────────────────────────────────────────────────────────────────────────────
    function attach(data) {
        detach();
        S.data = data;
        S.opd = parseInt($('#emrOPDServiceId').val(), 10) || 0;
        S.doctor = parseInt($('#emrDoctorId').val(), 10) || 0;
        S.fields = [];
        S.byId = {};
        (data?.template?.sections || []).forEach(sec => (sec.fields || []).forEach(f => {
            const def = {
                id: f.fieldId, name: f.fieldName, type: f.fieldType, section: sec.sectionName,
                voice: !!f.voiceEnabled && ['Text', 'TextArea', 'RichText'].includes(f.fieldType),
                role: (f.aiRole || 'NONE').toUpperCase()
            };
            S.fields.push(def);
            S.byId[f.fieldId] = def;
        }));
        if (!S.opd || !S.fields.length) return;
        loadContext();
    }

    function detach() {
        stopRecording();
        clearTimeout(S.habitsTimer);
        clearTimeout(S.flagsTimer);
        S.observer?.disconnect();
        S.observer = null;
        document.removeEventListener('keydown', onKey, true);
        $(window).off('.dai');
        $modal().off('.dai');
        $('.dai-mic, .dai-voice-status, .dai-heard, .dai-pill, .dai-panel, .dai-flags').remove();
        $modal().find('.modal-dialog').removeClass('dai-wide');
        $modal().find('.modal-body').removeClass('dai-body-shift');
        S.ctx = null;
        S.logId = null;
    }

    async function loadContext() {
        const opd = S.opd;
        const res = await getJson(`/OPD/AiContext?opdServiceId=${opd}&doctorId=${S.doctor}`);
        if (opd !== S.opd || !res?.success || !res.data) return;       // switched off / not set up / popup changed: silent
        S.ctx = res.data;
        if (!langs().some(l => l.code === S.lang)) S.lang = langs()[0].code;
        if (S.ctx.voiceReady) addMics();
        if (S.ctx.enabled) buildAssistant();
        $modal().on('hidden.bs.modal.dai', detach);
    }

    // ── fields of the popup ──────────────────────────────────────────────────────────────────────────────────
    function inputOf(def) {
        return $(`#emrDynamicFieldsCanvas .emr-field-input[data-field-id="${def.id}"]`).first();
    }

    function quillOf(def) {
        const hidden = inputOf(def);
        const editor = hidden.closest('[class*="col-"]').find('.rt-editor-dash')[0];
        return editor ? $(editor).data('pd-quill-instance') : null;
    }

    function valueOf(def) {
        if (def.type === 'RichText') return (quillOf(def)?.getText() || '').trim();
        const el = inputOf(def);
        if (!el.length) return '';
        if (el.is('select')) {
            const v = el.val();
            return Array.isArray(v) ? v.join(', ') : (v || '');
        }
        if (el.attr('type') === 'checkbox') return '';
        return String(el.val() || '').trim();
    }

    function listOf(type) {
        const out = [];
        $(`#emrDynamicFieldsCanvas .field-row[data-field-type="${type}"] .selected-item-tag`).each(function () {
            const id = parseInt($(this).attr('data-item-id'), 10);
            out.push({ id: isNaN(id) ? null : id, name: $(this).attr('data-item-text') || '' });
        });
        return out;
    }

    function vital(id) {
        const t = ($(id).text() || '').trim();
        return t && !/^-+(\/-+)?$/.test(t) ? t : null;
    }

    function visit() {
        const byRole = r => S.fields.filter(f => f.role === r).map(valueOf).filter(Boolean).join('. ');
        const med = $('#emrDynamicFieldsCanvas .field-row[data-field-type="Medication"]').first();
        return {
            opdServiceId: S.opd, doctorId: S.doctor,
            complaint: byRole('COMPLAINT'), history: byRole('HISTORY'), exam: byRole('EXAM'),
            diagnosis: byRole('DIAGNOSIS'), advice: byRole('ADVICE'),
            vitals: { bp: vital('#vitalBP'), pulse: vital('#vitalPulse'), temp: vital('#vitalTemp'), spO2: vital('#vitalSpO2'), weight: vital('#vitalWeight'), glucose: vital('#vitalGlucose') },
            tests: listOf('Investigation'), medicines: listOf('Medication'),
            timingOptions: med.length ? (med.data('proc-opts') || []) : []
        };
    }

    // ═════════════════════════════════════════════════════════════════════════════════════════════════════════
    //  VOICE
    // ═════════════════════════════════════════════════════════════════════════════════════════════════════════
    function addMics() {
        S.fields.filter(f => f.voice).forEach(def => {
            const el = inputOf(def);
            if (!el.length) return;
            const col = el.closest('[class*="col-"]');
            const label = col.children('label.form-label').first();
            if (!label.length || label.find('.dai-mic').length) return;
            label.addClass('dai-label');
            const btn = $(`<button type="button" class="dai-mic" aria-pressed="false" title="Dictate into ${esc(def.name)} (Alt+M)" aria-label="Dictate into ${esc(def.name)}">
                             <i class="bi bi-mic-fill"></i></button>`);
            btn.on('click', e => { e.preventDefault(); toggleRecording(def); });
            label.append(btn);
        });

        // Alt+M: dictate into the voice field that has the focus; Esc: stop (before Bootstrap closes the popup)
        document.addEventListener('keydown', onKey, true);
    }

    function onKey(e) {
        if (!$modal().hasClass('show')) return;
        if (e.key === 'Escape' && S.rec) {
            e.preventDefault();
            e.stopPropagation();
            stopRecording();
            return;
        }
        if (e.altKey && (e.key === 'm' || e.key === 'M' || e.code === 'KeyM')) {
            const focused = $(document.activeElement);
            const id = focused.attr('data-field-id') || focused.closest('[class*="col-"]').find('.emr-field-input').attr('data-field-id');
            const def = id ? S.byId[id] : null;
            if (def?.voice) { e.preventDefault(); toggleRecording(def); }
        }
    }

    function toggleRecording(def) {
        if (S.rec && S.rec.def.id === def.id) { stopRecording(); return; }
        stopRecording();
        startRecording(def);
    }

    function statusOf(def) {
        const col = inputOf(def).closest('[class*="col-"]');
        let st = col.children('.dai-voice-status');
        if (st.hasClass('is-error')) { st.remove(); st = $(); }
        if (!st.length) {
            st = $(`<div class="dai-voice-status" role="status" aria-live="polite">
                      <span class="dai-dot"></span>
                      <span class="dai-state">Starting…</span>
                      <span class="dai-level" aria-hidden="true"><i></i><i></i><i></i><i></i><i></i></span>
                      <span class="dai-time">0:00</span>
                      <button type="button" class="dai-lang" title="Language you speak"></button>
                      <span class="dai-msg"></span>
                      <button type="button" class="dai-stop" title="Stop (Esc)"><i class="bi bi-stop-circle-fill"></i> Stop</button>
                    </div>`);
            st.find('.dai-stop').on('click', stopRecording);
            st.find('.dai-lang').on('click', () => {
                const all = langs(), i = all.findIndex(l => l.code === S.lang);
                S.lang = all[(i + 1) % all.length].code;
                localStorage.setItem('emrVoiceLang', S.lang);
                paintLang(st);
            });
            col.append(st);
        }
        paintLang(st);
        return st;
    }

    function paintLang(st) {
        const l = LANGS.find(x => x.code === S.lang) || LANGS[0];
        st.find('.dai-lang').html(`<i class="bi bi-translate"></i> ${esc(l.label)}`).attr('title', 'Language you speak - click to change');
    }

    async function startRecording(def) {
        const btn = inputOf(def).closest('[class*="col-"]').find('.dai-mic');
        const st = statusOf(def);
        const setState = (text, kind) => {
            st.find('.dai-state').text(text);
            st.attr('data-kind', kind || '');
        };
        if (!navigator.mediaDevices?.getUserMedia) {
            voiceError(st, 'Voice needs a secure (https) page and a microphone.');
            return;
        }
        const rec = { def, btn, st, queue: Promise.resolve(), pending: 0, started: Date.now(), lastSpeech: Date.now(), stopped: false };
        S.rec = rec;
        btn.addClass('is-recording').attr('aria-pressed', 'true');
        st.removeClass('is-idle').addClass('is-live');
        setState('Listening', 'live');
        st.find('.dai-msg').text('');
        rec.timer = setInterval(() => {
            const s = Math.floor((Date.now() - rec.started) / 1000);
            st.find('.dai-time').text(`${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`);
            if (Date.now() - rec.lastSpeech > 45000 && !rec.pending) {     // 45 s of silence: stop, the doctor moved on
                stopRecording();
                st.find('.dai-msg').text('Stopped - nothing heard for a while.');
            }
        }, 500);
        try {
            rec.capture = await openMic(
                level => {
                    const bars = st.find('.dai-level i');
                    bars.each((i, b) => b.classList.toggle('on', level > (i + 1) / 6));
                },
                samples => onPhrase(rec, samples),
                () => { rec.lastSpeech = Date.now(); });
            if (rec.stopped) rec.capture.close();
        } catch (err) {
            const denied = err && (err.name === 'NotAllowedError' || err.name === 'SecurityError');
            rec.failed = denied ? 'Microphone blocked - allow it from the address bar, then try again.' : 'No microphone was found.';
            stopRecording();
        }
    }

    // the status line becomes one dismissible error line under the field
    function voiceError(st, message) {
        st.removeClass('is-live is-writing').addClass('is-error').attr('data-kind', 'error')
            .html(`<i class="bi bi-exclamation-circle-fill"></i><span>${esc(message)}</span><button type="button" aria-label="Hide">&times;</button>`);
        st.find('button').on('click', () => st.remove());
    }

    function stopRecording() {
        const rec = S.rec;
        if (!rec) return;
        S.rec = null;
        rec.stopped = true;
        clearInterval(rec.timer);
        rec.capture?.flush();
        rec.capture?.close();
        rec.btn.removeClass('is-recording').attr('aria-pressed', 'false');
        rec.st.removeClass('is-live');
        rec.st.find('.dai-level i').removeClass('on');
        if (rec.failed) { voiceError(rec.st, rec.failed); return; }
        rec.queue.then(() => {
            if (rec.pending) return;
            if (rec.error) voiceError(rec.st, rec.error);
            else rec.st.remove();
        });
    }

    // One phrase: to WAV, to the server, written into the field - in the order spoken.
    function onPhrase(rec, samples) {
        rec.pending++;
        const wav = encodeWav(samples);
        const st = rec.st;
        st.addClass('is-writing');
        st.find('.dai-msg').text('Writing…');
        const lang = S.lang;
        const def = rec.def;
        const prompt = def.name;
        const send = (async () => {
            const form = new FormData();
            form.append('audio', new Blob([wav], { type: 'audio/wav' }), 'phrase.wav');
            form.append('language', lang);
            form.append('prompt', prompt);
            return postForm('/OPD/AiTranscribe', form);
        })();
        rec.queue = rec.queue.then(async () => {
            const res = await send;
            rec.pending--;
            if (!rec.pending) { st.removeClass('is-writing'); st.find('.dai-msg').text(''); }
            if (!res?.success) {
                const message = res?.message || 'This phrase could not be written.';
                if (/busy|again/i.test(message) && !rec.stopped) { st.find('.dai-msg').text(message); return; }   // passing: keep listening
                rec.error = message;
                if (rec.stopped) voiceError(st, message); else stopRecording();
                return;
            }
            const text = (res.data?.text || '').trim();
            if (text) {
                insertText(def, text);
                if (res.data.heard && res.data.heard !== text) showHeard(def, res.data.heard, lang);
            }
        });
    }

    function insertText(def, text) {
        if (def.type === 'RichText') {
            const q = quillOf(def);
            if (!q) return;
            const range = q.getSelection() || { index: Math.max(0, q.getLength() - 1) };
            const before = range.index > 0 ? q.getText(range.index - 1, 1) : '';
            const chunk = (before && !/\s/.test(before) ? ' ' : '') + text;
            q.insertText(range.index, chunk, 'user');
            q.setSelection(range.index + chunk.length, 0);
            return;
        }
        const el = inputOf(def)[0];
        if (!el) return;
        const v = el.value || '';
        const focused = document.activeElement === el;
        const start = focused ? el.selectionStart : v.length;
        const end = focused ? el.selectionEnd : v.length;
        const before = v.slice(0, start);
        const sep = before && !/\s$/.test(before) ? ' ' : '';
        const chunk = sep + text;
        el.value = before + chunk + v.slice(end);
        const caret = start + chunk.length;
        if (focused) el.setSelectionRange(caret, caret);
        el.dispatchEvent(new Event('input', { bubbles: true }));
        el.classList.add('dai-just-written');
        setTimeout(() => el.classList.remove('dai-just-written'), 900);
    }

    function showHeard(def, heard, lang) {
        const col = inputOf(def).closest('[class*="col-"]');
        col.children('.dai-heard').remove();
        const l = LANGS.find(x => x.code === lang)?.label || '';
        const line = $(`<div class="dai-heard" title="What the speech engine heard - check the English above">
                          <i class="bi bi-ear"></i><span class="dai-heard-lang">${esc(l)}</span><span class="dai-heard-text">${esc(heard)}</span>
                          <button type="button" aria-label="Hide">&times;</button></div>`);
        line.find('button').on('click', () => line.remove());
        col.append(line);
    }

    // ── microphone → 16 kHz phrases (energy-based pause detection) ───────────────────────────────────────────
    async function openMic(onLevel, onPhraseReady, onSpeech) {
        const stream = await navigator.mediaDevices.getUserMedia({
            audio: { channelCount: 1, echoCancellation: true, noiseSuppression: true, autoGainControl: true }
        });
        let ctx;
        try { ctx = new AudioContext({ sampleRate: 16000 }); } catch { ctx = new AudioContext(); }
        const src = ctx.createMediaStreamSource(stream);
        const sink = ctx.createGain();
        sink.gain.value = 0;
        sink.connect(ctx.destination);
        const ratio = ctx.sampleRate / 16000;

        const FRAME = 320;                    // 20 ms at 16 kHz
        const PRE = 15, HANG = 40, MIN = 18;  // 300 ms before speech, end after 800 ms quiet, at least 360 ms of speech
        const MAX = 16000 * 25;               // at most 25 s per phrase
        let floor = 0.004, speaking = false, quiet = 0, voiced = 0, loud = 0;
        let frame = new Float32Array(FRAME), fn = 0, pre = [], phrase = [], phraseLen = 0, carry = 0;

        const emit = () => {
            if (voiced >= MIN) {
                const keep = phrase.slice(0, Math.max(1, phrase.length - Math.max(0, quiet - 10)));   // trim the trailing quiet
                const out = new Float32Array(keep.reduce((n, f) => n + f.length, 0));
                let o = 0;
                keep.forEach(f => { out.set(f, o); o += f.length; });
                onPhraseReady(out);
            }
            speaking = false; quiet = 0; voiced = 0; loud = 0; phrase = []; phraseLen = 0;
        };

        const onFrame = f => {
            let sum = 0;
            for (let i = 0; i < f.length; i++) sum += f[i] * f[i];
            const rms = Math.sqrt(sum / f.length);
            const threshold = Math.max(0.012, floor * 3.2);
            onLevel(Math.min(1, rms / 0.12));
            if (!speaking) {
                floor = floor * 0.97 + Math.min(rms, 0.05) * 0.03;
                pre.push(f);
                if (pre.length > PRE) pre.shift();
                loud = rms > threshold ? loud + 1 : 0;
                if (loud >= 2) {
                    speaking = true;
                    phrase = pre.slice();
                    phraseLen = phrase.length * FRAME;
                    pre = [];
                    voiced = loud;
                    quiet = 0;
                    onSpeech();
                }
                return;
            }
            phrase.push(f);
            phraseLen += f.length;
            if (rms > threshold * 0.7) { quiet = 0; voiced++; onSpeech(); } else quiet++;
            if (quiet >= HANG || phraseLen >= MAX) emit();
        };

        // resample to 16 kHz (average of the samples in each 1/16000 s) and cut into 20 ms frames
        const onBlock = block => {
            if (ratio === 1) {
                for (let i = 0; i < block.length; i++) {
                    frame[fn++] = block[i];
                    if (fn === FRAME) { onFrame(frame); frame = new Float32Array(FRAME); fn = 0; }
                }
                return;
            }
            let pos = carry;
            while (pos + ratio <= block.length) {
                const a = Math.floor(pos), b = Math.min(block.length, Math.floor(pos + ratio));
                let s = 0;
                for (let i = a; i < b; i++) s += block[i];
                frame[fn++] = b > a ? s / (b - a) : block[a];
                if (fn === FRAME) { onFrame(frame); frame = new Float32Array(FRAME); fn = 0; }
                pos += ratio;
            }
            carry = pos - block.length;
            if (carry < 0) carry = 0;
        };

        let node;
        try {
            await ctx.audioWorklet.addModule(WORKLET);
            node = new AudioWorkletNode(ctx, 'dai-capture');
            node.port.onmessage = e => onBlock(e.data);
        } catch {
            node = ctx.createScriptProcessor(2048, 1, 1);         // browsers without AudioWorklet
            node.onaudioprocess = e => onBlock(e.inputBuffer.getChannelData(0).slice(0));
        }
        src.connect(node);
        node.connect(sink);
        if (ctx.state === 'suspended') await ctx.resume();

        return {
            flush() { if (speaking) emit(); },
            close() {
                try { src.disconnect(); node.disconnect(); } catch { /* gone */ }
                stream.getTracks().forEach(t => t.stop());
                ctx.close().catch(() => { });
            }
        };
    }

    function encodeWav(samples) {
        const buf = new ArrayBuffer(44 + samples.length * 2);
        const v = new DataView(buf);
        const str = (o, s) => { for (let i = 0; i < s.length; i++) v.setUint8(o + i, s.charCodeAt(i)); };
        str(0, 'RIFF'); v.setUint32(4, 36 + samples.length * 2, true); str(8, 'WAVE');
        str(12, 'fmt '); v.setUint32(16, 16, true); v.setUint16(20, 1, true); v.setUint16(22, 1, true);
        v.setUint32(24, 16000, true); v.setUint32(28, 32000, true); v.setUint16(32, 2, true); v.setUint16(34, 16, true);
        str(36, 'data'); v.setUint32(40, samples.length * 2, true);
        let o = 44;
        for (let i = 0; i < samples.length; i++, o += 2) {
            const s = Math.max(-1, Math.min(1, samples[i]));
            v.setInt16(o, s < 0 ? s * 0x8000 : s * 0x7fff, true);
        }
        return buf;
    }

    // ═════════════════════════════════════════════════════════════════════════════════════════════════════════
    //  DOCTOR AI ASSISTANT
    // ═════════════════════════════════════════════════════════════════════════════════════════════════════════
    function buildAssistant() {
        const header = $modal().find('.modal-header').first();
        const pill = $(`<button type="button" class="dai-pill" aria-expanded="false" title="Doctor AI assistant">
                          <i class="bi bi-stars"></i><span>Doctor AI</span><b class="dai-pill-count d-none">0</b></button>`);
        header.find('.btn-close').before(pill);

        const panel = $(`
            <aside class="dai-panel" aria-label="Doctor AI assistant" hidden>
              <div class="dai-panel-head">
                <div><i class="bi bi-stars"></i> Doctor AI assistant
                  <div class="dai-sub">Suggestions only - you examine and decide</div></div>
                <button type="button" class="dai-close" aria-label="Close the assistant"><i class="bi bi-x-lg"></i></button>
              </div>
              <div class="dai-panel-body">
                <section class="dai-sec dai-sec-flags d-none">
                  <h6><i class="bi bi-exclamation-octagon-fill"></i> Red flags</h6>
                  <ul class="dai-flag-list"></ul>
                </section>
                <section class="dai-sec dai-sec-usual">
                  <h6><i class="bi bi-person-check"></i> Your usual <small class="dai-basis"></small></h6>
                  <div class="dai-usual"><div class="dai-empty">Looking at your past visits…</div></div>
                </section>
                <section class="dai-sec dai-sec-ai">
                  <h6><i class="bi bi-cpu"></i> AI suggestions</h6>
                  <button type="button" class="dai-suggest"><i class="bi bi-stars"></i> Suggest from this visit</button>
                  <div class="dai-hint">Write the complaint first; the vitals and what you have prescribed are read too.</div>
                  <div class="dai-ai"></div>
                </section>
              </div>
              <div class="dai-panel-foot">Runs on this hospital's server · <span class="dai-model">${esc(S.ctx.assistantModel || '')}</span></div>
            </aside>`);
        $modal().find('.modal-content').first().append(panel);

        const open = want => {
            const isOpen = want ?? panel.prop('hidden');
            panel.prop('hidden', !isOpen);
            pill.toggleClass('is-open', isOpen).attr('aria-expanded', String(isOpen));
            $modal().find('.modal-dialog').toggleClass('dai-wide', isOpen);
            $modal().find('.modal-body').toggleClass('dai-body-shift', isOpen);
            localStorage.setItem('emrAiPanelOpen', isOpen ? '1' : '0');
            if (isOpen) placePanel();
        };
        pill.on('click', () => open());
        panel.find('.dai-close').on('click', () => open(false));
        panel.find('.dai-suggest').on('click', suggest);
        if (!S.ctx.assistantReady) {
            panel.find('.dai-suggest').prop('disabled', true);
            panel.find('.dai-hint').text('The AI model is not installed on this server yet (Hospital Settings > OPD > AI models).');
        } else {
            // the AI server loads the model and reads its instructions while the doctor writes (silent, nothing waits)
            postJson('/OPD/AiWarm', { opdServiceId: S.opd, doctorId: S.doctor });
        }
        $(window).on('resize.dai', placePanel);
        if (localStorage.getItem('emrAiPanelOpen') === '1') open(true);

        // red flags and "your usual" follow what the doctor writes and prescribes
        const canvas = document.getElementById('emrDynamicFieldsCanvas');
        // (not for the assistant's own lines: the recording timer would keep postponing the refresh)
        S.observer = new MutationObserver(muts => {
            if (!muts.some(m => !(m.target.closest && m.target.closest('.dai-voice-status, .dai-heard, .dai-label')))) return;
            scheduleFlags();
            scheduleHabits();
        });
        if (canvas) S.observer.observe(canvas, { childList: true, subtree: true });
        $modal().on('input.dai change.dai', '#emrDynamicFieldsCanvas', () => scheduleHabits());
        refreshFlags();
        refreshHabits();
    }

    function placePanel() {
        const panel = $modal().find('.dai-panel');
        if (!panel.length || panel.prop('hidden')) return;
        const content = $modal().find('.modal-content')[0];
        const head = $modal().find('.modal-header')[0];
        const foot = $modal().find('.modal-footer')[0];
        if (!content) return;
        panel.css({ top: head ? head.offsetHeight : 0, bottom: foot ? foot.offsetHeight : 0 });
    }

    function setCount() {
        const n = $modal().find('.dai-flag-list li').length;
        $modal().find('.dai-pill-count').text(n).toggleClass('d-none', n === 0);
        $modal().find('.dai-pill').toggleClass('has-flags', n > 0);
    }

    // ── red flags (in the browser, instantly) ────────────────────────────────────────────────────────────────
    function scheduleFlags() { clearTimeout(S.flagsTimer); S.flagsTimer = setTimeout(refreshFlags, 300); }

    function num(t) { const m = String(t ?? '').match(/-?\d+(\.\d+)?/); return m ? parseFloat(m[0]) : null; }

    function refreshFlags() {
        if (!S.ctx) return;
        const v = visit(), flags = [];
        const bp = String(v.vitals.bp || '').match(/(\d{2,3})\s*\/\s*(\d{2,3})/);
        if (bp) {
            const sys = +bp[1], dia = +bp[2];
            if (sys >= 180 || dia >= 110) flags.push(`BP ${sys}/${dia} mmHg - hypertensive urgency range`);
            else if (sys < 90) flags.push(`BP ${sys}/${dia} mmHg - low`);
        }
        const spo2 = num(v.vitals.spO2);
        if (spo2 !== null && spo2 > 0 && spo2 < 92) flags.push(`SpO₂ ${spo2}% - below 92%`);
        const temp = num(v.vitals.temp);
        if (temp !== null && ((temp > 45 && temp >= 103) || (temp <= 45 && temp >= 39.4))) flags.push(`Temperature ${temp}${temp > 45 ? ' °F' : ' °C'} - high fever`);
        const pulse = num(v.vitals.pulse);
        if (pulse !== null && pulse > 0 && (pulse > 120 || pulse < 50)) flags.push(`Pulse ${pulse}/min - ${pulse > 120 ? 'tachycardia' : 'bradycardia'}`);
        const glu = num(v.vitals.glucose);
        if (glu !== null && glu > 0 && (glu < 70 || glu > 300)) flags.push(`Blood glucose ${glu} mg/dL - ${glu < 70 ? 'hypoglycaemia' : 'very high'}`);

        const terms = (S.ctx.allergyTerms || []).map(t => t.toLowerCase());
        const seen = {};
        v.medicines.forEach(m => {
            const name = (m.name || '').toLowerCase();
            const clash = terms.find(t => name.includes(t));
            if (clash) flags.push(`${m.name} - patient's allergies: ${S.ctx.knownAllergies}`);
            const first = name.split(/[\s(]+/).find(w => w.length > 3) || name;
            if (seen[first]) flags.push(`${m.name} - same medicine as ${seen[first]}`);
            else seen[first] = m.name;
        });

        const list = $modal().find('.dai-flag-list');
        list.html(flags.map(f => `<li>${esc(f)}</li>`).join(''));
        $modal().find('.dai-sec-flags').toggleClass('d-none', flags.length === 0);
        setCount();

        // one line under the vitals, also with the panel closed
        const strip = $modal().find('#emrVitalsReference').closest('.card');
        strip.next('.dai-flags').remove();
        if (flags.length) strip.after(`<div class="dai-flags" role="note"><i class="bi bi-exclamation-triangle-fill"></i> ${esc(flags.join(' · '))}</div>`);
    }

    // ── your usual (the doctor's own past visits) ────────────────────────────────────────────────────────────
    function scheduleHabits() { clearTimeout(S.habitsTimer); S.habitsTimer = setTimeout(refreshHabits, 1200); }

    async function refreshHabits() {
        if (!S.ctx?.enabled) return;
        const opd = S.opd;
        const res = await postJson('/OPD/AiHabits', visit());
        if (opd !== S.opd) return;
        const box = $modal().find('.dai-usual');
        if (!res?.success || !res.data) { box.html('<div class="dai-empty">Not available right now.</div>'); return; }
        const h = res.data;
        $modal().find('.dai-basis').text(h.basis ? `for ${h.basis} · ${h.similar} similar visit${h.similar === 1 ? '' : 's'}` : (h.visits ? `from your last ${h.visits} visits` : ''));
        if (!h.visits) { box.html('<div class="dai-empty">Your usual tests and medicines appear here once you have saved a few consultations.</div>'); return; }
        const groups = [['Diagnoses', h.diagnoses], ['Tests', h.tests], ['Medicines', h.medicines]].filter(g => g[1]?.length);
        if (!groups.length) { box.html('<div class="dai-empty">Nothing you usually add that is not already here.</div>'); return; }
        box.html(groups.map(([title, items]) => `<div class="dai-group"><div class="dai-group-title">${title}</div>
                 <div class="dai-chips">${items.map(chipHtml).join('')}</div></div>`).join(''));
        box.find('.dai-chip').each(function (i) {
            const item = groups.flatMap(g => g[1])[i];
            $(this).on('click', () => addItem(item, 'HABIT', $(this)));
        });
    }

    function chipHtml(it) {
        const detail = it.kind === 'MEDICINE' ? [it.dose, it.frequency, it.timing].filter(Boolean).join(' · ') : '';
        const can = canAdd(it);
        return `<button type="button" class="dai-chip" ${can.ok ? '' : 'disabled'} title="${esc(can.ok ? 'Add' : can.why)}">
                  <i class="bi bi-plus-lg"></i><span>${esc(it.name)}</span>${detail ? `<em>${esc(detail)}</em>` : ''}${it.count ? `<b title="in ${it.count} of your visits">${it.count}</b>` : ''}</button>`;
    }

    // ── AI suggestions ───────────────────────────────────────────────────────────────────────────────────────
    async function suggest() {
        if (S.suggesting) return;
        const v = visit();
        const box = $modal().find('.dai-ai');
        const hint = $modal().find('.dai-hint');
        if (!v.complaint && !v.history && !v.diagnosis && !v.exam) {
            hint.addClass('is-warn').text('Write the complaint (or a diagnosis) first, then ask for suggestions.');
            S.fields.find(f => f.role === 'COMPLAINT') && inputOf(S.fields.find(f => f.role === 'COMPLAINT')).trigger('focus');
            return;
        }
        hint.removeClass('is-warn').text('Reading the visit…');
        S.suggesting = true;
        const btn = $modal().find('.dai-suggest').prop('disabled', true).addClass('is-busy');
        const started = Date.now();
        let next = '';
        box.html(`<div class="dai-ai-cautions"></div><div class="dai-ai-dx"></div><div class="dai-ai-rest"><div class="dai-skeleton"><i></i><i></i><i></i><i></i></div></div>`);
        const tick = setInterval(() => hint.text(`Thinking… ${Math.round((Date.now() - started) / 1000)} s (on this hospital's server)${next}`), 500);
        const finish = () => { clearInterval(tick); S.suggesting = false; btn.prop('disabled', false).removeClass('is-busy'); };
        const opd = S.opd;

        // a job on the server, checked every second: no request waits for the model (slow servers, proxy time-outs)
        const begun = await postJson('/OPD/AiSuggestStart', v);
        let res = null, shownDx = false, misses = 0;
        if (!begun?.success || !begun.data?.jobId) res = begun;
        while (!res && S.ctx && opd === S.opd) {
            await new Promise(r => setTimeout(r, S.ctx.engine === 'LITE' ? 200 : 1000));      // Lite answers at once
            if (!S.ctx || opd !== S.opd) break;          // popup closed: the server stops the job when nobody checks
            const st = await getJson(`/OPD/AiSuggestState?jobId=${encodeURIComponent(begun.data.jobId)}`);
            if (!st?.success || !st.data) { if (++misses >= 3) res = st; continue; }
            misses = 0;
            const d = st.data;
            if (d.status === 'running') {
                if (!shownDx && d.suggestion?.diagnoses?.length) {
                    shownDx = true;
                    renderGroup(box.find('.dai-ai-dx'), 'Possible diagnoses', d.suggestion.diagnoses);
                    next = ' - tests and medicines next';
                    scrollToAi(box);
                }
                if (Date.now() - started > 300000) res = { success: false, message: 'The assistant took too long on this server. Try again.' };
                continue;
            }
            res = d.status === 'done' ? { success: true, data: d.suggestion } : { success: false, message: d.message };
        }
        finish();
        if (opd !== S.opd || !S.ctx) return;
        if (!res?.success || !res.data) {
            if (shownDx) box.find('.dai-ai-rest').html(''); else box.html('');
            hint.addClass('is-warn').text(res?.message || 'The assistant could not prepare suggestions this time.');
            return;
        }
        const d = res.data;
        S.logId = d.logId || null;
        hint.removeClass('is-warn').text(`Ready in ${(d.ms / 1000).toFixed(1)} s. Check each one before adding.`);
        btn.html('<i class="bi bi-arrow-repeat"></i> Suggest again');
        box.find('.dai-ai-cautions').html(d.cautions?.length
            ? `<div class="dai-cautions">${d.cautions.map(c => `<div><i class="bi bi-exclamation-triangle"></i> ${esc(c)}</div>`).join('')}</div>` : '');
        if (!shownDx) renderGroup(box.find('.dai-ai-dx'), 'Possible diagnoses', d.diagnoses);
        const rest = box.find('.dai-ai-rest').html('');
        renderGroup($('<div>').appendTo(rest), 'Tests', d.tests);
        renderGroup($('<div>').appendTo(rest), 'Medicines', d.medicines);
        rest.append(`<div class="dai-disclaimer">AI suggestions can be wrong. Nothing is added unless you click Add.</div>`);
        if (!shownDx) scrollToAi(box);
    }

    // one titled group of cards with their Add / dismiss buttons
    function renderGroup(holder, title, items) {
        if (!items?.length) { holder.html(''); return; }
        holder.html(`<div class="dai-group"><div class="dai-group-title">${title}</div>${items.map(cardHtml).join('')}</div>`);
        holder.find('.dai-card').each(function (i) {
            const item = items[i], card = $(this);
            card.find('.dai-add').on('click', () => addItem(item, 'AI', card.find('.dai-add')));
            card.find('.dai-dismiss').on('click', () => { card.addClass('is-dismissed'); logAction(item, 'AI', 'DISMISSED'); setTimeout(() => card.remove(), 200); });
        });
    }

    // bring the answer into view: the AI section's heading to the top of the panel
    function scrollToAi(box) {
        const body = $modal().find('.dai-panel-body')[0], sec = box.closest('.dai-sec')[0];
        if (body && sec) {
            const top = body.scrollTop + sec.getBoundingClientRect().top - body.getBoundingClientRect().top - 6;
            body.scrollTo({ top: Math.max(0, top), behavior: matchMedia('(prefers-reduced-motion: reduce)').matches ? 'auto' : 'smooth' });
        }
    }

    function cardHtml(it) {
        const can = canAdd(it);
        const meta = it.kind === 'MEDICINE'
            ? [it.dose, it.frequency, it.duration, it.timing].filter(Boolean).map(esc).join(' · ')
            : (it.detail ? esc(it.detail) : '');
        const lik = it.likelihood ? `<span class="dai-lik dai-lik-${esc(it.likelihood)}">${esc(it.likelihood)}</span>` : '';
        return `<div class="dai-card ${it.allergyClash ? 'is-clash' : ''} ${it.kind !== 'DIAGNOSIS' && !it.itemId ? 'is-unmatched' : ''}">
                  <div class="dai-card-main">
                    <div class="dai-card-title">${esc(it.name)} ${lik}</div>
                    ${it.suggested ? `<div class="dai-card-as">suggested as “${esc(it.suggested)}”</div>` : ''}
                    ${meta ? `<div class="dai-card-meta">${meta}</div>` : ''}
                    ${it.reason ? `<div class="dai-card-reason">${esc(it.reason)}</div>` : ''}
                    ${it.allergyClash ? `<div class="dai-card-clash"><i class="bi bi-exclamation-octagon-fill"></i> May clash with the patient's allergies</div>` : ''}
                    ${it.kind !== 'DIAGNOSIS' && !it.itemId ? `<div class="dai-card-note">Not in your ${it.kind === 'TEST' ? 'investigation' : 'medicine'} list - add it by hand if you want it.</div>` : ''}
                  </div>
                  <div class="dai-card-actions">
                    <button type="button" class="dai-add" ${can.ok && !it.allergyClash ? '' : 'disabled'} title="${esc(can.ok ? (it.allergyClash ? 'Check the allergy first' : 'Add to the consultation') : can.why)}"><i class="bi bi-plus-lg"></i> Add</button>
                    <button type="button" class="dai-dismiss" title="Not now" aria-label="Dismiss"><i class="bi bi-x"></i></button>
                  </div>
                </div>`;
    }

    // ── adding a suggestion into the consultation ────────────────────────────────────────────────────────────
    function targetOf(it) {
        if (it.kind === 'TEST') return $('#emrDynamicFieldsCanvas .field-row[data-field-type="Investigation"]').first();
        if (it.kind === 'MEDICINE') return $('#emrDynamicFieldsCanvas .field-row[data-field-type="Medication"]').first();
        const def = S.fields.find(f => f.role === 'DIAGNOSIS' && ['Text', 'TextArea', 'RichText', 'Select', 'MultiSelect'].includes(f.type));
        return def || null;
    }

    function canAdd(it) {
        if (it.kind === 'DIAGNOSIS') return targetOf(it) ? { ok: true } : { ok: false, why: 'This template has no diagnosis field' };
        if (!it.itemId) return { ok: false, why: 'Not in your list' };
        const t = targetOf(it);
        if (!t?.length) return { ok: false, why: `This template has no ${it.kind === 'TEST' ? 'investigation' : 'medication'} field` };
        if (t.find(`.selected-item-tag[data-item-id="${it.itemId}"]`).length) return { ok: false, why: 'Already added' };
        return { ok: true };
    }

    function matchOption(options, value) {
        if (!value || !options?.length) return '';
        const v = value.toLowerCase().trim();
        const alias = {
            '1-0-0': ['od', 'once daily', 'daily', 'morning'], '0-0-1': ['hs', 'at night', 'bedtime', 'night'],
            '1-0-1': ['bd', 'bid', 'twice daily', 'twice a day'], '1-1-1': ['tds', 'tid', 'thrice daily', 'three times daily', '3 times a day'],
            '1-1-1-1': ['qid', 'four times daily'], 'sos': ['sos', 'as needed', 'prn']
        };
        const exact = options.find(o => o.toLowerCase() === v);
        if (exact) return exact;
        const keys = [v, ...(alias[v] || []), ...Object.entries(alias).filter(([, a]) => a.includes(v)).map(([k]) => k)];
        return options.find(o => keys.some(k => o.toLowerCase() === k || o.toLowerCase().includes(k))) || '';
    }

    function addItem(it, source, button) {
        const can = canAdd(it);
        if (!can.ok) return;
        let added = false;
        if (it.kind === 'DIAGNOSIS') {
            const def = targetOf(it);
            if (def.type === 'Select' || def.type === 'MultiSelect') {
                const el = inputOf(def);
                const opt = el.find('option').filter((_, o) => o.value.toLowerCase() === it.name.toLowerCase()).first();
                if (opt.length) {
                    if (def.type === 'MultiSelect') { const cur = el.val() || []; el.val([...cur, opt.val()]); } else el.val(opt.val());
                    el.trigger('change');
                    added = true;
                }
            } else {
                const current = valueOf(def);
                if (!current.toLowerCase().includes(it.name.toLowerCase())) {
                    if (def.type === 'RichText') insertText(def, (current ? '; ' : '') + it.name);
                    else {
                        const el = inputOf(def)[0];
                        el.value = current ? current.replace(/[\s;,.]+$/, '') + '; ' + it.name : it.name;
                        el.dispatchEvent(new Event('input', { bubbles: true }));
                    }
                }
                added = true;
            }
        } else {
            const comp = targetOf(it);
            const isMed = it.kind === 'MEDICINE';
            let preset = null;
            if (isMed) {
                const freq = matchOption(comp.data('freq-opts') || [], it.frequency);
                const proc = matchOption(comp.data('proc-opts') || [], it.timing);
                const dose = [it.dose, freq ? '' : it.frequency, it.duration ? '× ' + it.duration : ''].filter(Boolean).join(' ');
                preset = { dose, freq, proc };
            }
            added = !!window.EmrConsult?.addListItem(comp, isMed, { id: it.itemId, text: it.name }, preset);
        }
        if (!added) return;
        button?.prop('disabled', true).addClass('is-added').html('<i class="bi bi-check-lg"></i> Added');
        logAction(it, source, 'ADDED');
        scheduleFlags();
    }

    function logAction(it, source, action) {
        postJson('/OPD/AiAction', {
            logId: source === 'AI' ? S.logId : null, doctorId: S.doctor, opdServiceId: S.opd, source,
            itemKind: it.kind, itemId: it.itemId || null, itemName: it.name, action
        });
    }

    window.DoctorAi = { attach, detach };
})();
