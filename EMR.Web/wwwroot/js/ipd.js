/* IPD screens (SQLScripts/2422+): fetch helpers, formatting, messages and the signature pad. */
(function () {
    'use strict';
    const token = () => document.querySelector('input[name="__RequestVerificationToken"]')?.value || '';
    const inr = new Intl.NumberFormat((window.emrCurrency?.culture ?? 'en-IN'), { minimumFractionDigits: 2, maximumFractionDigits: 2 });

    async function readJson(r) {
        let body = null;
        try { body = await r.json(); } catch { /* not JSON */ }
        if (!r.ok && !body) throw new Error('The server returned ' + r.status + '.');
        return body;
    }
    /** A change went through: pages that show a summary of the admission (the workflow bar) refresh it. */
    function saved(res) {
        if (res && res.success) document.dispatchEvent(new CustomEvent('ipd:saved'));
        return res;
    }

    const Ipd = {
        /** GET a { success, data, error } endpoint; throws with the error text. */
        async get(url) {
            const r = await fetch(url, { headers: { 'X-Requested-With': 'XMLHttpRequest', 'Accept': 'application/json' } });
            const b = await readJson(r);
            if (b && b.success === false) throw new Error(b.error || b.message || 'The request failed.');
            return b && 'data' in b ? b.data : b;
        },
        /** GET a plain JSON endpoint (patient search lists). */
        async getRaw(url) {
            try { const r = await fetch(url, { headers: { 'X-Requested-With': 'XMLHttpRequest' } }); return r.ok ? await r.json() : null; } catch { return null; }
        },
        async post(url, body) {
            const r = await fetch(url, {
                method: 'POST',
                headers: { 'Content-Type': 'application/json', 'RequestVerificationToken': token(), 'X-Requested-With': 'XMLHttpRequest' },
                body: JSON.stringify(body || {})
            });
            return saved(await readJson(r) || { success: false, error: 'No answer from the server.' });
        },
        async postForm(url, formData) {
            if (!formData.has('__RequestVerificationToken')) formData.append('__RequestVerificationToken', token());
            const r = await fetch(url, { method: 'POST', body: formData, headers: { 'X-Requested-With': 'XMLHttpRequest' } });
            return saved(await readJson(r) || { success: false, error: 'No answer from the server.' });
        },
        money(v) { return '' + (window.emrCurrency?.symbol ?? '\u20B9') + '' + inr.format(Number(v) || 0); },
        num(v) { return inr.format(Number(v) || 0); },
        esc(v) { return String(v ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c])); },
        dt(v) {
            if (!v) return '';
            const d = new Date(v); if (isNaN(d)) return '';
            return d.toLocaleDateString('en-GB', { day: '2-digit', month: 'short', year: 'numeric' }) + ' ' + d.toLocaleTimeString('en-US', { hour: '2-digit', minute: '2-digit' });
        },
        date(v) {
            if (!v) return '';
            const d = new Date(v); if (isNaN(d)) return '';
            return d.toLocaleDateString('en-GB', { day: '2-digit', month: 'short', year: 'numeric' });
        },
        /** yyyy-MM-ddTHH:mm for a datetime-local input. */
        local(d) {
            d = d ? new Date(d) : new Date();
            const p = n => String(n).padStart(2, '0');
            return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}T${p(d.getHours())}:${p(d.getMinutes())}`;
        },
        status(s) {
            const t = { ADMITTED: 'Admitted', DISCHARGE_ADVISED: 'Discharge advised', BILL_FINAL: 'Bill final', DISCHARGED: 'Discharged', CANCELLED: 'Cancelled' }[s] || s;
            return `<span class="ipd-pill st-${Ipd.esc(s)}">${Ipd.esc(t)}</span>`;
        },
        payer(p) { return { CASH: 'Cash', CORPORATE: 'Corporate', INSURANCE: 'Insurance / TPA', SCHEME: 'Govt. scheme' }[p] || p || ''; },
        toast(msg, icon = 'success') {
            if (window.Swal) Swal.fire({ toast: true, position: 'top-end', icon, title: msg, showConfirmButton: false, timer: 3200, timerProgressBar: true });
        },
        // 1. el given (a check of the page's own): that field is marked with the message under it (Ipd.form.mark), no popup;
        //    a message that names fields of the open form: those fields are marked the same way (Ipd.form.fromMessage);
        // 2. on the patient page the workflow guide (ipd/workflow.js, SQLScripts/2644) adds the steps that block it, with a "Go"
        error(msg, el) {
            if (el && Ipd.form.mark(el, msg)) return;
            if (msg && Ipd.form.fromMessage(msg)) return;
            if (window.IpdFlow?.explain) { window.IpdFlow.explain(msg); return; }
            if (window.Swal) Swal.fire({ icon: 'error', title: 'Not saved', text: msg || 'The request failed.' });
        },
        async confirm(title, html, confirmText = 'Yes') {
            if (!window.Swal) return true;
            const r = await Swal.fire({ icon: 'question', title, html, showCancelButton: true, confirmButtonText: confirmText, focusCancel: true });
            return r.isConfirmed;
        },
        /** Asks for a required reason; null = cancelled. */
        async reason(title, label = 'Reason') {
            if (!window.Swal) return null;
            const r = await Swal.fire({
                title, input: 'textarea', inputLabel: label, inputAttributes: { maxlength: 300 }, showCancelButton: true, confirmButtonText: 'Continue',
                inputValidator: v => (!v || !v.trim()) ? 'Enter the reason.' : undefined
            });
            return r.isConfirmed ? r.value.trim() : null;
        },
        /** ICD-10 search as you type on a code box and a diagnosis box: picking fills both. */
        icdSuggest(codeEl, titleEl, url) {
            if (!codeEl) return;
            const box = document.createElement('div');
            box.className = 'sug-list list-group';
            [codeEl, titleEl].forEach(el => { if (el && el.parentElement) el.parentElement.style.position = 'relative'; });
            let t, items = [], idx = 0, owner = null;
            const show = (el) => { owner = el; el.parentElement.appendChild(box); box.style.display = items.length ? 'block' : 'none'; };
            const render = () => {
                box.innerHTML = items.map((x, i) => `<button type="button" class="list-group-item list-group-item-action sug py-2 px-3 ${i === idx ? 'active' : ''}" data-i="${i}"><span class="badge text-bg-light border font-monospace me-2">${Ipd.esc(x.Code)}</span>${Ipd.esc(x.Title)}</button>`).join('');
            };
            const pick = i => { const x = items[i]; if (!x) return; codeEl.value = x.Code; if (titleEl && !titleEl.value.trim()) titleEl.value = x.Title; else if (titleEl && owner === titleEl) titleEl.value = x.Title; box.style.display = 'none'; };
            const onInput = el => {
                clearTimeout(t); const q = el.value.trim();
                if (q.length < 2) { box.style.display = 'none'; return; }
                t = setTimeout(async () => { try { items = await Ipd.get(url + '?q=' + encodeURIComponent(q)) || []; } catch { items = []; } idx = 0; render(); show(el); }, 220);
            };
            [codeEl, titleEl].forEach(el => {
                if (!el) return;
                el.setAttribute('autocomplete', 'off');
                el.addEventListener('input', () => onInput(el));
                el.addEventListener('keydown', e => {
                    if (box.style.display !== 'block' || owner !== el) return;
                    if (e.key === 'ArrowDown' || e.key === 'ArrowUp') { e.preventDefault(); idx = (idx + (e.key === 'ArrowDown' ? 1 : -1) + items.length) % items.length; render(); }
                    else if (e.key === 'Enter') { e.preventDefault(); pick(idx); }
                    else if (e.key === 'Escape') box.style.display = 'none';
                });
            });
            box.addEventListener('mousedown', e => e.preventDefault());
            box.addEventListener('click', e => { const b = e.target.closest('[data-i]'); if (b) pick(Number(b.dataset.i)); });
            document.addEventListener('click', e => { if (!box.contains(e.target) && e.target !== codeEl && e.target !== titleEl) box.style.display = 'none'; });
        },
        /** A drawing pad on a canvas: pad.dataUrl() = PNG data URL or '' when empty, pad.clear(). */
        signaturePad(canvas) {
            const ctx = canvas.getContext('2d');
            let drawing = false, drawn = false;
            function fit() {
                const ratio = window.devicePixelRatio || 1, w = canvas.clientWidth, h = canvas.clientHeight;
                if (!w || !h) return;
                canvas.width = w * ratio; canvas.height = h * ratio; ctx.setTransform(ratio, 0, 0, ratio, 0, 0);
                ctx.lineWidth = 2; ctx.lineCap = 'round'; ctx.strokeStyle = '#0f172a'; drawn = false;
            }
            const pos = e => { const r = canvas.getBoundingClientRect(); return { x: e.clientX - r.left, y: e.clientY - r.top }; };
            canvas.addEventListener('pointerdown', e => { if (!canvas.width) fit(); drawing = true; const p = pos(e); ctx.beginPath(); ctx.moveTo(p.x, p.y); canvas.setPointerCapture(e.pointerId); });
            canvas.addEventListener('pointermove', e => { if (!drawing) return; const p = pos(e); ctx.lineTo(p.x, p.y); ctx.stroke(); drawn = true; });
            ['pointerup', 'pointercancel', 'pointerleave'].forEach(t => canvas.addEventListener(t, () => { drawing = false; }));
            setTimeout(fit, 50);
            return { clear: fit, dataUrl: () => drawn ? canvas.toDataURL('image/png') : '', fit };
        }
    };
    /**
     * Runs fn once, the first time one of the tab panes (ids, without '#') is shown - or now when one is already open.
     * The IPD Patient page loads each tab's data on demand instead of every tab at page open.
     */
    Ipd.onShow = function (ids, fn) {
        const list = (Array.isArray(ids) ? ids : [ids]).filter(id => document.getElementById(id));
        if (!list.length) return;
        let done = false;
        const run = () => { if (done) return; done = true; document.removeEventListener('shown.bs.tab', on); fn(); };
        const on = e => { const t = (e.target.getAttribute('data-bs-target') || e.target.getAttribute('href') || '').replace(/^#/, ''); if (list.includes(t)) run(); };
        if (list.some(id => document.getElementById(id).classList.contains('active'))) { run(); return; }
        document.addEventListener('shown.bs.tab', on);
    };
    /** GET once per page: callers asking for the same URL share one request (lookups several tabs need). */
    const once = new Map();
    Ipd.getOnce = function (url) {
        if (!once.has(url)) once.set(url, Ipd.get(url).catch(e => { once.delete(url); throw e; }));
        return once.get(url);
    };
    // ── standard form validation (every IPD form) ────────────────────────────────────────────────────────────
    // A required field is a control whose <label for="..."> ends with "*" ("Name *", <span>*</span>, or "Remarks * (a note)").
    //   Ipd.form.check(scope, title, more)  the empty required fields of a form (an element, a .modal or a selector) and the
    //                                  form's own rules (more: [{ el, msg, label }], falsy entries skipped): red border and the
    //                                  reason under each, a list at the top that jumps to each one, the first one focused;
    //                                  false when anything is wrong.
    //   Ipd.form.mark(el, msg)         one field with the page's own reason under it (also a group of Done / N/A buttons or a
    //                                  signature pad), scrolled to and focused. Ipd.error(msg, el) does the same.
    //   Ipd.form.show(scope, bad, title)  the same for a list of { el, msg, label } (forms with their own rules).
    //   Ipd.form.fromMessage(msg)      a server message that names fields of the open form (the top modal, else the active
    //                                  tab): "Enter before signing: examination, plan of care." -> those fields marked.
    // A mark goes when the field is changed; the next check starts clean.
    const STOP = new Set(['the', 'and', 'for', 'of', 'to', 'at', 'in', 'on', 'with', 'you', 'are', 'is', 'why', 'whom', 'who', 'or', 'be', 'by', 'this', 'that',
        'least', 'characters', 'first', 'before', 'enter', 'choose', 'select', 'a', 'an', 'its', 'it', 'if', 'none', 'write', 'was', 'what', 'how', 'when', 'which',
        'both', 'all', 'every', 'each', 'three']);
    const norm = s => String(s || '').replace(/\*/g, ' ').replace(/\([^)]*\)/g, ' ').replace(/[^a-z0-9 ]/gi, ' ').replace(/\s+/g, ' ').trim().toLowerCase();
    const words = s => norm(s).split(' ').filter(w => w.length >= 3 && !STOP.has(w));
    const allWords = s => words(String(s || '').replace(/[()]/g, ' '));          // with the words in brackets: "Signed by (doctor)"
    const sameWord = (a, b) => a === b || (a.length >= 4 && b.length >= 4 && a.slice(0, 4) === b.slice(0, 4));
    const hit = (w, lw) => lw.includes(w) ? 1 : lw.some(x => sameWord(w, x)) ? 0.6 : 0;   // a whole word counts more than a shared stem
    const has = (a, b) => (' ' + a + ' ').includes(' ' + b + ' ');                        // b is in a, as whole words
    const isCtl = el => /^(INPUT|SELECT|TEXTAREA)$/.test(el.tagName);
    const boxOf = el => el.classList.contains('select2-hidden-accessible') && el.nextElementSibling ? el.nextElementSibling : el;
    const shown = el => { const b = boxOf(el); return !!(b.offsetWidth || b.offsetHeight || b.getClientRects().length); };
    const bodyOf = s => s && s.classList && s.classList.contains('modal') ? (s.querySelector('.modal-body') || s) : s;
    const undo = new WeakMap();   // a marked element -> takes its mark (and its listeners) off
    const form = {
        /** The label text of a control ("" when it has none). */
        labelOf(el) {
            const l = el.id && document.querySelector(`label[for="${CSS.escape(el.id)}"]`);
            return l ? l.textContent.replace(/\*/g, '').replace(/\s+/g, ' ').trim() : '';
        },
        /** Labelled controls of a scope that the user can fill: [{ el, label, req }]. */
        fields(scope) {
            return [...scope.querySelectorAll('label[for]')].map(l => {
                const el = document.getElementById(l.htmlFor);
                return el && scope.contains(el) && isCtl(el) && !['checkbox', 'radio', 'hidden'].includes(el.type) && !el.disabled && !el.readOnly && shown(el)
                    ? { el, label: l.textContent.replace(/\*/g, '').replace(/\s+/g, ' ').trim(), req: /\*\s*(\([^)]*\))?\s*$/.test(l.textContent.trim()) } : null;
            }).filter(Boolean);
        },
        clear(scope) {
            scope = bodyOf(scope);
            if (!scope) return;
            scope.querySelectorAll('.ipd-invalid').forEach(x => (undo.get(x) || (() => x.classList.remove('is-invalid', 'ipd-invalid', 'ipd-invalid-mark')))());
            scope.querySelectorAll('.ipd-invalid-box').forEach(x => x.classList.remove('ipd-invalid-box'));
            scope.querySelectorAll('.ipd-fb, .ipd-form-alert').forEach(x => x.remove());
        },
        /** Scrolls a field into the middle of its form and puts the cursor in it (a select2 box gets the focus, not opened). */
        focus(el) {
            const b = boxOf(el);
            b.scrollIntoView({ behavior: 'smooth', block: 'center' });
            const f = b !== el ? b.querySelector('.select2-selection') : isCtl(el) ? el : el.querySelector('input:not([type="hidden"]), select, textarea, button');
            f?.focus({ preventScroll: true });
        },
        show(scope, bad, title) {
            scope = bodyOf(scope);
            bad = (bad || []).filter(b => b && b.el);
            if (!scope || !bad.length) return false;
            form.clear(scope);
            let alert = null;
            bad.forEach(b => {
                const el = b.el, box = boxOf(el), jq = box !== el && window.jQuery ? window.jQuery(el) : null;
                const evs = el.tagName === 'CANVAS' ? ['pointerup'] : ['input', 'change'];
                el.classList.add('ipd-invalid', isCtl(el) ? 'is-invalid' : 'ipd-invalid-mark');
                if (box !== el) box.classList.add('ipd-invalid-box');
                const fb = document.createElement('div');
                fb.className = 'invalid-feedback d-block ipd-fb';
                fb.textContent = b.msg || 'Required';
                (el.closest('.input-group') || box).insertAdjacentElement('afterend', fb);
                const off = () => {
                    evs.forEach(t => el.removeEventListener(t, off)); jq?.off('change.ipdForm');
                    el.classList.remove('is-invalid', 'ipd-invalid', 'ipd-invalid-mark'); box.classList.remove('ipd-invalid-box'); fb.remove(); undo.delete(el);
                    if (alert && !scope.querySelector('.ipd-invalid')) alert.remove();
                };
                undo.set(el, off);
                evs.forEach(t => el.addEventListener(t, off));
                jq?.on('change.ipdForm', off);
            });
            if (title) {
                // the list goes at the top of the card the fields are in (a tab with several forms), else of the scope
                const card = bad[0].el.closest('.ipdx-card, .reg-section-body');
                const at = card && card !== scope && scope.contains(card) && bad.every(b => card.contains(b.el)) ? card : scope;
                alert = document.createElement('div');
                alert.className = 'alert alert-danger py-2 px-3 small ipd-form-alert';
                alert.setAttribute('role', 'alert');
                alert.innerHTML = `<i class="bi bi-exclamation-circle me-1"></i><b>${Ipd.esc(title)}</b><div class="d-flex flex-wrap gap-1 mt-1">${bad.map((b, i) =>
                    `<a href="#" class="badge rounded-pill bg-white border border-danger-subtle text-danger-emphasis text-decoration-none text-wrap text-start" data-ipd-fix="${i}">${Ipd.esc(b.label || form.labelOf(b.el) || b.msg || 'field')}</a>`).join('')}</div>`;
                alert.addEventListener('click', e => { const a = e.target.closest('[data-ipd-fix]'); if (a) { e.preventDefault(); form.focus(bad[Number(a.dataset.ipdFix)].el); } });
                at.insertAdjacentElement('afterbegin', alert);
            }
            form.focus(bad[0].el);
            return true;
        },
        /** One field (or a group / a signature pad) with its reason under it; false when it is not on the screen. */
        mark(el, msg, title) {
            if (!el || !el.isConnected || !shown(el)) return false;
            const scope = el.closest('.modal-body') || el.closest('.ipdx-card, .reg-section-body, form, .tab-pane') || el.parentElement;
            return form.show(scope, [{ el, msg }], title);
        },
        /** Empty required fields of a scope (element, .modal or selector) and the form's own rules (more: [{ el, msg, label }],
         *  falsy entries skipped), marked together in the order of the form, first one focused; true when nothing is wrong. */
        check(scope, title, more) {
            const s = bodyOf(typeof scope === 'string' ? document.querySelector(scope) : scope);
            if (!s) return true;
            form.clear(s);
            const own = (more || []).filter(b => b && b.el && b.el.isConnected && shown(b.el));
            const bad = form.fields(s).filter(f => f.req && !String(f.el.value ?? '').trim() && !own.some(b => b.el === f.el))
                .map(f => ({ el: f.el, label: f.label, msg: 'Required' })).concat(own)
                .sort((a, b) => a.el === b.el ? 0 : a.el.compareDocumentPosition(b.el) & Node.DOCUMENT_POSITION_FOLLOWING ? -1 : 1);
            if (!bad.length) return true;
            form.show(s, bad, title || (bad.length > 1 ? `Fill the ${bad.length} highlighted fields` : 'Fill the highlighted field'));
            return false;
        },
        /** The field names a message asks for ("Enter before signing: a, b and c." / "Enter the a and the b before ..."). */
        names(msg) {
            const t = String(msg || '').replace(/\([^)]*\)/g, ' ').replace(/\s+/g, ' ').trim().replace(/\s*\.$/, '');
            const m = /before (?:signing|saving)\s*:\s*(.+)$/i.exec(t) || /^(?:enter|choose|select|fill in|give|pick)\s+(?:the\s+|a\s+|an\s+|at least one\s+)?(.+?)(?:\s+before\b.*|\s+first\b.*)?$/i.exec(t)
                || /[:;]\s*(?:[^:;]*\band\s+)?(?:enter|choose|select|give)\s+(?:the\s+|a\s+|an\s+)?([^:;]+?)(?:\s+before\b.*|\s+first\b.*)?$/i.exec(t);
            return m ? m[1].split(/,|;|\band\s+(?:the\s+|a\s+|an\s+)?/i).map(norm).filter(x => x.length >= 3) : [];
        },
        /** The open form: the top modal, else the active tab of the page. */
        current() {
            const ms = [...document.querySelectorAll('.modal.show')];
            if (ms.length) return ms[ms.length - 1].querySelector('.modal-body') || ms[ms.length - 1];
            return document.querySelector('.ipdx-content > .tab-pane.active') || null;
        },
        /** The best field for one name of a message: the same name 100, one inside the other 80, two or more shared words 40+;
         *  a label without the first word of the name (the thing asked for: "the doctor who decided the code status") 35 at most. */
        best(fields, n, taken) {
            const nw = words(n), nj = nw.join(' '), head = nw[0];
            if (!nw.length) return null;
            let best = null, top = 0;
            fields.forEach(f => {
                if (taken.includes(f.el)) return;
                const ln = norm(f.label), lw0 = words(f.label), lw = allWords(f.label), lj = lw0.join(' ');
                const ov = nw.reduce((s, w) => s + hit(w, lw), 0), cnt = nw.filter(w => hit(w, lw) > 0).length, hd = hit(head, lw);
                let score = ln === n || (lj && lj === nj) ? 100
                    : lj.length >= 4 && nj.length >= 4 && (has(lj, nj) || has(nj, lj)) ? 80
                    : cnt >= 2 ? 40 + ov + hd / 2
                    : cnt === 1 && hd && lw0.length <= 2 ? 30 : 0;
                if (score < 100 && !hd) score = Math.min(score, 35);
                if (score > top) { top = score; best = f; }
            });
            return best;
        },
        fromMessage(msg) {
            const scope = form.current(), names = form.names(msg);
            if (!scope || !names.length) return false;
            const fields = form.fields(scope), bad = [];
            names.forEach(n => {
                const f = form.best(fields, n, bad.map(b => b.el));
                if (f) bad.push({ el: f.el, label: f.label, msg: 'Required' });
            });
            if (!bad.length) return false;
            if (bad.length === 1) bad[0].msg = msg;   // one field: the message in full under it (e.g. "at least 5 characters")
            form.show(scope, bad, bad.length > 1 ? msg : null);
            Ipd.toast('Not saved: fill the highlighted field' + (bad.length > 1 ? 's' : ''), 'error');
            return true;
        }
    };
    Ipd.form = form;
    window.Ipd = Ipd;
})();
