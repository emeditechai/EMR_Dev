/* Ward Master > Create / Edit: visiting hours (SQLScripts/2630). The time slots are kept in the hidden VisitingSlotsJson
   ([{ name, from: "HH:mm", to: "HH:mm", days: "MON,TUE" | null }]); checked here before the form is posted, and again by the
   server (usp_Api_WardVisiting_Save). */
(function () {
    'use strict';
    const box = document.getElementById('vhSlots'), hidden = document.getElementById('VisitingSlotsJson');
    if (!box || !hidden) return;
    const DAYS = ['MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT', 'SUN'];
    const E = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
    let slots = [];
    try { slots = JSON.parse(hidden.value || '[]') || []; } catch { slots = []; }
    let seq = 0;

    function read() {
        return [...box.querySelectorAll('.vh-slot')].map(r => {
            const days = [...r.querySelectorAll('.vh-day input:checked')].map(c => c.value);
            return {
                name: r.querySelector('.vh-name').value.trim(), from: r.querySelector('.vh-from').value, to: r.querySelector('.vh-to').value,
                days: days.length === 0 || days.length === 7 ? null : days.join(',')
            };
        });
    }
    function render() {
        box.innerHTML = slots.length ? slots.map(s => {
            const id = 'vh' + (++seq), on = s.days ? s.days.split(',') : [];
            return `<div class="vh-slot">
                <input class="form-control form-control-sm vh-name" maxlength="40" placeholder="e.g. Morning" value="${E(s.name)}" aria-label="Slot name" />
                <div class="d-flex align-items-center gap-1"><input type="time" class="form-control form-control-sm vh-from" value="${E(s.from)}" aria-label="From" />
                    <span class="text-muted small">to</span><input type="time" class="form-control form-control-sm vh-to" value="${E(s.to)}" aria-label="To" /></div>
                <div class="vh-days" title="Leave all unticked for every day">${DAYS.map(d => `<label class="vh-day"><input type="checkbox" value="${d}" ${on.includes(d) ? 'checked' : ''} /><span>${d.charAt(0) + d.slice(1).toLowerCase()}</span></label>`).join('')}
                    <span class="vh-every small text-muted ms-1">${on.length && on.length < 7 ? '' : 'every day'}</span></div>
                <button type="button" class="btn btn-sm btn-link text-danger vh-rm" title="Remove" id="${id}"><i class="bi bi-trash"></i></button></div>`;
        }).join('') : '<div class="small text-muted">No visiting hours set: the visiting card will say "ask the ward".</div>';
    }
    function sync() { slots = read(); hidden.value = JSON.stringify(slots); }

    document.getElementById('vhAdd').addEventListener('click', () => {
        slots = read();
        const first = !slots.length;
        slots.push({ name: first ? 'Morning' : (slots.length === 1 ? 'Evening' : ''), from: first ? '10:00' : (slots.length === 1 ? '17:00' : ''), to: first ? '11:00' : (slots.length === 1 ? '19:00' : ''), days: null });
        render(); sync();
        box.querySelector('.vh-slot:last-child .vh-name')?.focus();
    });
    box.addEventListener('click', e => { const b = e.target.closest('.vh-rm'); if (!b) return; b.closest('.vh-slot').remove(); sync(); render(); });
    box.addEventListener('change', e => {
        if (e.target.closest('.vh-day')) {
            const r = e.target.closest('.vh-slot'), n = r.querySelectorAll('.vh-day input:checked').length;
            r.querySelector('.vh-every').textContent = n && n < 7 ? '' : 'every day';
        }
        sync();
    });
    box.addEventListener('input', sync);

    // checked before posting: name, from before to, at most 8, no overlap on the same day
    const form = box.closest('form');
    form?.addEventListener('submit', e => {
        sync();
        const err = check(slots);
        document.getElementById('vhError').textContent = err || '';
        if (err) { e.preventDefault(); e.stopImmediatePropagation(); box.scrollIntoView({ behavior: 'smooth', block: 'center' }); }
    }, true);
    function check(list) {
        if (list.length > 8) return 'At most 8 visiting slots a ward.';
        for (let i = 0; i < list.length; i++) {
            const s = list[i];
            if (!s.name) return `Visiting slot ${i + 1}: enter its name (e.g. Morning).`;
            if (!s.from || !s.to) return `Visiting slot ${i + 1}: enter the from and to time.`;
            if (s.from >= s.to) return `Visiting slot ${i + 1}: the to time must be after the from time.`;
        }
        for (let i = 0; i < list.length; i++) for (let j = i + 1; j < list.length; j++) {
            const a = list[i], b = list[j], da = a.days ? a.days.split(',') : DAYS, db = b.days ? b.days.split(',') : DAYS;
            if (a.from < b.to && b.from < a.to && da.some(d => db.includes(d))) return `The visiting slots "${a.name}" and "${b.name}" overlap on the same day.`;
        }
        return '';
    }
    render(); sync();
})();
