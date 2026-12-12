/* IPD > OT Schedule (Phase 8, SQLScripts/2492). Config window.OtPage = { base, can: { book, cancel, patient } }.
   Layout (2026-12-12): coloured KPI cards that filter the cases by status; a theatre timeline (one row per OT, hour scale fitted
   to the day's cases, a red "now" line on today, overlapping cases in lanes, click a free time to book that OT); the day's case
   list in start-time order with checklist progress and Change / Cancel. Patient links come from the server, encrypted (D.links).
   Refreshes every minute while visible; ← / → change the day, T today. */
(function () {
    'use strict';
    const P = window.OtPage, E = v => Ipd.esc(v), $ = id => document.getElementById(id);
    let D = null, seq = 0, busy = false, loadedAt = 0, failed = '', filter = '';
    const iso = d => new Date(d.getTime() - d.getTimezoneOffset() * 60000).toISOString().slice(0, 10);
    const hm = d => new Date(d).toLocaleTimeString('en-US', { hour: '2-digit', minute: '2-digit', hour12: false });
    const clock = d => d.toLocaleTimeString('en-US', { hour: '2-digit', minute: '2-digit' });
    const ST = { SCHEDULED: 'Scheduled', IN_OT: 'In OT', COMPLETED: 'Completed', CANCELLED: 'Cancelled' };
    const HOUR = 3600000;

    // ── header stamp / errors ───────────────────────────────────────────────────────────────────────────────
    function stamp() {
        const s = $('asOf');
        if (busy && !D) { s.innerHTML = '<i class="bi bi-arrow-repeat bb-spin"></i>Loading…'; return; }
        if (failed) { s.innerHTML = '<i class="bi bi-exclamation-triangle-fill"></i>Not updated'; s.title = failed; s.classList.add('bad'); return; }
        s.title = ''; s.classList.remove('bad');
        s.innerHTML = busy ? '<i class="bi bi-arrow-repeat bb-spin"></i>Updating…' : `<span class="bb-dot"></span>Live · ${clock(new Date(loadedAt))}`;
    }
    function showError(msg) { const b = $('otError'); b.textContent = msg || ''; b.classList.toggle('d-none', !msg); }
    function dayLabel() {
        const d = new Date($('day').value + 'T00:00'), t = new Date(); t.setHours(0, 0, 0, 0);
        const diff = Math.round((d - t) / 86400000);
        const rel = diff === 0 ? 'Today' : diff === 1 ? 'Tomorrow' : diff === -1 ? 'Yesterday' : '';
        $('dayLabel').innerHTML = isNaN(d) ? '' : `${rel ? `<span class="ots-rel ${diff === 0 ? 'today' : ''}">${rel}</span>` : ''}${E(d.toLocaleDateString('en-GB', { weekday: 'long', day: '2-digit', month: 'short', year: 'numeric' }))}`;
    }

    async function load() {
        const my = ++seq; busy = true; stamp(); dayLabel();
        try {
            const d = await Ipd.get(`${P.base}ScheduleData?date=${encodeURIComponent($('day').value)}&otId=${encodeURIComponent($('otFilter').value)}&includeCancelled=${$('showCancelled').checked}`);
            if (my !== seq) return;
            D = d || {}; failed = ''; loadedAt = Date.now(); showError('');
            if ($('otFilter').options.length === 1) (D.ots || []).forEach(o => $('otFilter').add(new Option(o.OtName, o.OtId)));
            render();
        } catch (e) {
            if (my !== seq) return;
            failed = e.message;
            if (!D) { $('kpis').innerHTML = ''; $('board').innerHTML = ''; $('cases').innerHTML = ''; showError(e.message); }
            else showError('Could not refresh: ' + e.message + ' · showing the last data.');
        } finally { if (my === seq) { busy = false; stamp(); } }
    }

    // ── KPI cards (filters) ─────────────────────────────────────────────────────────────────────────────────
    const KPIS = [
        { key: '', label: 'Cases', icon: 'bi-calendar2-check', tone: 'indigo', test: b => b.Status !== 'CANCELLED' },
        { key: 'SCHEDULED', label: 'Scheduled', icon: 'bi-clock', tone: 'blue', test: b => b.Status === 'SCHEDULED' },
        { key: 'IN_OT', label: 'In OT now', icon: 'bi-heart-pulse-fill', tone: 'red', test: b => b.Status === 'IN_OT' },
        { key: 'COMPLETED', label: 'Completed', icon: 'bi-check2-circle', tone: 'green', test: b => b.Status === 'COMPLETED' },
        { key: 'EMERGENCY', label: 'Emergency', icon: 'bi-lightning-charge-fill', tone: 'amber', test: b => b.Status !== 'CANCELLED' && b.SurgeryType === 'EMERGENCY' }
    ];
    const kpiOf = key => KPIS.find(k => k.key === key) || KPIS[0];
    function renderKpis(ots, bk) {
        const live = bk.filter(b => b.Status !== 'CANCELLED');
        const mins = live.reduce((a, b) => a + Math.max(0, new Date(b.ScheduledEnd) - new Date(b.ScheduledStart)) / 60000, 0);
        const util = ots.length ? Math.round(mins / (ots.length * 600) * 100) : 0;
        $('kpis').innerHTML = KPIS.map(k => {
            const n = bk.filter(k.test).length, on = filter === k.key;
            const sub = k.key === '' ? `${ots.length} OT${ots.length === 1 ? '' : 's'}` : k.key === 'IN_OT' ? 'surgery under way' : k.key === 'EMERGENCY' ? 'cases' : k.key === 'SCHEDULED' ? 'to start' : 'this day';
            return `<button type="button" class="ots-kpi t-${k.tone}${on ? ' active' : ''}${k.key && !n ? ' quiet' : ''}" data-kpi="${k.key}" aria-pressed="${on}">
                <span class="ots-kpi-ico"><i class="bi ${k.icon}"></i></span><span class="ots-kpi-txt"><small>${k.label}</small><b>${n}</b><span>${sub}</span></span></button>`;
        }).join('')
            + `<div class="ots-kpi t-violet static"><span class="ots-kpi-ico"><i class="bi bi-hourglass-split"></i></span><span class="ots-kpi-txt"><small>Booked hours</small><b>${(mins / 60).toFixed(1)}</b>
                <span>${util}% of 10 h per OT</span><span class="occ-bar ots-util"><span style="width:${Math.min(100, util)}%"></span></span></span></div>`;
    }

    // ── timeline ────────────────────────────────────────────────────────────────────────────────────────────
    function windowOf(day0, bk) {
        // 06-22 by default, widened to the day's cases (whole hours, 00-24 at most)
        let from = 6, to = 22;
        bk.forEach(b => {
            const s = (new Date(b.ScheduledStart) - day0) / HOUR, e = (new Date(b.ScheduledEnd) - day0) / HOUR;
            from = Math.min(from, Math.max(0, Math.floor(s))); to = Math.max(to, Math.min(24, Math.ceil(e)));
        });
        return [from, Math.max(to, from + 1)];
    }
    function lanes(list) {
        // overlapping cases of one OT go in separate lanes
        const ends = [];
        return list.map(b => {
            const s = new Date(b.ScheduledStart).getTime();
            let l = ends.findIndex(e => e <= s); if (l < 0) { l = ends.length; ends.push(0); }
            ends[l] = new Date(b.ScheduledEnd).getTime();
            return { b, lane: l };
        });
    }
    function renderTimeline(ots, bk) {
        const day0 = new Date($('day').value + 'T00:00').getTime();
        const [from, to] = windowOf(day0, bk), span = (to - from) * HOUR, x = t => ((t - day0 - from * HOUR) / span) * 100;
        const hours = []; for (let h = from; h <= to; h++) hours.push(h);
        const step = to - from > 14 ? 2 : 1;
        const now = Date.now(), nowX = now >= day0 + from * HOUR && now <= day0 + to * HOUR ? x(now) : null;
        const grid = hours.map(h => `<span style="left:${x(day0 + h * HOUR)}%"></span>`).join('');
        const scale = `<div class="ots-row ots-scale"><div class="ots-rowhead"><span class="small text-muted">Theatre</span></div><div class="ots-track">
            ${hours.filter(h => (h - from) % step === 0).map(h => `<span class="ots-hour" style="left:${x(day0 + h * HOUR)}%">${String(h).padStart(2, '0')}:00</span>`).join('')}
            ${nowX != null ? `<span class="ots-now-tag" style="left:${nowX}%">${hm(now)}</span>` : ''}</div></div>`;
        $('tlSub').textContent = `${String(from).padStart(2, '0')}:00 – ${String(to).padStart(2, '0')}:00 · one row per OT${P.can.book ? ' · click a free time to book it' : ''}`;
        const test = kpiOf(filter).test;
        const rows = ots.map(o => {
            const mine = bk.filter(b => b.OtId === o.OtId).sort((a, b) => new Date(a.ScheduledStart) - new Date(b.ScheduledStart));
            const placed = lanes(mine), nl = Math.max(1, ...placed.map(p => p.lane + 1));
            const mins = mine.filter(b => b.Status !== 'CANCELLED').reduce((a, b) => a + Math.max(0, new Date(b.ScheduledEnd) - new Date(b.ScheduledStart)) / 60000, 0);
            const blocks = placed.map(({ b, lane }) => {
                const s = Math.max(0, x(new Date(b.ScheduledStart).getTime())), e = Math.min(100, x(new Date(b.ScheduledEnd).getTime()));
                const emg = b.SurgeryType === 'EMERGENCY', dim = filter && !test(b);
                const tip = `${hm(b.ScheduledStart)}–${hm(b.ScheduledEnd)} · ${b.PatientName} · ${b.ProcedureName} · ${ST[b.Status] || b.Status}${b.SurgeonName ? ' · ' + b.SurgeonName : ''}`;
                return `<button type="button" class="ots-block ${b.Status}${emg ? ' emg' : ''}${dim ? ' dim' : ''}" data-id="${b.OtBookingId}"
                    style="left:${s}%;width:${Math.max(1.2, e - s)}%;top:calc(${lane} * var(--lane) + 6px)" title="${E(tip)}" aria-label="${E(tip)}">
                    <b>${hm(b.ScheduledStart)}</b> ${E(b.PatientName)}<small>${E(b.ProcedureName)}</small></button>`;
            }).join('');
            return `<div class="ots-row" style="--lanes:${nl}">
                <div class="ots-rowhead"><div class="d-flex justify-content-between align-items-start gap-2"><div class="min-w-0"><div class="ots-otname">${E(o.OtName)}</div>
                    <div class="ots-ottype">${E(o.OtType || '')}${o.EmergencyAvailable ? ' <span class="ots-emgtag" title="Takes emergencies"><i class="bi bi-lightning-charge-fill"></i>24×7</span>' : ''}</div>
                    <div class="ots-ottype">${mine.filter(b => b.Status !== 'CANCELLED').length} case${mine.length === 1 ? '' : 's'} · ${(mins / 60).toFixed(1)} h</div></div>
                    ${P.can.book ? `<button type="button" class="btn btn-sm ots-add" data-book="${o.OtId}" title="Book ${E(o.OtName)}" aria-label="Book ${E(o.OtName)}"><i class="bi bi-plus-lg"></i></button>` : ''}</div></div>
                <div class="ots-track${P.can.book ? ' bookable' : ''}" data-ot="${o.OtId}">${grid.replace(/<span/g, '<span class="ots-grid"')}${nowX != null ? `<i class="ots-now" style="left:${nowX}%"></i>` : ''}${blocks}
                    ${mine.length ? '' : '<span class="ots-free">Free all day</span>'}</div></div>`;
        }).join('');
        $('board').innerHTML = ots.length ? scale + rows : '<div class="ots-empty"><i class="bi bi-door-closed"></i>No active OT in this branch (Master › OT Master).</div>';
        $('board').dataset.from = from; $('board').dataset.to = to;
    }

    // ── case list ───────────────────────────────────────────────────────────────────────────────────────────
    function renderCases(ots, bk) {
        const name = Object.fromEntries(ots.map(o => [o.OtId, o.OtName])), test = kpiOf(filter).test;
        const list = bk.filter(b => filter ? test(b) : true).sort((a, b) => new Date(a.ScheduledStart) - new Date(b.ScheduledStart));
        const live = bk.filter(b => b.Status !== 'CANCELLED').length;
        $('caseCount').textContent = filter ? `${list.length} of ${live}` : live;
        const links = D.links || {};
        $('cases').innerHTML = list.map(b => {
            const url = P.can.patient ? links[b.AdmissionId] : null, done = Number(b.ChecklistsDone) || 0, emg = b.SurgeryType === 'EMERGENCY';
            const dur = Math.round((new Date(b.ScheduledEnd) - new Date(b.ScheduledStart)) / 60000);
            const actions = b.Status === 'SCHEDULED' ? [P.can.book && `<button type="button" class="btn btn-sm btn-outline-primary" data-edit="${b.OtBookingId}"><i class="bi bi-pencil me-1"></i>Change</button>`,
                P.can.cancel && `<button type="button" class="btn btn-sm btn-outline-danger" data-cancel="${b.OtBookingId}" title="Cancel booking" aria-label="Cancel booking"><i class="bi bi-x-lg"></i></button>`].filter(Boolean).join('') : '';
            return `<tr class="ots-case ${b.Status}${url ? ' link' : ''}" data-id="${b.OtBookingId}">
                <td class="text-nowrap"><div class="ots-time">${hm(b.ScheduledStart)} – ${hm(b.ScheduledEnd)}</div><div class="ots-ottype">${dur >= 60 ? Math.floor(dur / 60) + ' h ' : ''}${dur % 60 ? dur % 60 + ' min' : ''}</div></td>
                <td class="small fw-semibold">${E(name[b.OtId] || '')}</td>
                <td><div class="d-flex align-items-center gap-2"><span class="ots-avatar ${b.Gender === 'Female' ? 'f' : ''}" aria-hidden="true">${E((b.PatientName || '?').trim().charAt(0).toUpperCase())}</span>
                    <div class="min-w-0">${url ? `<a class="ots-pt" href="${E(url)}">${E(b.PatientName)}</a>` : `<span class="ots-pt">${E(b.PatientName)}</span>`}
                    <div class="ots-ottype">${E(b.AgeText || '')} ${E(b.Gender || '')} · ${E(b.IpNo)}</div><div class="ots-ottype">${E(b.WardName || '')} ${E(b.BedNumber || '')}</div></div></div></td>
                <td><div class="fw-semibold small">${E(b.ProcedureName)}${b.Laterality && b.Laterality !== 'NA' ? ` <span class="text-muted fw-normal">(${E(b.Laterality.toLowerCase())})</span>` : ''}</div>
                    <div class="d-flex flex-wrap gap-1 mt-1">${emg ? '<span class="ipd-pill alert"><i class="bi bi-lightning-charge-fill"></i>Emergency</span>' : '<span class="ipd-pill muted">Elective</span>'}
                    ${b.IsUnplannedReturn ? '<span class="ipd-pill alert">Return to OT</span>' : ''}</div><div class="ots-ottype mt-1">${E(b.BookingNo)}</div></td>
                <td class="small"><div><i class="bi bi-person-badge text-muted me-1"></i>${E(b.SurgeonName || '—')}</div>${b.AnaesthetistName || b.AnaesthesiaType ? `<div class="text-muted"><i class="bi bi-lungs me-1"></i>${E(b.AnaesthetistName || '')}${b.AnaesthesiaType ? ' · ' + E(b.AnaesthesiaType) : ''}</div>` : ''}</td>
                <td><div class="ots-check ${done >= 4 ? 'done' : ''}" title="${done} of 4 checklists done"><span class="occ-bar"><span style="width:${Math.min(100, done * 25)}%"></span></span><small>${done}/4</small></div></td>
                <td><span class="ot-st ${b.Status}">${ST[b.Status] || E(b.Status)}</span>${b.Status === 'IN_OT' && b.InOtAt ? `<div class="ots-ottype mt-1">since ${hm(b.InOtAt)}</div>` : ''}${b.Status === 'COMPLETED' && b.OutOtAt ? `<div class="ots-ottype mt-1">out ${hm(b.OutOtAt)}</div>` : ''}</td>
                <td class="text-end text-nowrap ots-noprint"><div class="d-inline-flex gap-1">${actions}</div></td></tr>`;
        }).join('') || `<tr><td colspan="8"><div class="ots-empty"><i class="bi bi-calendar2-x"></i>${bk.length ? 'No case matches the filter.' : 'No surgery booked for this day.'}
            ${!bk.length && P.can.book && (D.ots || []).length ? '<div class="mt-2"><button type="button" class="btn btn-sm btn-danger" data-booknew="1"><i class="bi bi-calendar-plus me-1"></i>Book OT</button></div>' : ''}</div></td></tr>`;
    }

    function render() {
        const ots = D.ots || [], bk = D.bookings || [];
        renderKpis(ots, bk); renderTimeline(ots, bk); renderCases(ots, bk);
    }

    // ── actions ─────────────────────────────────────────────────────────────────────────────────────────────
    const booking = id => (D?.bookings || []).find(x => x.OtBookingId === Number(id));
    function openPatient(id) { const b = booking(id), u = b && P.can.patient && (D.links || {})[b.AdmissionId]; if (u) window.location.href = u; }
    function book(otId, start) { IpdOtBook.open({ base: P.base, pickPatient: true, defaultOtId: otId || undefined, defaultStart: start, onSaved: load }); }
    async function cancel(id) {
        const reason = await Ipd.reason('Cancel this OT booking?'); if (reason == null) return;
        const r = await Ipd.post(P.base + 'Cancel?bookingId=' + encodeURIComponent(id), { reason });
        if (!r.success) return Ipd.error(r.error);
        Ipd.toast('OT booking cancelled'); load();
    }
    $('board').addEventListener('click', e => {
        const add = e.target.closest('[data-book]'), blk = e.target.closest('.ots-block'), track = e.target.closest('.ots-track.bookable');
        if (add) { const d = new Date($('day').value + 'T09:00'); return book(Number(add.dataset.book), d < new Date() ? undefined : d); }
        if (blk) return openPatient(blk.dataset.id);
        if (track && P.can.book) {
            // a click on a free part of the row books that OT at the clicked time (to the half hour), when it is still to come
            const r = track.getBoundingClientRect(); if (!r.width) return;
            const from = Number($('board').dataset.from), to = Number($('board').dataset.to);
            const h = from + (e.clientX - r.left) / r.width * (to - from), d = new Date($('day').value + 'T00:00');
            d.setMinutes(Math.round(h * 2) * 30);
            book(Number(track.dataset.ot), d > new Date() ? d : undefined);
        }
    });
    $('cases').addEventListener('click', e => {
        const edit = e.target.closest('[data-edit]'), can = e.target.closest('[data-cancel]');
        if (e.target.closest('[data-booknew]')) return book();
        if (edit) { const b = booking(edit.dataset.edit); return b && IpdOtBook.open({ base: P.base, booking: b, patientLabel: `${b.PatientName} · ${b.IpNo}`, onSaved: load }); }
        if (can) return cancel(can.dataset.cancel);
        if (e.target.closest('a, button')) return;
        const tr = e.target.closest('tr.ots-case.link'); if (tr) openPatient(tr.dataset.id);
    });
    $('kpis').addEventListener('click', e => { const k = e.target.closest('[data-kpi]'); if (!k || !D) return; filter = filter === k.dataset.kpi ? '' : k.dataset.kpi; render(); });
    $('bookNew')?.addEventListener('click', () => book());
    const shift = n => { const d = new Date($('day').value + 'T00:00'); d.setDate(d.getDate() + n); $('day').value = iso(d); load(); };
    $('prevDay').addEventListener('click', () => shift(-1)); $('nextDay').addEventListener('click', () => shift(1));
    $('today').addEventListener('click', () => { $('day').value = iso(new Date()); load(); });
    ['day', 'otFilter', 'showCancelled'].forEach(id => $(id).addEventListener('change', load));
    const modalOpen = () => !!document.querySelector('.modal.show, .swal2-container');
    document.addEventListener('keydown', e => {
        if (/^(INPUT|TEXTAREA|SELECT)$/.test(e.target.tagName) || e.target.isContentEditable || modalOpen() || e.ctrlKey || e.metaKey || e.altKey) return;
        if (e.key === 'ArrowLeft') shift(-1); else if (e.key === 'ArrowRight') shift(1);
        else if (e.key === 't' || e.key === 'T') $('today').click();
    });
    $('day').value = iso(new Date());
    load();
    setInterval(() => { if (!document.hidden && !modalOpen()) load(); }, 60000);
    document.addEventListener('visibilitychange', () => { if (!document.hidden && loadedAt && Date.now() - loadedAt > 60000) load(); });
})();
