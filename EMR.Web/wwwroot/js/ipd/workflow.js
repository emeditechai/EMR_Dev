/* IPD Patient > the admission as one workflow (SQLScripts/2644). Config window.IpdFlow = { url } (encrypted, from the server).
   1. A bar under the banner: Admission > Care record > Discharge > Billing > Exit, with the next step for this login and a
      "Go" to the place where it is done (tab, section, button). A stage opens its list of steps.
   2. Validation messages (Ipd.error, "Not saved") show the steps that block them, each with the same "Go".
   3. Other scripts may put <span data-flow-slot="STEPKEY"></span> in their markup: it gets that step's "Go" (or nothing),
      or call IpdFlow.slotFor(message) to get the slot of the step a message is about.
   4. "Go" lands on the pending items themselves: tab scripts mark them with data-flow-target="STEPKEY" (a row, a form, a button);
      they are highlighted until clicked (or a few seconds), the first one scrolled to, with a note naming the step.
   "Go" is offered only when the user is allowed to do the step (canAct, worked out by the server from the permissions);
   otherwise the step shows "Needs an allowed user", or "Waiting for Dr A, Dr B" when only certain people can do it
   (actors, SQLScripts/2711: the countersign is done by the doctor who gave the order).
   A step that may be skipped (canSkip, SQLScripts/2712: the countersign) also shows "Skip": with a reason, for a user holding
   the skip right; the skip is recorded on each order with the name and the time. The step itself is checked again where it is done. */
(function () {
    'use strict';
    const F = window.IpdFlow;
    if (!F || !F.url || !window.Ipd) return;
    const host = document.getElementById('ipdFlow'), E = v => Ipd.esc(v);
    const STAGES = [['ADMISSION', 'Admission', 'bi-person-plus'], ['CARE', 'Care record', 'bi-journal-medical'], ['DISCHARGE', 'Discharge', 'bi-door-open'],
        ['BILLING', 'Billing', 'bi-receipt'], ['EXIT', 'Exit', 'bi-box-arrow-right']];
    const ICON = { DONE: 'bi-check-circle-fill', TODO: 'bi-circle', WAIT: 'bi-hourglass-split', MISS: 'bi-x-circle' };
    const DTYPE = { NORMAL: 'Normal discharge', TRANSFER: 'Transfer', LAMA: 'LAMA', DAMA: 'DAMA', DEATH: 'Death', ABSCONDED: 'Absconded' };
    // where a step is done on this page: a sub-section to open, a button to press, or a block to show
    const HINT = {
        ALLERGY: { click: '[data-gap="allergy"]', banner: true },
        DOC_ASSESS: { pane: 'assess' }, NURS_ASSESS: { pane: 'assess' }, COUNTERSIGN: { pane: 'orders' }, DRAFT_NOTES: { pane: 'notes' },
        MED_RECON: { focus: '#gapRecon' }, ESCALATION: { focus: '#gapEscC' }, RESTRAINT: { focus: '#gapSafety' }, TRANSFUSION: { focus: '#gapSafety' },
        ADVICE: { click: '[data-act="advise"]' }, SUMMARY: { click: '[data-act="summary"]' }, GATEPASS: { focus: '[data-act="gatePass"]' },
        CLEAR_PHARMACY: { click: '[data-act="clear"][data-dept="PHARMACY"]' }, CLEAR_LAB: { click: '[data-act="clear"][data-dept="LAB"]' },
        CLEAR_NURSING: { click: '[data-act="clear"][data-dept="NURSING"]' }, CLEAR_TPA: { click: '[data-act="clear"][data-dept="TPA"]' },
        FINAL_BILL: { focus: '#fbSave' }, SETTLE: { focus: '#bbRefund' }, LAMA: { focus: '[data-act="lama"]' }, DEATH: { focus: '[data-act="death"]' }
    };
    // what a validation message is about (the messages come from the procedures)
    const RULES = [
        [/nursing initial assessment/i, 'NURS_ASSESS'], [/doctor'?s initial assessment/i, 'DOC_ASSESS'], [/countersign/i, 'COUNTERSIGN'],
        [/progress note/i, 'DRAFT_NOTES'], [/medication reconciliation/i, 'MED_RECON'], [/escalation/i, 'ESCALATION'], [/infusion/i, 'INFUSION'],
        [/restraint/i, 'RESTRAINT'], [/transfusion/i, 'TRANSFUSION'], [/allergy status/i, 'ALLERGY'], [/general consent|admission consent/i, 'CONSENT'],
        // only the wording of a prerequisite (a message ending "... before the final bill / gate pass" is not about that step)
        [/advise the discharge/i, 'ADVICE'], [/clearances? (are |is )?pending/i, 'CLEAR_*'], [/(discharge|death) summary must be signed/i, 'SUMMARY'],
        [/LAMA \/ DAMA form/i, 'LAMA'], [/record the death/i, 'DEATH'], [/make the final bill|final bill is up to|cancel the bill and bill/i, 'FINAL_BILL'],
        [/balance is not paid|excess advance|refund it/i, 'SETTLE']
    ];

    let steps = [], data = {}, openStage = null, loading = null, loadedAt = 0;
    const find = k => steps.find(s => s.key === k);
    const detailOf = s => (s.key === 'ADVICE' && s.detail ? DTYPE[s.detail] || s.detail : s.detail || '') + (s.amount ? ' ' + Ipd.money(s.amount) : '');

    async function load() {
        if (loading) return loading;
        loading = (async () => {
            try { data = await Ipd.get(F.url) || {}; steps = data.steps || []; loadedAt = Date.now(); render(); }
            catch { /* the bar keeps what it showed */ }
            finally { loading = null; }
        })();
        return loading;
    }

    // ── the bar ──
    const skipHtml = (s, small) => s.state === 'TODO' && s.canSkip && F.skipUrl
        ? ` <button type="button" class="btn ${small ? 'btn-xs' : 'btn-sm'} btn-outline-secondary flow-skip" data-flow-skip="${E(s.key)}" title="Skip this step with a reason (recorded with your name and the time)"><i class="bi bi-skip-forward me-1"></i>Skip</button>` : '';
    const goHtml = (s, small) => s.state !== 'TODO' ? '' : goOnly(s, small) + skipHtml(s, small);
    const goOnly = (s, small) => s.canAct ? `<button type="button" class="btn ${small ? 'btn-xs' : 'btn-sm'} btn-primary flow-go" data-flow-go="${E(s.key)}"><i class="bi bi-arrow-right-circle me-1"></i>Go</button>`
        : s.actors ? `<span class="flow-nogo" title="Only they can do this step, each with their own login"><i class="bi bi-person-check me-1"></i>Waiting for ${E(s.actors)}</span>`
        : '<span class="flow-nogo" title="Your login is not allowed to do this step: a user with that permission does it"><i class="bi bi-lock me-1"></i>Needs an allowed user</span>';
    // skip a step (the countersign of every pending verbal / telephone order) with a reason
    async function skip(key) {
        const s = find(key);
        if (!s || !s.canSkip || key !== 'COUNTERSIGN') return;
        const reason = await Ipd.reason(`Skip "${s.title}"?`, 'Reason (recorded on each order with your name and the time; the doctor can still countersign later)');
        if (!reason) return;
        const r = await Ipd.post(F.skipUrl, { admissionId: F.admissionId, reason });
        if (!r || !r.success) { Ipd.error(r?.error); return; }
        const n = Number(r.data?.Skipped ?? r.data?.skipped) || 0;
        Ipd.toast(n ? `Countersign skipped for ${n} order(s)` : 'Countersign skipped');
        document.dispatchEvent(new CustomEvent('ipd:countersign-skipped'));
        load();
    }
    const waitName = s => E(s.title) + (s.actors ? ` (${E(s.actors)})` : '');
    const stageState = l => !l.length ? 'none' : l.every(s => s.state === 'DONE') ? 'done' : l.some(s => s.state === 'TODO') ? 'todo'
        : l.some(s => s.state === 'MISS') ? 'miss' : 'wait';

    function render() {
        if (!host) { fillSlots(document); return; }
        if (!steps.length) { host.classList.add('d-none'); return; }
        host.classList.remove('d-none');
        const by = k => steps.filter(s => s.stage === k);
        const next = steps.find(s => s.state === 'TODO' && s.canAct), others = steps.filter(s => s.state === 'TODO' && !s.canAct);
        const finished = steps.every(s => s.state === 'DONE' || s.state === 'MISS');
        const stages = STAGES.map(([k, t, i]) => {
            const l = by(k), st = stageState(l), n = l.filter(s => s.state === 'TODO').length;
            const sub = st === 'done' ? 'Done' : n ? `${n} to do` : st === 'miss' ? 'Not done' : st === 'wait' ? 'Later' : '';
            return `<button type="button" class="flow-stage ${st} ${openStage === k ? 'sel' : ''}" data-flow-stage="${k}" aria-expanded="${openStage === k}">
                <span class="flow-dot"><i class="bi ${st === 'done' ? 'bi-check-lg' : i}"></i></span><span class="flow-st-t">${t}<small>${sub}</small></span></button>`;
        }).join('<span class="flow-line" aria-hidden="true"></span>');
        const nextHtml = next
            ? `<span class="flow-next-l">Next step</span><span class="flow-next-t"><b>${E(next.title)}</b>${detailOf(next) ? `<small>${E(detailOf(next))}</small>` : ''}</span>${goHtml(next)}`
            : finished ? '<span class="text-success"><i class="bi bi-check-circle-fill me-1"></i>Every step of this admission is done.</span>'
            : others.length ? `<span class="text-muted"><i class="bi bi-people me-1"></i>Nothing for your login now. Waiting for: ${others.map(waitName).join(', ')}.</span>`
            : '<span class="text-muted">Nothing to do now: the next steps come later.</span>';
        host.innerHTML = `<div class="flow-bar"><div class="flow-stages">${stages}</div>
            <div class="flow-next">${nextHtml}${next && others.length ? `<button type="button" class="flow-others" data-flow-stage="${others[0].stage}" title="${others.map(waitName).join(', ')}"><i class="bi bi-people me-1"></i>${others.length} step(s) for other users</button>` : ''}</div></div>
            ${openStage ? panel(openStage) : ''}`;
        fillSlots(document);
    }
    function panel(k) {
        const l = steps.filter(s => s.stage === k);
        return `<div class="flow-panel">${l.map(s => `<div class="flow-row ${s.state.toLowerCase()}"><i class="bi ${ICON[s.state] || 'bi-circle'}"></i>
            <span class="flow-row-t"><b>${E(s.title)}</b>${detailOf(s) ? `<small>${E(detailOf(s))}</small>` : ''}</span>
            ${s.state === 'DONE' && s.doneAt ? `<small class="text-muted text-nowrap">${Ipd.dt(s.doneAt)}</small>` : s.state === 'WAIT' ? '<small class="text-muted">Later</small>' : s.state === 'MISS' ? '<small class="text-danger">Not done</small>' : ''}
            ${goHtml(s, true)}</div>`).join('')}</div>`;
    }

    // ── slots other scripts put in their markup ──
    function fillSlots(root) {
        (root || document).querySelectorAll('[data-flow-slot]').forEach(el => {
            const s = find(el.dataset.flowSlot);
            el.innerHTML = s ? goHtml(s, true) : '';
        });
    }
    const keysFor = msg => { const k = new Set(); RULES.forEach(([re, key]) => { if (re.test(msg || '')) k.add(key); }); return k; };
    const stepsFor = msg => { const k = keysFor(msg); return steps.filter(s => s.state === 'TODO' && (k.has(s.key) || (k.has('CLEAR_*') && s.key.startsWith('CLEAR_')))); };

    // ── going to where a step is done ──
    const sleep = ms => new Promise(r => setTimeout(r, ms));
    const visible = el => !!el && !!(el.offsetWidth || el.offsetHeight || el.getClientRects().length);
    function waitFor(sel, ms = 6000) {
        return new Promise(res => {
            const t0 = Date.now();
            (function poll() {
                const el = [...document.querySelectorAll(sel)].find(visible);
                if (el) return res(el);
                if (Date.now() - t0 > ms) return res(null);
                setTimeout(poll, 120);
            })();
        });
    }
    function flash(el) {
        el.scrollIntoView({ behavior: 'smooth', block: 'center' });
        el.classList.add('flow-flash'); setTimeout(() => el.classList.remove('flow-flash'), 2400);
    }
    function openTab(tab) {
        const b = document.querySelector(`.ipd-tabs [data-tab="${tab}"]`);
        if (b && !b.classList.contains('active')) b.click();
        return !!b;
    }
    async function closeDialogs() {
        let waited = false;
        if (window.Swal && Swal.isVisible()) { Swal.close(); waited = true; }
        document.querySelectorAll('.modal.show').forEach(m => { bootstrap.Modal.getInstance(m)?.hide(); waited = true; });
        if (waited) await sleep(380);
    }
    // the pending items of a step: all highlighted, the first scrolled to the middle (again after late content above moves it)
    function highlight(els, s) {
        document.querySelectorAll('.flow-target').forEach(x => x.classList.remove('flow-target'));
        const first = els[0];
        els.forEach(el => el.classList.add('flow-target'));
        first.scrollIntoView({ behavior: 'smooth', block: 'center' });
        const recenter = () => { const r = first.getBoundingClientRect(); if (r.top < 70 || r.bottom > window.innerHeight - 20) first.scrollIntoView({ behavior: 'smooth', block: 'center' }); };
        setTimeout(recenter, 700); setTimeout(recenter, 1600);
        const off = () => { els.forEach(el => el.classList.remove('flow-target')); document.removeEventListener('click', onClick, true); };
        const onClick = e => { if (els.some(el => el.contains(e.target))) off(); };
        setTimeout(() => document.addEventListener('click', onClick, true), 0);
        setTimeout(off, 10000);
        Ipd.toast(`${s.title}: ${els.length > 1 ? els.length + ' items highlighted' : 'highlighted'} below`, 'info');
    }
    async function go(key) {
        const s = find(key);
        if (!s || !s.canAct) return;
        await closeDialogs();
        if (key === 'BED_READY') { if (data.bedBoard) window.location.href = data.bedBoard; return; }
        const h = HINT[key] || {}, scope = s.tab && !h.banner ? `#tab-${s.tab} ` : '';
        if (s.tab && !h.banner) openTab(s.tab);
        if (h.pane) { const p = await waitFor(`${scope}[data-pane="${h.pane}"]`); if (p && !p.classList.contains('active')) p.click(); await sleep(150); }
        const sel = h.click || h.focus;
        if (sel) {
            const el = await waitFor(sel.split(',').map(x => scope + x.trim()).join(', '));
            if (el) { flash(el); if (h.click) setTimeout(() => el.click(), 300); return; }
        }
        // the pending items themselves (marked by the tab scripts), once the tab has drawn them
        const tsel = `${scope}[data-flow-target~="${key}"]`;
        if (await waitFor(tsel, 4000)) { highlight([...document.querySelectorAll(tsel)].filter(visible), s); return; }
        // else the sub-section the step is in, else the tab
        const area = h.pane && [...document.querySelectorAll(`${scope}#clinPane, ${scope}#nurPane`)].find(visible);
        if (area) { flash(area); return; }
        const pane = document.getElementById('tab-' + s.tab);
        if (pane) pane.scrollIntoView({ behavior: 'smooth', block: 'start' });
    }

    // ── validation messages: the message, then what blocks it with a "Go" ──
    function tabFromText(msg) {
        const m = /\(([^()]+?) tab\)|on the ([A-Z][\w /&]+?) tab/.exec(msg || '');
        const name = m && (m[1] || m[2]);
        if (!name) return null;
        const b = [...document.querySelectorAll('.ipd-tabs [data-tab]')].find(x => x.textContent.trim().toLowerCase() === name.trim().toLowerCase());
        return b ? { key: b.dataset.tab, title: b.textContent.trim() } : null;
    }
    function guideHtml(msg) {
        const list = stepsFor(msg);
        if (list.length)
            return `<div class="flow-guide-h">${list.length > 1 ? 'Do these first' : 'Do this first'}</div>` + list.map(s =>
                `<div class="flow-g-row"><span class="flow-row-t"><b>${E(s.title)}</b>${detailOf(s) ? `<small>${E(detailOf(s))}</small>` : ''}</span>${goHtml(s, true)}</div>`).join('');
        const t = tabFromText(msg);
        return t ? `<div class="flow-guide-h">Where</div><div class="flow-g-row"><span class="flow-row-t"><b>${E(t.title)}</b></span>
            <button type="button" class="btn btn-xs btn-primary flow-go" data-flow-tab="${E(t.key)}"><i class="bi bi-arrow-right-circle me-1"></i>Open</button></div>` : '';
    }
    async function explain(msg) {
        if (!window.Swal) return;
        const shown = Swal.fire({ icon: 'error', title: 'Not saved', html: `<div class="flow-msg">${E(msg || 'The request failed.')}</div><div class="flow-guide" id="flowGuide"></div>` });
        if (Date.now() - loadedAt > 1500) await load();   // the latest state: the guide shows only what is still open
        const g = document.getElementById('flowGuide');
        if (g) g.innerHTML = guideHtml(msg);
        return shown;
    }

    // ── events ──
    document.addEventListener('click', e => {
        const goBtn = e.target.closest('[data-flow-go]');
        if (goBtn) { e.preventDefault(); go(goBtn.dataset.flowGo); return; }
        const skipBtn = e.target.closest('[data-flow-skip]');
        if (skipBtn) { e.preventDefault(); skip(skipBtn.dataset.flowSkip); return; }
        const tabBtn = e.target.closest('[data-flow-tab]');
        if (tabBtn) { e.preventDefault(); closeDialogs().then(() => openTab(tabBtn.dataset.flowTab)); return; }
        const st = e.target.closest('[data-flow-stage]');
        if (st && host && host.contains(st)) { openStage = openStage === st.dataset.flowStage ? null : st.dataset.flowStage; render(); }
    });
    let saveTimer = null;
    document.addEventListener('ipd:saved', () => { clearTimeout(saveTimer); saveTimer = setTimeout(load, 700); });   // after any change on the page
    document.querySelectorAll('.ipd-tabs [data-tab]').forEach(b => b.addEventListener('shown.bs.tab', () => { if (Date.now() - loadedAt > 20000) load(); }));
    const content = document.querySelector('.ipdx-content');
    if (content && window.MutationObserver)
        new MutationObserver(ms => {
            if (ms.some(m => [...m.addedNodes].some(n => n.nodeType === 1 && (n.matches('[data-flow-slot]') || n.querySelector('[data-flow-slot]'))))) fillSlots(content);
        }).observe(content, { childList: true, subtree: true });

    Object.assign(F, {
        refresh: load, explain, go,
        /** The slot of the step a message is about (or ''), for lists of reasons rendered by other scripts. */
        slotFor: msg => { const k = [...keysFor(msg)].find(x => x !== 'CLEAR_*'); return k ? `<span data-flow-slot="${k}"></span>` : ''; }
    });
    load();
})();
