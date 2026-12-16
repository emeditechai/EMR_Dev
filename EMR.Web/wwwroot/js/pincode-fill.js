// Patient form (OPD Registration, LAB B2C Booking, IPD Admission) - SQLScripts/2680: a 6-digit Pincode fills Country, State, District,
// City and Area in place. The answer comes from the masters, or once from India Post (through EMR.Api) and is then kept in
// the masters. One area for the PIN: it is selected; several: the list is filled and a one-line hint asks to pick one.
// Nothing found / no connection: a quiet hint, the lists stay as they are. The cascades of the page are not fired (their
// "change" would clear the lists again); only the select2 display is refreshed.
// <script src="~/js/pincode-fill.js" data-url="(OPD/LookupPincode)" data-base="(~/OPD/)"
//         data-ids="(optional: Country,State,District,City,Area select ids; default ddlCountry,ddlState,...)">
(function () {
    'use strict';
    var me = document.currentScript, pin = document.getElementById('Pincode');
    if (!me || !pin || !window.jQuery) return;
    var url = me.dataset.url, base = me.dataset.base || '/OPD/';
    var ids = (me.dataset.ids || 'ddlCountry,ddlState,ddlDistrict,ddlCity,ddlArea').split(',').map(function (x) { return x.trim(); });
    var ID = { country: ids[0], state: ids[1], district: ids[2], city: ids[3], area: ids[4] };
    var $ = window.jQuery, timer = 0, seq = 0, lastDone = '';

    // the browser's own saved addresses must not drop down over the field: Chrome ignores autocomplete="off" on an
    // address-like field but honours a token it does not know - the area comes from the lookup below, not the browser
    pin.setAttribute('autocomplete', 'emr-pincode');
    pin.setAttribute('autocorrect', 'off');
    pin.setAttribute('spellcheck', 'false');
    var hint = document.createElement('div');
    hint.className = 'small mt-1 pin-hint';
    hint.setAttribute('aria-live', 'polite');
    (pin.closest('.input-group') || pin).after(hint);
    function say(text, kind) {
        hint.textContent = text || '';
        hint.className = 'small mt-1 pin-hint ' + (kind === 'ok' ? 'text-success' : kind === 'warn' ? 'text-warning-emphasis' : 'text-muted');
    }
    function lower(o) { var r = {}; Object.keys(o || {}).forEach(function (k) { r[k.charAt(0).toLowerCase() + k.slice(1)] = o[k]; }); return r; }
    function getJson(u) {
        return fetch(u, { credentials: 'same-origin', cache: 'no-store', headers: { 'Accept': 'application/json' } })
            .then(function (r) { if (!r.ok) throw new Error(r.status); return r.json(); });
    }
    // replace a select's options (keeps its first "-- Select --" option) and pick a value, without firing the cascade
    function fill(id, items, valKey, textKey, value) {
        var sel = document.getElementById(id); if (!sel) return;
        var first = sel.options.length && !sel.options[0].value ? sel.options[0].cloneNode(true) : null;
        sel.innerHTML = '';
        if (first) sel.appendChild(first);
        (items || []).map(lower).forEach(function (x) { sel.appendChild(new Option(x[textKey], x[valKey])); });
        set(id, value);
    }
    function set(id, value) {
        var sel = document.getElementById(id); if (!sel) return;
        sel.value = value != null && value !== '' ? String(value) : '';
        $(sel).trigger('change.select2');
        $(sel).next('.select2-container').find('.select2-selection').removeClass('border-danger');
        sel.classList.remove('is-invalid');
    }

    async function lookup(code) {
        var my = ++seq;
        say('Finding the area of ' + code + '...', '');
        try {
            var j = await getJson(url + (url.indexOf('?') < 0 ? '?' : '&') + 'pincode=' + encodeURIComponent(code));
            if (my !== seq) return;
            if (!j.success) { say(j.message || 'The pincode could not be looked up.', 'warn'); return; }
            var rows = ((j.data && (j.data.rows || j.data.Rows)) || []).map(lower);
            if (!rows.length) { say('No area found for ' + code + ' - choose the city and area from the lists.', 'warn'); return; }
            var r = rows[0];
            set(ID.country, r.countryId);
            fill(ID.state, await getJson(base + 'GetStatesByCountry?countryId=' + r.countryId), 'stateId', 'stateName', r.stateId);
            if (my !== seq) return;
            fill(ID.district, await getJson(base + 'GetDistrictsByState?stateId=' + r.stateId), 'districtId', 'districtName', r.districtId);
            if (my !== seq) return;
            fill(ID.city, await getJson(base + 'GetCitiesByDistrict?districtId=' + r.districtId), 'cityId', 'cityName', r.cityId);
            if (my !== seq) return;
            // the first row is the PIN's main post office (SQLScripts/2680): selected; the others stay in the list
            fill(ID.area, await getJson(base + 'GetAreasByCity?cityId=' + r.cityId), 'areaId', 'areaName', r.areaId);
            lastDone = code;
            if (rows.length === 1) say('Filled from PIN ' + code + '.', 'ok');
            else say('Filled from PIN ' + code + ' - Area set to ' + r.areaName + '; ' + (rows.length - 1)
                     + ' more area' + (rows.length > 2 ? 's have' : ' has') + ' this PIN, change it if needed.', 'ok');
        } catch (e) {
            if (my === seq) say('The pincode could not be looked up now - choose the city and area from the lists.', 'warn');
        }
    }

    pin.addEventListener('input', function () {
        clearTimeout(timer);
        var v = (pin.value || '').replace(/\D/g, '');
        if (v.length !== 6) { seq++; if (hint.textContent) say('', ''); lastDone = ''; return; }
        if (v === lastDone) return;
        if (v.charAt(0) === '0') { say('A pincode does not start with 0.', 'warn'); return; }
        timer = setTimeout(function () { lookup(v); }, 300);
    });
})();
