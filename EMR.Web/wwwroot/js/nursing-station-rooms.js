/* Master > Nursing Stations > Add / Edit: room-wise in-charge nurse (SQLScripts/2657).
   The rooms of the chosen ward come from NursingStations/RoomAllotment (EMR.Api -> usp_Api_NsRoomNurse_Get); each room gets an
   in-charge nurse or stays not allotted (2658: there is no station-level nurse any more). The grid posts [{ roomId, nurseUserId }] in RoomNursesJson; RoomsLoaded
   = true tells the server the grid was shown (false = the allotment is left as it is). A room looked after on another station is
   shown, not editable. Config: window.NsRoomsPage { url, stationId }. */
(function () {
    'use strict';
    const C = window.NsRoomsPage || {};
    const $ = id => document.getElementById(id);
    const ward = $('WardId'), body = $('nsrBody'), json = $('nsrJson'), loaded = $('nsrLoaded');
    const tools = $('nsrTools'), all = $('nsrAll'), apply = $('nsrApply');
    if (!ward || !body || !json || !loaded) return;
    const E = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
    const parse = t => { try { const v = JSON.parse(t); return Array.isArray(v) ? v : null; } catch { return null; } };

    let rooms = [], nurses = [], pick = {}, seq = 0;
    // a postback after a validation error: what the user had chosen wins over the saved allotment, for the first load
    let posted = loaded.value === 'true' && json.value ? parse(json.value) : null;

    const nurseOptions = (sel, none = '— Not allotted —') => `<option value="">${E(none)}</option>` + nurses.map(n =>
        `<option value="${n.Id}" ${String(n.Id) === String(sel ?? '') ? 'selected' : ''}>${E(n.Name)}${n.IsCurrent ? '' : ' (no longer nursing staff)'}</option>`).join('');

    function sync() {
        const list = rooms.filter(r => !r.OtherStationId && Number(pick[r.RoomId]) > 0).map(r => ({ roomId: r.RoomId, nurseUserId: Number(pick[r.RoomId]) }));
        json.value = JSON.stringify(list);
        const own = list.length, other = rooms.filter(r => r.OtherStationId).length;
        const s = body.querySelector('.nsr-sum');
        if (s) s.innerHTML = `<b>${rooms.length}</b> room(s) · <b>${own}</b> with their own in-charge nurse · <b>${rooms.length - own - other}</b> not allotted`
            + (other ? ` · <b>${other}</b> looked after on another station` : '');
    }

    function render() {
        if (!rooms.length) {
            body.innerHTML = '<div class="nsr-empty"><i class="bi bi-door-closed"></i>This ward has no active IPD room. Add rooms in Master › Rooms.</div>';
            tools?.classList.add('d-none'); sync(); return;
        }
        body.innerHTML = `<div class="table-responsive"><table class="table nsr-table align-middle mb-0">
            <thead><tr><th style="width:42px">#</th><th>Room</th><th>Type · Category</th><th class="text-center">Beds</th><th style="min-width:260px">In-charge nurse</th></tr></thead>
            <tbody>${rooms.map((r, i) => `<tr class="${r.OtherStationId ? 'nsr-other' : ''}">
                <td class="text-muted">${i + 1}</td>
                <td><span class="nsr-room">${E(r.RoomNumber)}</span>${r.IsIsolation ? ' <span class="badge text-bg-warning-subtle border border-warning-subtle text-warning-emphasis">Isolation</span>' : ''}${r.IsActive ? '' : ' <span class="badge text-bg-light border">inactive room</span>'}</td>
                <td class="small"><div>${E(r.RoomType || '')}</div><div class="text-muted">${E(r.RoomCategory || '')}</div></td>
                <td class="text-center small"><b>${Number(r.BedCapacity) || 0}</b>${Number(r.Patients) ? `<div class="text-muted">${r.Patients} in now</div>` : ''}</td>
                <td>${r.OtherStationId
                    ? `<div class="small"><i class="bi bi-lock me-1 text-muted"></i>Looked after on <b>${E(r.OtherStationCode)}</b>${r.OtherNurseName ? ' · ' + E(r.OtherNurseName) : ''}</div><div class="small text-muted">Remove it on that station to allot it here.</div>`
                    : `<select class="form-select form-select-sm nsr-pick" data-room="${r.RoomId}" aria-label="In-charge nurse of room ${E(r.RoomNumber)}">${nurseOptions(pick[r.RoomId])}</select>`}</td></tr>`).join('')}
            </tbody></table></div>
            <div class="nsr-sum"></div>`;
        if (tools && all) {
            all.innerHTML = nurseOptions(null, '— Clear all rooms —');
            tools.classList.toggle('d-none', !rooms.some(r => !r.OtherStationId));
        }
        sync();
    }

    async function load() {
        const w = Number(ward.value) || 0, my = ++seq;
        rooms = []; pick = {};
        if (!w) { body.innerHTML = '<div class="nsr-empty"><i class="bi bi-building"></i>Select the parent ward to see its rooms.</div>'; tools?.classList.add('d-none'); loaded.value = 'false'; json.value = ''; return; }
        body.innerHTML = '<div class="nsr-empty"><span class="spinner-border spinner-border-sm me-2"></span>Loading the rooms of the ward…</div>';
        let d;
        try {
            const r = await fetch(`${C.url}?wardId=${w}${C.stationId > 0 ? '&id=' + C.stationId : ''}`, { headers: { 'X-Requested-With': 'XMLHttpRequest' }, credentials: 'same-origin' });
            d = r.ok ? await r.json() : { success: false, message: r.status === 403 ? 'You do not have permission to see the rooms.' : 'The rooms could not be loaded.' };
        } catch { d = { success: false, message: 'The rooms could not be loaded.' }; }
        if (my !== seq) return;   // the ward changed meanwhile
        if (!d.success) {
            loaded.value = 'false';   // leave the saved allotment as it is
            body.innerHTML = `<div class="alert alert-warning py-2 small mb-0"><i class="bi bi-exclamation-triangle me-1"></i>${E(d.message)} The station saves without changing its room-wise nurses.</div>`;
            tools?.classList.add('d-none'); return;
        }
        rooms = d.rooms || []; nurses = d.nurses || [];
        for (const r of rooms) if (r.NurseUserId) pick[r.RoomId] = r.NurseUserId;
        if (posted) { pick = {}; for (const p of posted) pick[p.roomId] = p.nurseUserId; posted = null; }
        loaded.value = 'true';
        render();
    }

    body.addEventListener('change', e => {
        const s = e.target.closest('.nsr-pick'); if (!s) return;
        if (s.value) pick[s.dataset.room] = Number(s.value); else delete pick[s.dataset.room];
        sync();
    });
    apply?.addEventListener('click', () => {
        for (const r of rooms) if (!r.OtherStationId) { if (all.value) pick[r.RoomId] = Number(all.value); else delete pick[r.RoomId]; }
        body.querySelectorAll('.nsr-pick').forEach(s => { s.value = all.value; });
        sync();
    });
    ward.addEventListener('change', load);
    ward.form?.addEventListener('submit', sync);
    load();
})();
