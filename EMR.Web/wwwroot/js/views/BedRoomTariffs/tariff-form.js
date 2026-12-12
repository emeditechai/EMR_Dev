// Master > IPD > Bed/Room Tariff - Add and Edit (one script for both; was Create.js / Edit.js, identical).
// SQLScripts/2646: Ward -> IPD Room -> Bed Category. Billing (fn_Ipd_BedRate) charges a bed at the BED's category, so Bed Category
// lists only the categories of the chosen room's beds (the room's own category before it has beds) and is picked by itself when
// there is one. The rooms and their categories come with the page (window.tariffRooms), so there is no round trip and no plain
// query string. Without that data (API not reachable) the page works as before: rooms by ward from GetRoomsByWard, all categories.
document.addEventListener('DOMContentLoaded', function () {
    'use strict';
    const rooms = Array.isArray(window.tariffRooms) ? window.tariffRooms : [];
    const wardSelect = document.getElementById('wardSelect');
    const roomSelect = document.getElementById('roomSelect');
    const catSelect = document.getElementById('bedCatSelect');
    const hint = document.getElementById('bedCatHint');
    const esc = v => String(v ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
    const option = (value, text, selected) => `<option value="${esc(value)}"${selected ? ' selected' : ''}>${esc(text)}</option>`;
    const roomOf = id => rooms.find(r => String(r.id) === String(id));

    function describe(room) {
        if (!hint) return;
        if (!room) { hint.textContent = rooms.length ? 'Filled from the beds of the chosen room.' : ''; return; }
        const withBeds = room.cats.filter(c => c.beds > 0);
        let text;
        if (!withBeds.length) text = `No bed added to this room yet: its room category (${room.cats[0]?.name ?? room.rc}) is used.`;
        else if (room.cats.length === 1) text = `All ${withBeds[0].beds} bed${withBeds[0].beds === 1 ? '' : 's'} of this room are ${withBeds[0].name}.`;
        else text = `This room has beds of ${room.cats.length} categories: add one rate for each.`;
        if (withBeds.length && room.rc && !room.cats.some(c => c.name === room.rc))
            text += ` (The room is marked ${room.rc}; a bed is charged at its own category.)`;
        hint.textContent = text;
    }

    function fillCategories(room) {
        if (!rooms.length || !catSelect) return;
        if (!room) {
            catSelect.innerHTML = option('', roomSelect.value ? '-- Select Bed Category --' : '-- Choose the IPD Room first --', true);
            catSelect.disabled = !roomSelect.value;
        } else {
            const one = room.cats.length === 1;
            catSelect.innerHTML = (one ? '' : option('', '-- Select Bed Category --', true)) + room.cats.map(c => option(c.id, c.text, one)).join('');
            catSelect.disabled = false;
        }
        catSelect.classList.remove('is-invalid');
        describe(room);
    }

    // Ward -> Room
    wardSelect.addEventListener('change', async function () {
        const wardId = this.value;
        roomSelect.innerHTML = option('', '-- Select Room --', true);
        if (rooms.length) {
            rooms.filter(r => String(r.ward) === wardId).forEach(r => roomSelect.insertAdjacentHTML('beforeend', option(r.id, r.text, false)));
            const list = rooms.filter(r => String(r.ward) === wardId);
            if (list.length === 1) roomSelect.value = String(list[0].id);   // a ward with one room: nothing to choose
            fillCategories(roomOf(roomSelect.value));
            return;
        }
        if (!wardId) return;
        try {   // fallback without the room data
            const res = await fetch(`/BedRoomTariffs/GetRoomsByWard?wardId=${encodeURIComponent(wardId)}`);
            if (res.ok) (await res.json()).forEach(r => roomSelect.insertAdjacentHTML('beforeend', option(r.value, r.text, false)));
        } catch (err) { console.error('Error fetching rooms:', err); }
    });

    // Room -> Bed Category
    roomSelect.addEventListener('change', () => fillCategories(roomOf(roomSelect.value)));

    // first paint: the server already rendered the options of the saved / posted room (Edit keeps a category no bed has any more)
    if (rooms.length) {
        if (!roomSelect.value && catSelect) catSelect.disabled = true;
        describe(roomOf(roomSelect.value));
    }
    // a disabled select is not posted; the form cannot be sent without a room anyway (required)
    document.getElementById('tariffForm')?.addEventListener('submit', () => { if (catSelect && roomSelect.value) catSelect.disabled = false; });

    // Live rate calculation
    const ids = ['RoomCharge', 'BedCharge', 'NursingCharge', 'RmoCharge', 'AttendantCharge', 'IsolationCharge'];
    const gstInput = document.getElementById('GstPercentage');
    const dispBase = document.getElementById('dispBase'), dispGstPercent = document.getElementById('dispGstPercent');
    const dispGstAmount = document.getElementById('dispGstAmount'), dispGross = document.getElementById('dispGross');
    const cur = window.emrCurrency || {}, dec = cur.decimals ?? 2;
    const money = v => (cur.symbol ?? '₹') + v.toLocaleString((cur.culture ?? 'en-IN'), { minimumFractionDigits: dec, maximumFractionDigits: dec });
    const num = id => parseFloat(document.getElementById(id)?.value) || 0;

    function recalculate() {
        const base = ids.reduce((s, id) => s + num(id), 0);
        const gst = parseFloat(gstInput.value) || 0, gstAmt = base * (gst / 100.0);
        dispBase.textContent = money(base);
        dispGstPercent.textContent = gst.toString();
        dispGstAmount.textContent = '+' + money(gstAmt);
        dispGross.textContent = money(base + gstAmt);
    }
    document.querySelectorAll('.rate-input').forEach(input => input.addEventListener('input', recalculate));
    recalculate();
});
