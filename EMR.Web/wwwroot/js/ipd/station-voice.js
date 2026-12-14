/* IPD > Nursing Station: voice search and commands (mic button in the search box, or the V key).
 *
 * Speech to text: the browser's Web Speech API (every alternative transcript is tried; names on the page are given as hints
 * where the browser takes them). On-device recognition is used when the browser offers it
 * (Chrome: SpeechRecognition.processLocally); otherwise the browser's own speech service. No AI / LLM service is
 * called: what was said is matched here, against the patients loaded on the page (window.IpdStationApi).
 *
 * Understands, for example:
 *   "Samir Pandit" / "patient Samir"             → that patient (spelling-tolerant: "Sameer", "Pandeet")
 *   "bed 201 ICU 4" / "bed two zero one"         → the bed (leading zeros, dashes and spaces ignored)
 *   "room 102 B"                                 → the room
 *   "ward main intensive" / "ICU ward"           → the nursing station of that ward (or the ward's patients)
 *   "doctor Sachin"                              → that consultant's patients
 *   "open Samir" / "open bed 102 B1"             → opens the patient when exactly one matches
 *   "show critical" / "vitals due" / "doses overdue" / "new orders" / "samples" / "prescriptions" / "NEWS2"
 *   "sort by bed | name | NEWS2 | urgent", "all wards", "clear" / "show all", "refresh"
 * Needs a secure page (https, or localhost) and the microphone permission.
 */
(function () {
    'use strict';
    const SR = window.SpeechRecognition || window.webkitSpeechRecognition;
    const $ = id => document.getElementById(id);
    const box = document.querySelector('.nst-search');
    if (!box || !$('nsSearch')) return;
    const E = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));

    // ── UI: mic button in the search box, and a line under the toolbar that says what was heard and done ──────────
    const btn = document.createElement('button');
    btn.type = 'button';
    btn.className = 'nst-mic';
    btn.innerHTML = '<i class="bi bi-mic-fill"></i>';
    box.appendChild(btn);
    box.classList.add('has-mic');
    const bar = document.createElement('div');
    bar.className = 'nst-voice d-none';
    bar.setAttribute('role', 'status');
    bar.setAttribute('aria-live', 'polite');
    document.querySelector('.nst-toolbar')?.after(bar);
    let hideT = 0;
    function say(html, tone = '', ms = 6000) {
        clearTimeout(hideT);
        bar.className = 'nst-voice ' + tone;
        bar.innerHTML = html;
        if (ms) hideT = setTimeout(() => bar.classList.add('d-none'), ms);
    }

    if (!SR || !window.isSecureContext) {
        btn.disabled = true;
        btn.title = !SR ? 'Voice search needs Google Chrome or Microsoft Edge.'
            : 'Voice search needs the secure (https) address of the application; the browser blocks the microphone on http.';
        btn.classList.add('off');
        return;
    }
    // recognition language: the company's country locale (window.emrCurrency.culture, from CurrencyMaster by country) when
    // it is an English one - names of the country are then heard best - else the browser's language
    const cc = (window.emrCurrency && window.emrCurrency.culture) || '';
    const lang = /^en-[A-Z]{2}$/.test(cc) ? cc : (navigator.language || 'en-US');
    const langName = (() => { try { return new Intl.DisplayNames([lang], { type: 'language' }).of(lang); } catch { return lang; } })();
    btn.title = 'Voice search (V) · say a patient, bed, room, ward or doctor, or e.g. “show critical”, “sort by bed”, “open Samir”';
    btn.setAttribute('aria-label', 'Voice search');

    // ── words → text that can be compared ───────────────────────────────────────────────────────────────────────
    const NUM = { zero: 0, oh: 0, nil: 0, one: 1, two: 2, to: 2, too: 2, three: 3, four: 4, for: 4, five: 5, six: 6, seven: 7, eight: 8, nine: 9, ten: 10,
        eleven: 11, twelve: 12, thirteen: 13, fourteen: 14, fifteen: 15, sixteen: 16, seventeen: 17, eighteen: 18, nineteen: 19,
        twenty: 20, thirty: 30, forty: 40, fifty: 50, sixty: 60, seventy: 70, eighty: 80, ninety: 90, hundred: 100 };
    // spoken numbers to digits ("two zero one" → 201, "double five" → 55); 'to' / 'for' only between other numbers
    function digits(text) {
        const w = text.toLowerCase().replace(/[^a-z0-9\s-]/g, ' ').replace(/-/g, ' ').split(/\s+/).filter(Boolean), out = [];
        for (let i = 0; i < w.length; i++) {
            const t = w[i], n = NUM[t];
            const numNear = j => w[j] !== undefined && (NUM[w[j]] !== undefined && !['to', 'too', 'for'].includes(w[j]) || /^\d+$/.test(w[j]));
            if ((t === 'double' || t === 'triple') && NUM[w[i + 1]] !== undefined) { out.push(String(NUM[w[i + 1]]).repeat(t === 'double' ? 2 : 3)); i++; continue; }
            if (n !== undefined && (!['to', 'too', 'for', 'oh'].includes(t) || numNear(i - 1) || numNear(i + 1))) out.push(String(n));
            else out.push(t);
        }
        // "2 0 1" → "201"; "twenty 1" → "21"
        const merged = [];
        let prevSingle = false;
        for (const t of out) {
            const last = merged[merged.length - 1], single = /^\d$/.test(t);
            if (single && prevSingle) { merged[merged.length - 1] = last + t; continue; }
            if (single && last && /^[2-9]0$/.test(last)) { merged[merged.length - 1] = String(Number(last) + Number(t)); prevSingle = false; continue; }
            merged.push(t); prevSingle = single;
        }
        return merged.join(' ');
    }
    const words = s => String(s || '').toLowerCase().normalize('NFKD').replace(/[̀-ͯ]/g, '').replace(/[^a-z0-9]+/g, ' ').trim();
    const HONOR = new Set(['mr', 'mrs', 'ms', 'miss', 'mister', 'missus', 'misses', 'madam', 'sir', 'dr', 'master', 'baby', 'shri', 'smt', 'sri', 'kumari', 'b', 'o']);
    const tokens = s => words(s).split(' ').filter(t => t && !HONOR.has(t));
    // letters and numbers apart, numbers without leading zeros: "BED-201-ICU-04" → [bed, 201, icu, 4]
    const parts = s => (String(s || '').toLowerCase().match(/[a-z]+|\d+/g) || []).map(t => /^\d+$/.test(t) ? String(Number(t)) : t);

    function lev(a, b) {
        if (a === b) return 0;
        const m = a.length, n = b.length; if (!m || !n) return m || n;
        let prev = Array.from({ length: n + 1 }, (_, j) => j);
        for (let i = 1; i <= m; i++) {
            const cur = [i];
            for (let j = 1; j <= n; j++) cur[j] = Math.min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] === b[j - 1] ? 0 : 1));
            prev = cur;
        }
        return prev[n];
    }
    // a rough sound key for Indian names as speech engines spell them: Sameer/Samir, Pandeet/Pandit, Abhik/Avik, Saikat/Shaikat
    const sound = t => t.replace(/ph/g, 'f').replace(/bh/g, 'b').replace(/v/g, 'b').replace(/w/g, 'b').replace(/sh/g, 's').replace(/[kq]h?/g, 'k').replace(/c(?=[eiy])/g, 's').replace(/c/g, 'k')
        .replace(/z/g, 'j').replace(/th/g, 't').replace(/dh/g, 'd').replace(/gh/g, 'g').replace(/h/g, '').replace(/(.)\1+/g, '$1').replace(/(?!^)[aeiouy]+/g, '');
    function tokenHit(spoken, name) {
        if (spoken === name) return 1;
        if (spoken.length >= 3 && name.startsWith(spoken)) return 0.9;
        if (/^\d+$/.test(spoken) || /^\d+$/.test(name)) return 0;
        const d = lev(spoken, name), tol = name.length >= 7 ? 2 : name.length >= 4 ? 1 : 0;
        if (d <= tol) return 0.8;
        if (spoken.length >= 3 && sound(spoken) === sound(name)) return 0.75;
        return 0;
    }
    // how well the spoken words name this text (every spoken word must hit a word of the text): 0..1
    function nameScore(spoken, text) {
        const st = tokens(spoken), nt = tokens(text);
        if (!st.length || !nt.length) return 0;
        let sum = 0;
        for (const s of st) { const best = Math.max(...nt.map(n => tokenHit(s, n))); if (!best) return 0; sum += best; }
        return sum / st.length;
    }
    // a bed / room number: the spoken parts appear in order in the number ("201 icu 4" in "bed-201-icu-04")
    function codeHit(spoken, code) {
        const sp = parts(spoken).filter(t => !['bed', 'room', 'number', 'no', 'num', 'cot'].includes(t)), cp = parts(code);
        if (!sp.length || !sp.some(t => /^\d+$/.test(t))) return false;
        let i = 0;
        for (const t of cp) if (i < sp.length && (t === sp[i] || (t.length > 1 && sp[i].length > 1 && t.startsWith(sp[i])))) i++;
        if (i === sp.length) return true;
        const sd = sp.join('').replace(/\D/g, ''), cd = cp.join('').replace(/\D/g, '');
        return sd.length >= 2 && cd.endsWith(sd);
    }

    // a sound skeleton of a whole phrase, word breaks ignored: consonant classes only, voiced = unvoiced, vowels and h
    // dropped, repeats collapsed. Speech engines split and respell Indian names ("Saikat Maity" heard as "so he got
    // mighty"): both give "sktmt".
    function skel(text) {
        let t = tokens(text).join('');
        t = t.replace(/igh/g, 'i').replace(/eigh/g, 'e').replace(/ough/g, 'o').replace(/gh/g, 'g').replace(/ph/g, 'f').replace(/ck/g, 'k')
            .replace(/c(?=[eiy])/g, 's').replace(/x/g, 'ks').replace(/qu/g, 'k');
        const cls = { b: 'p', p: 'p', v: 'p', w: 'p', f: 'p', k: 'k', g: 'k', q: 'k', c: 'k', t: 't', d: 't', s: 's', z: 's', j: 's', m: 'm', n: 'n', r: 'r', l: 'l' };
        let out = '';
        for (const ch of t) {
            const k = /\d/.test(ch) ? ch : cls[ch];
            if (k && out[out.length - 1] !== k) out += k;
        }
        return out;
    }
    const sim = (a, b) => !a || !b ? 0 : 1 - lev(a, b) / Math.max(a.length, b.length);
    // how a name sounds like the phrase: the full name, first + last word, or one word of it
    function soundScore(phrase, name) {
        const sp = skel(phrase);
        if (sp.length < 2) return 0;
        const nt = tokens(name);
        const forms = [nt.join(' '), nt.length > 2 ? nt[0] + ' ' + nt[nt.length - 1] : '', ...(sp.length <= 4 ? nt : [])].filter(Boolean);
        return Math.max(...forms.map(f => sim(sp, skel(f)) - (f.split(' ').length < nt.length ? 0.03 : 0)));
    }

    // ── the page ────────────────────────────────────────────────────────────────────────────────────────────────
    const api = () => window.IpdStationApi;
    const patients = () => (api()?.data()?.patients) || [];
    const stations = () => (api()?.data()?.stations) || [];
    function search(text) {
        const s = $('nsSearch');
        s.value = text;
        s.dispatchEvent(new Event('input', { bubbles: true }));
    }
    const matchCount = text => { const q = text.toLowerCase(); return patients().filter(p => [p.PatientName, p.BedNumber, p.IpNo, p.PatientCode, p.ConsultantName, p.WardName, p.RoomNumber, p.InChargeNurse].join(' ').toLowerCase().includes(q)).length; };
    function openCard(p) {
        const card = [...document.querySelectorAll('#nsBody [data-url]')].find(c => c.textContent.includes(p.BedNumber || '\u0000') || c.textContent.includes(p.PatientName || '\u0000'));
        if (card) { card.click(); return true; }
        return false;
    }

    const KPI_WORDS = [
        ['crit', /\b(critical|crit|panic|lab alert|lab value)/],
        ['news2', /\b(news ?2|news ?two|news to|news score|early warning|deteriorat|high risk)/],
        ['vitals', /\b(vital|bp due|temperature due|obs due|observation)/],
        ['doses', /\b(dose|medicine|medication|drug|mar\b|overdue)/],
        ['rx', /\b(prescription|doctor.?s? order|advice)/],
        ['orders', /\b(new order|orders|countersign|counter sign)/],
        ['samples', /\b(sample|collect|blood draw|specimen)/]
    ];

    // ── a phrase → what to do ───────────────────────────────────────────────────────────────────────────────────
    function run(raw, final = true, heardAs) {
        const heard = (heardAs || raw).trim();
        let t = digits(heard).replace(/\b(please|can you|could you|i want to|show me the|show me|the|of|patients?|list)\b/g, m => /patient/.test(m) ? m : ' ')
            .replace(/\s+/g, ' ').trim();
        const done = (what, tone = 'ok') => say(`<i class="bi bi-mic-fill me-1"></i>Heard “<b>${E(heard)}</b>” <i class="bi bi-arrow-right mx-1"></i>${what}`, tone);
        if (!api()?.data()) return done('the list is still loading - try again in a moment.', 'warn');

        if (/^(clear|reset|show all|all patients|everyone|everybody|remove filter|clear (the )?search|cancel)$/.test(t)) {
            search(''); api().setFilter(''); return done('showing all patients');
        }
        if (/^(refresh|reload|update)( (the )?(page|list|screen))?$/.test(t)) { $('nsRefresh').click(); return done('refreshing the list'); }
        let m = t.match(/^(sort|order|arrange)( by| on)? (.+)$/);
        if (m) {
            const k = /bed/.test(m[3]) ? 'bed' : /name|alpha/.test(m[3]) ? 'name' : /news|score|risk/.test(m[3]) ? 'news2' : /urgent|priority|default/.test(m[3]) ? 'priority' : '';
            if (!k) return done(`I can sort by bed, name, NEWS2 or most urgent.`, 'warn');
            $('nsSort').value = k; $('nsSort').dispatchEvent(new Event('change', { bubbles: true }));
            return done(`sorted by <b>${E($('nsSort').selectedOptions[0].text)}</b>`);
        }
        if (/^(all|every) (wards?|stations?|rooms?)$|^all my rooms$/.test(t)) {
            search(''); $('nsStation').value = ''; $('nsStation').dispatchEvent(new Event('change', { bubbles: true })); return done('all wards');
        }
        // a KPI filter: "show critical", "vitals due", "who has doses overdue"
        const kpiOnly = t.replace(/\b(show|filter|only|who has|with|due|pending|patients?|list)\b/g, ' ').trim();
        const kpi = KPI_WORDS.find(([, re]) => re.test(t));
        if (kpi && (/^(show|filter|only|who|with)\b/.test(t) || kpiOnly.split(' ').length <= 3)) {
            search(''); api().setFilter(kpi[0]);
            const label = (api().kpis().find(k => k.key === kpi[0]) || {}).label || kpi[0];
            return done(`filter <b>${E(label)}</b>`);
        }

        let open = false;
        m = t.match(/^(open|go to|goto|view|start)( patient)? (.+)$/);
        if (m) { open = true; t = m[3]; }
        m = t.match(/^(search|find|look for|look up|where is|show)( for)? (.+)$/);
        if (m) t = m[3];

        // the kind of thing, when said: bed / room / ward / doctor / patient / IP number
        let kind = '';
        m = t.match(/^(bed|cot|room|ward|station|doctor|dr|consultant|patient|name|ip|ip number|uhid|nurse)( number| no)?\b ?(.*)$/);
        if (m) { kind = m[1]; t = m[3].trim() || t; }
        m = !kind && t.match(/^(.+?) (ward|station)$/);
        if (m) { kind = 'ward'; t = m[1]; }
        if (!t) return done('say a patient, bed, room, ward or doctor.', 'warn');

        const ps = patients();
        const show = (text, label, list) => {
            search(text);
            if (open && list && list.length === 1 && openCard(list[0])) return done(`opening <b>${E(list[0].PatientName)}</b> · bed ${E(list[0].BedNumber)}`);
            const n = matchCount(text);
            return done(`${label} · <b>${n}</b> patient${n === 1 ? '' : 's'}${open && n > 1 ? ' - say the bed to open one' : ''}`, n ? 'ok' : 'warn');
        };

        // bed / room numbers
        if (!kind || kind === 'bed' || kind === 'cot') {
            const beds = ps.filter(p => codeHit(t, p.BedNumber));
            if (beds.length === 1 || (beds.length && kind)) return show(beds.length === 1 ? beds[0].BedNumber : t.replace(/\s+/g, '-'), beds.length === 1 ? `bed <b>${E(beds[0].BedNumber)}</b>` : 'bed', beds);
        }
        if (!kind || kind === 'room') {
            const rooms = [...new Set(ps.filter(p => codeHit(t, p.RoomNumber)).map(p => p.RoomNumber))];
            if (rooms.length === 1) return show(rooms[0], `room <b>${E(rooms[0])}</b>`, ps.filter(p => p.RoomNumber === rooms[0]));
        }
        // IP / UHID numbers
        if (kind === 'ip' || kind === 'ip number' || kind === 'uhid' || (!kind && /\d{3,}/.test(t))) {
            const d = t.replace(/\D/g, '');
            const hit = d.length >= (kind ? 1 : 3) && ps.filter(p => String(p.IpNo || '').replace(/\D/g, '').endsWith(d) || String(p.PatientCode || '').replace(/\D/g, '').endsWith(d));
            if (hit && hit.length === 1) return show(hit[0].IpNo || hit[0].PatientCode, `IP <b>${E(hit[0].IpNo)}</b>`, hit);
        }
        // ward / nursing station
        if (!kind || kind === 'ward' || kind === 'station') {
            const sts = stations().map(s => ({ s, score: Math.max(nameScore(t, s.WardName), nameScore(t, s.StationName)) })).filter(x => x.score >= 0.75).sort((a, b) => b.score - a.score);
            if (sts.length && (kind || sts[0].score >= 0.9) && (sts.length === 1 || sts[0].score > sts[1].score)) {
                $('nsStation').value = String(sts[0].s.NursingStationId);
                search('');
                $('nsStation').dispatchEvent(new Event('change', { bubbles: true }));
                return done(`ward <b>${E(sts[0].s.WardName || sts[0].s.StationName)}</b>`);
            }
            const wards = [...new Set(ps.map(p => p.WardName).filter(Boolean))].map(w => ({ w, score: nameScore(t, w) })).filter(x => x.score >= 0.75).sort((a, b) => b.score - a.score);
            if (wards.length && (kind || wards[0].score >= 0.9)) return show(wards[0].w, `ward <b>${E(wards[0].w)}</b>`, ps.filter(p => p.WardName === wards[0].w));
        }
        // doctor
        if (!kind || kind === 'doctor' || kind === 'dr' || kind === 'consultant') {
            const docs = [...new Set(ps.map(p => p.ConsultantName).filter(Boolean))].map(d => ({ d, score: nameScore(t, d) })).filter(x => x.score >= 0.75).sort((a, b) => b.score - a.score);
            if (docs.length && (kind || docs[0].score >= 0.9) && !(!kind && ps.some(p => nameScore(t, p.PatientName) >= docs[0].score)))
                return show(docs[0].d, `doctor <b>${E(docs[0].d)}</b>`, ps.filter(p => p.ConsultantName === docs[0].d));
        }
        // in-charge nurse
        if (kind === 'nurse') {
            const nurses = [...new Set(ps.map(p => p.InChargeNurse).filter(Boolean))].map(d => ({ d, score: nameScore(t, d) })).filter(x => x.score >= 0.75).sort((a, b) => b.score - a.score);
            if (nurses.length) return show(nurses[0].d, `nurse <b>${E(nurses[0].d)}</b>`, ps.filter(p => p.InChargeNurse === nurses[0].d));
        }
        // patient name (spelling-tolerant)
        const pts = ps.map(p => ({ p, score: nameScore(t, p.PatientName) })).filter(x => x.score >= 0.75).sort((a, b) => b.score - a.score);
        if (pts.length) {
            const top = pts.filter(x => x.score === pts[0].score), names = [...new Set(top.map(x => x.p.PatientName))];
            if (names.length === 1) return show(names[0], `patient <b>${E(names[0])}</b>`, top.map(x => x.p));
            // several: the spoken word that they share, as written on the page
            const word = tokens(names[0]).find(n => tokens(t).some(s => tokenHit(s, n))) || t;
            return show(word, `patients like “${E(word)}”`, top.map(x => x.p));
        }
        if (!final) return false;
        // nothing recognised: search the words as said
        return show(t, `search “${E(t)}”`);
    }
    // several transcripts (the engine's alternatives): the first one that is understood; then by sound over all of
    // them; else search the first as said and offer the nearest patients ("Did you mean")
    function runAll(alts) {
        alts = [...new Set(alts.map(a => a.trim()).filter(Boolean))];
        if (!alts.length) return;
        const heard = alts[0];
        for (const a of alts) if (run(a, false, heard) !== false) return;
        const ps = patients();
        const strip = a => digits(a).replace(/^(open|go to|find|search|show|patient|name)\b ?/, '');
        const scored = ps.map(p => ({ p, score: Math.max(...alts.map(a => soundScore(strip(a), p.PatientName))) })).sort((a, b) => b.score - a.score);
        const best = scored[0], second = scored[1];
        if (best && best.score >= 0.8 && (!second || best.score - second.score >= 0.12 || second.p.PatientName === best.p.PatientName)) {
            search(best.p.PatientName);
            const open = /^(open|go to)\b/.test(heard.toLowerCase());
            if (open && openCard(best.p)) return;
            return say(`<i class="bi bi-mic-fill me-1"></i>Heard “<b>${E(heard)}</b>” <i class="bi bi-arrow-right mx-1"></i>sounds like patient <b>${E(best.p.PatientName)}</b> · bed ${E(best.p.BedNumber)}`
                + ` <button type="button" class="btn btn-link btn-sm p-0 ms-2 nst-voice-undo">Not this patient</button>`, 'ok', 9000);
        }
        run(alts[0], true);
        const near = scored.filter(x => x.score >= 0.45).slice(0, 3);
        if (near.length) {
            bar.insertAdjacentHTML('beforeend', `<span class="nst-voice-dym">Did you mean: ${near.map(x =>
                `<button type="button" class="nst-voice-pick" data-name="${E(x.p.PatientName)}"><i class="bi bi-person"></i>${E(x.p.PatientName)} <small>${E(x.p.BedNumber || '')}</small></button>`).join('')}</span>`);
            clearTimeout(hideT); hideT = setTimeout(() => bar.classList.add('d-none'), 15000);
        }
    }
    bar.addEventListener('click', e => {
        const pick = e.target.closest('.nst-voice-pick');
        if (pick) { search(pick.dataset.name); say(`<i class="bi bi-person-check me-1"></i>patient <b>${E(pick.dataset.name)}</b>`, 'ok'); }
        if (e.target.closest('.nst-voice-undo')) { search(''); bar.classList.add('d-none'); }
    });

    // ── listening panel (prominent), a short tone at start / end ────────────────────────────────────────────────
    const panel = document.createElement('div');
    panel.className = 'nst-listen d-none';
    panel.setAttribute('role', 'dialog');
    panel.setAttribute('aria-label', 'Voice search, listening');
    panel.innerHTML = `<div class="nst-listen-mic"><i class="bi bi-mic-fill"></i></div>
        <div class="nst-listen-body">
            <div class="nst-listen-top"><b>Listening…</b><span class="nst-listen-wave" aria-hidden="true"><i></i><i></i><i></i><i></i><i></i></span><span class="nst-listen-lang"></span></div>
            <div class="nst-listen-text" aria-live="polite">Speak now - a patient name, bed, room, ward or doctor</div>
            <div class="nst-listen-hint">Try: <span>a patient name</span><span>“bed 201 ICU 4”</span><span>“show critical”</span><span>“sort by bed”</span><span>“clear”</span></div>
        </div>
        <button type="button" class="btn btn-sm btn-light nst-listen-stop"><i class="bi bi-stop-fill me-1"></i>Stop <kbd>Esc</kbd></button>`;
    document.body.appendChild(panel);
    const pText = panel.querySelector('.nst-listen-text');
    panel.querySelector('.nst-listen-stop').addEventListener('click', () => rec && rec.abort());
    let actx = null;
    function tone(f) {
        try {
            actx = actx || new (window.AudioContext || window.webkitAudioContext)();
            const o = actx.createOscillator(), g = actx.createGain();
            o.frequency.value = f; o.type = 'sine';
            g.gain.setValueAtTime(0.0001, actx.currentTime); g.gain.exponentialRampToValueAtTime(0.08, actx.currentTime + 0.02); g.gain.exponentialRampToValueAtTime(0.0001, actx.currentTime + 0.16);
            o.connect(g); g.connect(actx.destination); o.start(); o.stop(actx.currentTime + 0.18);
        } catch { /* no audio */ }
    }

    // ── recognition ─────────────────────────────────────────────────────────────────────────────────────────────
    let rec = null, listening = false, local = false, finals = [], interimText = '';
    async function onDevice() {
        // Chrome on-device speech: available / downloadable / unavailable (absent in older browsers)
        try {
            if (typeof SR.available !== 'function') return false;
            const st = await SR.available({ langs: [lang], processLocally: true });
            if (st === 'available') return true;
            if (st === 'downloadable' && typeof SR.install === 'function') { SR.install({ langs: [lang], processLocally: true }).catch(() => { }); }
        } catch { /* not supported */ }
        return false;
    }
    // the names on the page as hints to the engine, where the browser takes them (contextual biasing)
    function hints(r) {
        try {
            if (!('phrases' in r) || typeof window.SpeechRecognitionPhrase !== 'function') return;
            const names = new Set();
            patients().forEach(p => { [p.PatientName, p.WardName, p.ConsultantName].forEach(n => n && names.add(tokens(n).join(' '))); });
            r.phrases = [...names].filter(Boolean).slice(0, 200).map(n => new window.SpeechRecognitionPhrase(n, 5.0));
        } catch { /* not supported */ }
    }
    async function start() {
        if (listening) { rec && rec.stop(); return; }
        rec = new SR();
        local = await onDevice();
        if (local && 'processLocally' in rec) rec.processLocally = true; else local = false;
        rec.lang = lang;
        rec.interimResults = true;
        rec.continuous = false;
        rec.maxAlternatives = 5;
        hints(rec);
        finals = []; interimText = '';
        rec.onstart = () => {
            listening = true; btn.classList.add('on'); btn.setAttribute('aria-pressed', 'true');
            bar.classList.add('d-none');
            panel.querySelector('.nst-listen-lang').textContent = langName + (local ? ' · on this device' : '');
            pText.textContent = 'Speak now - a patient name, bed, room, ward or doctor';
            pText.classList.remove('has');
            panel.classList.remove('d-none');
            document.body.classList.add('nst-listening');
            tone(880);
        };
        rec.onresult = e => {
            let interim = '';
            for (let i = e.resultIndex; i < e.results.length; i++) {
                const r = e.results[i];
                if (r.isFinal) { finals = [...r].map(a => a.transcript); }
                else interim += r[0].transcript;
            }
            interimText = interim || (finals[0] || '');
            if (interimText) { pText.textContent = '“' + interimText + '”'; pText.classList.add('has'); }
        };
        rec.onerror = e => {
            const msg = { 'not-allowed': 'The microphone is blocked. Allow it for this site (the camera / mic icon in the address bar) and try again.',
                'service-not-allowed': 'Voice input is turned off in this browser.', 'no-speech': 'Nothing was heard - click the mic and speak.',
                'audio-capture': 'No microphone was found.', network: 'The speech service could not be reached (network).',
                'language-not-supported': 'This language is not supported for voice input.' }[e.error] || ('Voice input stopped: ' + e.error);
            if (e.error !== 'aborted') say(`<i class="bi bi-mic-mute-fill me-1"></i>${E(msg)}`, 'warn');
        };
        rec.onend = () => {
            listening = false; btn.classList.remove('on'); btn.setAttribute('aria-pressed', 'false');
            panel.classList.add('d-none');
            document.body.classList.remove('nst-listening');
            tone(620);
            const alts = finals.length ? finals : (interimText ? [interimText] : []);
            if (alts.length) runAll(alts);
            else if (!bar.classList.contains('warn')) bar.classList.add('d-none');
        };
        try { rec.start(); } catch { /* already started */ }
    }
    btn.addEventListener('click', start);
    document.addEventListener('keydown', e => {
        if (listening && e.key === 'Escape') { e.preventDefault(); rec && rec.abort(); return; }
        const typing = /^(INPUT|TEXTAREA|SELECT)$/.test(e.target.tagName) || e.target.isContentEditable;
        if ((e.key === 'v' || e.key === 'V') && !typing && !e.ctrlKey && !e.metaKey && !e.altKey && !document.querySelector('.modal.show, .swal2-container')) { e.preventDefault(); start(); }
    });

    // for tests: the phrase matcher without the microphone
    window.IpdStationVoice = { run, runAll, digits, nameScore, codeHit, skel, soundScore };
})();
