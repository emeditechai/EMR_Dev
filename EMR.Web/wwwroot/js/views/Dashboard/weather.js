/* Home dashboard: live weather of where the user is, with a short animation (snow, rain, thunder, sun, clouds, fog, night).
   The browser asks for the location (current position, every visit), then calls the free Open-Meteo forecast (no key)
   directly - nothing goes through EMR.Web / EMR.Api and nothing is stored on the server. The answer is kept in this
   browser for the day: the first dashboard of the day calls the service, later visits reuse it unless the user has moved
   more than ~10 km. Only the coordinates are sent to Open-Meteo. The animation runs as long as the Home dashboard is
   open (paused while the tab is hidden); "prefers reduced motion" or the chip's switch turns it off.
   Special days (New Year, Christmas, Independence / Republic Day, Doctors' Day, May Day, Diwali, Holi, Eid ...) show a greeting chip and
   play their own animation in place of the weather one: a full burst on the first Home visit of the day, then a light
   version that stays out of the way. They start 7 days early with a countdown chip (after Christmas: New Year).
   India's national days only show when the company currency is INR. */
(function () {
    'use strict';
    var chip = document.getElementById('homeWeather');
    if (!chip) return;
    var ocChip = document.getElementById('homeOccasion');
    var KEY = 'emr.homeWeather.v1', OFF = 'emr.homeWeather.off', SEEN = 'emr.homeOccasion.seen';
    var reduce = window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches;
    var current = null;

    function today() { var d = new Date(); return d.getFullYear() + '-' + (d.getMonth() + 1) + '-' + d.getDate(); }
    function load() { try { return JSON.parse(localStorage.getItem(KEY) || 'null'); } catch (e) { return null; } }
    function save(v) { try { localStorage.setItem(KEY, JSON.stringify(v)); } catch (e) { } }
    function effectsOff() { try { return localStorage.getItem(OFF) === '1'; } catch (e) { return false; } }
    function km(a, b, c, d) {   // distance between two points
        var r = Math.PI / 180, x = (c - a) * r, y = (d - b) * r;
        var h = Math.sin(x / 2) * Math.sin(x / 2) + Math.cos(a * r) * Math.cos(c * r) * Math.sin(y / 2) * Math.sin(y / 2);
        return 12742 * Math.asin(Math.sqrt(h));
    }

    // WMO weather code -> words and animation; a cold day without rain / snow gets a light snowfall ("winter")
    function describe(w) {
        var c = w.code, day = w.isDay, t = w.temp, min = w.min;   // w.lat: the hemisphere for the winter months
        var label = ({ 0: day ? 'Clear sky' : 'Clear night', 1: 'Mainly clear', 2: 'Partly cloudy', 3: 'Overcast', 45: 'Fog', 48: 'Fog',
            51: 'Drizzle', 53: 'Drizzle', 55: 'Drizzle', 56: 'Freezing drizzle', 57: 'Freezing drizzle', 61: 'Light rain', 63: 'Rain',
            65: 'Heavy rain', 66: 'Freezing rain', 67: 'Freezing rain', 71: 'Light snow', 73: 'Snow', 75: 'Heavy snow', 77: 'Snow grains',
            80: 'Rain showers', 81: 'Rain showers', 82: 'Heavy showers', 85: 'Snow showers', 86: 'Snow showers', 95: 'Thunderstorm',
            96: 'Thunderstorm, hail', 99: 'Thunderstorm, hail' })[c] || 'Weather';
        // winter months by hemisphere (Nov-Feb north, May-Aug south): a cool day already counts as winter
        var m = new Date().getMonth() + 1, south = w.lat != null && w.lat < 0;
        var winterMonth = south ? (m >= 5 && m <= 8) : (m >= 11 || m <= 2);
        var cold = (t != null && t <= 15) || (min != null && min <= 12)
                || (winterMonth && ((t != null && t <= 20) || (min != null && min <= 16)));
        var scene = c >= 95 ? 'thunder'
            : (c >= 71 && c <= 77) || c === 85 || c === 86 ? 'snow'
            : (c >= 51 && c <= 67) || (c >= 80 && c <= 82) ? 'rain'
            : c === 45 || c === 48 ? 'fog'
            : cold ? 'winter'
            : c === 2 || c === 3 ? 'clouds'
            : day ? 'sun' : 'night';
        var icon = ({ thunder: 'bi-cloud-lightning-rain-fill', snow: 'bi-snow', winter: 'bi-snow2', rain: 'bi-cloud-rain-heavy-fill',
            fog: 'bi-cloud-fog2-fill', clouds: 'bi-clouds-fill', sun: 'bi-sun-fill', night: 'bi-moon-stars-fill' })[scene];
        return { label: label, scene: scene, icon: icon };
    }

    function showChip(w) {
        var d = describe(w);
        current = { w: w, d: d };
        chip.hidden = false;
        chip.className = 'home-chip ghost home-weather wx-' + d.scene;
        chip.innerHTML = '<i class="bi ' + d.icon + ' wx-icon"></i><span>' + Math.round(w.temp) + '°C</span><span class="wx-label">' + d.label + '</span>'
            + (w.max != null ? '<span class="wx-range">' + Math.round(w.max) + '° / ' + Math.round(w.min) + '°</span>' : '')
            + '<span class="wx-switch" role="switch" tabindex="0" aria-checked="' + (!effectsOff()) + '" title="Weather animation on / off"><i class="bi '
            + (effectsOff() ? 'bi-magic' : 'bi-stars') + '"></i></span>';
        chip.title = d.label + ' · ' + Math.round(w.temp) + '°C where you are now. Click to play the animation again.';
        if (!effectsOff() && !occasion) play(d.scene);   // a special day plays its own animation
    }
    function askChip(text, title) {
        chip.hidden = false;
        chip.className = 'home-chip ghost home-weather wx-ask';
        chip.innerHTML = '<i class="bi bi-geo-alt"></i><span>' + text + '</span>';
        chip.title = title;
        current = null;
    }

    function fetchWeather(lat, lon) {
        var url = 'https://api.open-meteo.com/v1/forecast?latitude=' + lat.toFixed(3) + '&longitude=' + lon.toFixed(3)
            + '&current=temperature_2m,weather_code,is_day&daily=temperature_2m_max,temperature_2m_min&timezone=auto&forecast_days=1';
        return fetch(url).then(function (r) { if (!r.ok) throw new Error('weather ' + r.status); return r.json(); }).then(function (j) {
            return { code: j.current.weather_code, temp: j.current.temperature_2m, isDay: j.current.is_day === 1, lat: lat,
                     max: j.daily && j.daily.temperature_2m_max ? j.daily.temperature_2m_max[0] : null,
                     min: j.daily && j.daily.temperature_2m_min ? j.daily.temperature_2m_min[0] : null };
        });
    }

    function start() {
        if (!('geolocation' in navigator) || !window.isSecureContext) {
            askChip('Weather needs location', 'This browser cannot share the location here (the site must open over https).');
            return;
        }
        navigator.geolocation.getCurrentPosition(function (pos) {
            var lat = pos.coords.latitude, lon = pos.coords.longitude, c = load();
            if (c && c.day === today() && c.w && km(c.lat, c.lon, lat, lon) < 10) { showChip(c.w); return; }   // already fetched today, here
            fetchWeather(lat, lon).then(function (w) {
                save({ day: today(), lat: lat, lon: lon, w: w });
                showChip(w);
            }).catch(function () {
                if (c && c.w) showChip(c.w); else askChip('Weather unavailable', 'The weather service could not be reached. Click to try again.');
            });
        }, function (err) {
            askChip('Show weather', err && err.code === 1
                ? 'Location is blocked for this site. Allow it in the browser (padlock in the address bar), then click here.'
                : 'The location could not be found. Click to try again.');
        }, { enableHighAccuracy: false, timeout: 12000, maximumAge: 15 * 60 * 1000 });
    }

    chip.addEventListener('click', function (e) {
        var sw = e.target.closest('.wx-switch');
        if (sw) {
            e.stopPropagation();
            try { if (effectsOff()) localStorage.removeItem(OFF); else localStorage.setItem(OFF, '1'); } catch (x) { }
            if (effectsOff()) stop();
            if (current) showChip(current.w);
            if (occasion && !effectsOff()) play(occasion.scene, false, false);
            return;
        }
        if (current) play(current.d.scene, true); else start();
    });

    // ── special days ─────────────────────────────────────────────────────────────────────────────────────────
    // Every celebration also shows in the LEAD days before it: the chip counts down ("New Year 2027 · in 5 days") and the
    // celebration's own animation plays in place of the weather one. The day itself always wins over a countdown; between
    // countdowns the nearest day wins (so after Christmas the New Year fireworks take over).
    // md = month-day; india: true = only for an INR company, false = only for others, absent = everyone;
    // soon = the name in the countdown; lead: 0 = no countdown of its own (the eve days are part of the next day)
    var LEAD = 7;
    var OCCASIONS = [
        { md: '01-01', key: 'newyear', text: 'Happy New Year {Y}', soon: 'New Year {Y}', icon: 'bi-stars', scene: 'fireworks', css: 'fireworks', title: 'Wishing you a healthy and happy new year' },
        { md: '12-31', key: 'nye', text: "New Year's Eve", lead: 0, icon: 'bi-stars', scene: 'fireworks', css: 'fireworks', title: 'Last day of the year - thank you for your work this year' },
        { md: '01-26', key: 'republic', text: 'Happy Republic Day', soon: 'Republic Day', icon: 'bi-flag-fill', scene: 'tricolour', css: 'tricolour', india: true, title: 'Happy Republic Day' },
        { md: '08-15', key: 'independence', text: 'Happy Independence Day', soon: 'Independence Day', icon: 'bi-flag-fill', scene: 'tricolour', css: 'tricolour', india: true, title: 'Happy Independence Day' },
        { md: '10-02', key: 'gandhi', text: 'Gandhi Jayanti', soon: 'Gandhi Jayanti', icon: 'bi-flower1', scene: 'marigold', css: 'tricolour', india: true, title: 'Remembering Mahatma Gandhi' },
        { md: '03-08', key: 'women', text: "Happy Women's Day", soon: "Women's Day", icon: 'bi-flower1', scene: 'petals', css: 'petals', title: "International Women's Day" },
        { md: '04-07', key: 'health', text: 'World Health Day', soon: 'World Health Day', icon: 'bi-heart-pulse-fill', scene: 'care', css: 'care', title: 'World Health Day' },
        { md: '05-01', key: 'mayday', text: 'Happy May Day', soon: 'May Day', icon: 'bi-tools', scene: 'confetti', css: 'confetti', title: "International Workers' Day - thank you to every member of the team" },
        { md: '05-12', key: 'nurses', text: 'Happy Nurses Day', soon: 'Nurses Day', icon: 'bi-heart-fill', scene: 'hearts', css: 'hearts', title: 'International Nurses Day - thank you for your care' },
        { md: '07-01', key: 'doctors', text: "Happy Doctors' Day", soon: "Doctors' Day", icon: 'bi-heart-pulse-fill', scene: 'care', css: 'care', india: true, title: "National Doctors' Day - thank you for caring" },
        { md: '03-30', key: 'doctors', text: "Happy Doctors' Day", soon: "Doctors' Day", icon: 'bi-heart-pulse-fill', scene: 'care', css: 'care', india: false, title: "Doctors' Day - thank you for caring" },
        { md: '12-24', key: 'xmaseve', text: 'Merry Christmas', lead: 0, icon: 'bi-tree-fill', scene: 'christmas', css: 'christmas', title: 'Christmas Eve' },
        { md: '12-25', key: 'christmas', text: 'Merry Christmas', soon: 'Christmas', icon: 'bi-tree-fill', scene: 'christmas', css: 'christmas', title: 'Merry Christmas and season\'s greetings' }
    ];
    // festivals that move every year, worked out in the browser (no service): Eid from the Islamic calendar the browser
    // knows, Diwali / Holi from the new / full moon. The greeting shows for a few days around the day (from / to), so a
    // day off does not matter; the countdown runs before that.
    var MOVING = [
        { key: 'diwali', text: 'Happy Diwali', soon: 'Diwali', icon: 'bi-brightness-high-fill', scene: 'diwali', css: 'diwali', india: true, from: -1, to: 1, title: 'Wishing you a bright and happy Diwali' },
        { key: 'holi', text: 'Happy Holi', soon: 'Holi', icon: 'bi-palette-fill', scene: 'holi', css: 'holi', india: true, from: -1, to: 1, title: 'Wishing you a colourful Holi' },
        { key: 'eidfitr', text: 'Eid Mubarak', soon: 'Eid al-Fitr', icon: 'bi-moon-stars-fill', scene: 'eid', css: 'eid', from: 0, to: 2, title: 'Eid al-Fitr Mubarak' },
        { key: 'eidadha', text: 'Eid Mubarak', soon: 'Eid al-Adha', icon: 'bi-moon-stars-fill', scene: 'eid', css: 'eid', from: 0, to: 2, title: 'Eid al-Adha Mubarak' }
    ];
    function moonAt(k, full) {   // new (full: full) moon number k after Jan 2000, as India time (read with getUTC*)
        var r = Math.PI / 180, M = (2.5534 + 29.10535670 * k) * r, Mp = (201.5643 + 385.81693528 * k) * r, F = (160.7108 + 390.67050284 * k) * r;
        var jd = 2451550.09766 + 29.530588861 * k + (full ? -.40614 : -.40720) * Math.sin(Mp) + (full ? .17302 : .17241) * Math.sin(M)
            + .01611 * Math.sin(2 * Mp) + .01041 * Math.sin(2 * F) + .00737 * Math.sin(Mp - M) - .00515 * Math.sin(Mp + M) + .00209 * Math.sin(2 * M);
        return new Date((jd - 2440587.5) * 864e5 + 5.5 * 36e5);
    }
    function moonsOf(y, full) { var a = [], k0 = Math.floor((y - 2000) * 12.3685) - 1; for (var k = k0; k < k0 + 15; k++) a.push(moonAt(k + (full ? .5 : 0), full)); return a; }
    function dayOf(d) { return Date.UTC(d.getUTCFullYear(), d.getUTCMonth(), d.getUTCDate()); }
    function eveningDay(d) { return dayOf(d) - (d.getUTCHours() * 60 + d.getUTCMinutes() < 18 * 60 + 30 ? 864e5 : 0); }   // the tithi holds that evening
    function movingDay(key, y) {   // the festival's date (UTC midnight) in year y
        var i, a;
        if (key === 'diwali') {   // the new moon of Kartika: from 18 Oct to 16 Nov
            a = moonsOf(y, false);
            for (i = 0; i < a.length; i++) { var t = dayOf(a[i]); if (t >= Date.UTC(y, 9, 18) && t <= Date.UTC(y, 10, 16)) return eveningDay(a[i]); }
        } else if (key === 'holi') {   // the day after the full moon before Chaitra's new moon (the first after 14 Mar)
            var nm = moonsOf(y, false).filter(function (d) { return d.getTime() > Date.UTC(y, 2, 14); })[0];
            a = moonsOf(y, true).filter(function (d) { return d < nm; });
            if (a.length) return eveningDay(a[a.length - 1]) + 864e5;
        } else {   // Eid al-Fitr: 1 Shawwal; Eid al-Adha: 10 Dhu al-Hijjah
            var fmt; try { fmt = new Intl.DateTimeFormat('en-u-ca-islamic-umalqura', { day: 'numeric', month: 'numeric', timeZone: 'UTC' }); } catch (e) { return null; }
            if (fmt.resolvedOptions().calendar.indexOf('islamic') !== 0) return null;
            var want = key === 'eidfitr' ? ['10', '1'] : ['12', '10'];
            for (var d = Date.UTC(y, 0, 1); d < Date.UTC(y + 1, 0, 1); d += 864e5) {
                var p = {}; fmt.formatToParts(new Date(d)).forEach(function (q) { p[q.type] = q.value; });
                if (p.month === want[0] && p.day === want[1]) return d;
            }
        }
        return null;
    }
    // the celebration to show today: one that is on today, else the nearest one coming within its lead days.
    // Returns a copy of the occasion with days (0 = on today, else days to go), year (of its day) and day (UTC midnight).
    function findOccasion(at) {
        var d = at || new Date(), y = d.getFullYear(), now = Date.UTC(y, d.getMonth(), d.getDate()), DAY = 864e5;
        var cur = window.emrCurrency && window.emrCurrency.code, india = (cur || 'INR') === 'INR';
        var best = null, i, o, yy;
        function consider(o, day) {   // day: the celebration's date as UTC midnight
            if (day == null) return;
            var diff = Math.round((day - now) / DAY);            // days to go; 0 or less while it is on
            var on = diff <= (o.from ? -o.from : 0) && diff >= -(o.to || 0);
            var lead = o.lead == null ? LEAD : o.lead;
            if (!on && (diff < 0 || diff > lead)) return;
            var rank = on ? -1 : diff;                           // on today first, then the nearest; ties keep list order
            if (!best || rank < best.rank) best = { o: o, rank: rank, days: on ? 0 : diff, day: day };
        }
        for (i = 0; i < OCCASIONS.length; i++) {
            o = OCCASIONS[i];
            if (o.india != null && o.india !== india) continue;
            var m = +o.md.slice(0, 2) - 1, dd = +o.md.slice(3);
            for (yy = y; yy <= y + 1; yy++) consider(o, Date.UTC(yy, m, dd));   // next year's day for the countdown in late December
        }
        // moving days: this year's, next year's near the year end, last year's in the first days of January
        var years = [y];
        if (d.getMonth() === 11) years.push(y + 1);
        if (d.getMonth() === 0 && d.getDate() <= 3) years.push(y - 1);
        for (i = 0; i < MOVING.length; i++) {
            o = MOVING[i];
            if (o.india != null && o.india !== india) continue;
            for (var j = 0; j < years.length; j++) { try { consider(o, movingDay(o.key, years[j])); } catch (e) { } }
        }
        if (!best) return null;
        var r = {}, k;
        for (k in best.o) if (Object.prototype.hasOwnProperty.call(best.o, k)) r[k] = best.o[k];
        r.days = best.days; r.day = best.day; r.year = new Date(best.day).getUTCFullYear();
        return r;
    }
    // the full burst once a day per occasion (countdown days too); later Home visits that day get the light version
    function firstToday(o) {
        var tag = today() + ':' + o.key;
        try { if (localStorage.getItem(SEEN) === tag) return false; localStorage.setItem(SEEN, tag); } catch (e) { }
        return true;
    }
    var occasion = ocChip ? findOccasion() : null;   // known now, so the weather chip does not start its own animation
    function showOccasion() {   // called at the end, once the animation below is set up
        if (!occasion) return;
        var o = occasion, Y = o.year;
        ocChip.hidden = false;
        ocChip.className = 'home-chip ghost home-occasion oc-' + o.css + (o.days ? ' oc-countdown' : '');
        if (o.days) {
            var name = (o.soon || o.text).replace('{Y}', Y), when = o.days === 1 ? 'tomorrow' : 'in ' + o.days + ' days';
            var date = new Date(o.day).toLocaleDateString('en-GB', { weekday: 'long', day: 'numeric', month: 'long', timeZone: 'UTC' });
            ocChip.innerHTML = '<i class="bi ' + o.icon + ' oc-icon"></i><span>' + name + '</span><span class="oc-soon">' + when + '</span>';
            ocChip.title = name + ' is ' + (o.days === 1 ? 'tomorrow' : o.days + ' days away') + ' (' + date + '). Click to play the celebration again.';
        } else {
            ocChip.innerHTML = '<i class="bi ' + o.icon + ' oc-icon"></i><span>' + o.text.replace('{Y}', Y) + '</span>';
            ocChip.title = o.title + '. Click to play the celebration again.';
        }
        ocChip.addEventListener('click', function () { play(o.scene, true, true); });
        if (!effectsOff()) play(o.scene, false, firstToday(o));
    }
    chip.addEventListener('keydown', function (e) { if ((e.key === 'Enter' || e.key === ' ') && e.target.classList.contains('wx-switch')) { e.preventDefault(); e.target.click(); } });

    // ── the animation: one canvas over the page, running while the Home dashboard is open ─────────────────────
    var canvas = null, ctx = null, raf = 0, parts = [], scene = null, started = 0, flash = 0, last = 0, W = 0, H = 0, DPR = 1;
    var sprites = null, intro = false, nextShot = 0;
    var PAL = {
        tricolour: ['#FF9933', '#FF9933', '#ffffff', '#138808', '#138808', '#1e3a8a'],
        confetti: ['#dc2626', '#f59e0b', '#2563eb', '#16a34a', '#db2777', '#7c3aed'],
        petals: ['#f9a8d4', '#c084fc', '#f472b6', '#e9d5ff', '#fbcfe8'],
        marigold: ['#f59e0b', '#fb923c', '#fde047', '#ffffff'],
        fireworks: ['#f43f5e', '#f59e0b', '#22c55e', '#3b82f6', '#a855f7', '#eab308', '#06b6d4'],
        christmas: ['#ef4444', '#22c55e', '#eab308', '#3b82f6', '#f97316'],
        diwali: ['#f59e0b', '#fbbf24', '#f97316', '#fde047', '#ef4444', '#ec4899'],
        holi: ['#ec4899', '#a855f7', '#22c55e', '#f59e0b', '#3b82f6', '#ef4444', '#facc15']
    };
    function pick(a) { return a[Math.floor(Math.random() * a.length)]; }
    function rnd(a, b) { return a + Math.random() * (b - a); }
    function size() { DPR = Math.min(window.devicePixelRatio || 1, 1.5); W = window.innerWidth; H = window.innerHeight; canvas.width = W * DPR; canvas.height = H * DPR; ctx.setTransform(DPR, 0, 0, DPR, 0, 0); }
    function stop() { cancelAnimationFrame(raf); raf = 0; if (canvas) { canvas.remove(); canvas = null; } document.body.classList.remove('wx-flash'); }

    function seed(s) {
        parts = [];
        var n, i, area = W * H / 1e6;
        if (s === 'snow' || s === 'winter') {
            if (!sprites) sprites = makeSprites();
            n = Math.min(90, Math.round((s === 'snow' ? 55 : 38) * Math.max(.7, area)));   // light: it should not get in the way
            for (i = 0; i < n; i++) {
                var z = Math.random() < .12 ? 1 : Math.random() < .5 ? .75 : .5;       // near flakes are bigger and faster
                var crystal = Math.random() < (z === 1 ? .6 : .3);
                parts.push({ x: rnd(0, W), y: rnd(-H * .2, H), z: z, crystal: crystal,
                    size: (crystal ? rnd(16, 26) : rnd(7, 11)) * z * (s === 'snow' ? 1.1 : 1),
                    vy: rnd(.35, .75) * (.6 + z), sway: rnd(.4, 1.3), ph: rnd(0, 6.3), rot: rnd(0, 6.3), vr: rnd(-.012, .012),
                    a: .55 + .4 * z });
            }
        } else if (s === 'rain' || s === 'thunder') {
            n = Math.round((s === 'thunder' ? 260 : 200) * Math.max(.6, area));
            for (i = 0; i < n; i++) parts.push({ x: rnd(0, W * 1.2), y: rnd(-H * .3, H), len: rnd(10, 22), vy: rnd(9, 15), a: rnd(.25, .55) });
        } else if (s === 'sun') {
            for (i = 0; i < 26; i++) parts.push({ x: rnd(0, W), y: rnd(H * .1, H), r: rnd(1.5, 3.5), vy: rnd(.15, .45), ph: rnd(0, 6.3) });
        } else if (s === 'night') {
            for (i = 0; i < 90; i++) parts.push({ x: rnd(0, W), y: rnd(0, H * .55), r: rnd(.6, 1.8), ph: rnd(0, 6.3), sp: rnd(.02, .06) });
        } else if (s === 'tricolour' || s === 'confetti' || s === 'petals' || s === 'marigold') {
            // falling pieces: many during the burst, then only a few keep falling
            n = intro ? Math.round(170 * Math.max(.7, area)) : Math.round(32 * Math.max(.7, area));
            for (i = 0; i < n; i++) parts.push(piece(s, intro ? rnd(-H, -10) : rnd(-H * .2, H)));
        } else if (s === 'care' || s === 'hearts') {
            // hearts (and medical crosses) rising gently from the bottom
            n = intro ? Math.round(46 * Math.max(.7, area)) : Math.round(18 * Math.max(.7, area));
            for (i = 0; i < n; i++) parts.push(floater(s, intro ? rnd(H * .5, H * 1.5) : rnd(0, H * 1.2)));
        } else if (s === 'christmas') {
            if (!sprites) sprites = makeSprites();
            n = Math.round((intro ? 40 : 22) * Math.max(.7, area));
            for (i = 0; i < n; i++) parts.push({ kind: Math.random() < .25 ? 'star' : 'flake', x: rnd(0, W), y: rnd(-H * .2, H), size: rnd(8, 18),
                vy: rnd(.35, .8), sway: rnd(.4, 1.2), ph: rnd(0, 6.3), rot: rnd(0, 6.3), vr: rnd(-.01, .01), a: rnd(.55, .9) });
        } else if (s === 'diwali') {
            // golden sparks drifting up from the lamps at the bottom; the rockets come from the frame loop
            n = Math.round((intro ? 50 : 26) * Math.max(.7, area));
            for (i = 0; i < n; i++) parts.push(ember(rnd(H * .3, H + 20)));
        } else if (s === 'holi') {
            // puffs of colour powder that open and fade, plus fine powder drifting down
            n = Math.round((intro ? 70 : 26) * Math.max(.7, area));
            for (i = 0; i < n; i++) parts.push(dust(intro ? rnd(-H * .6, 0) : rnd(-H * .2, H)));
        } else if (s === 'eid') {
            // twinkling stars and lanterns hanging from the top
            for (i = 0; i < 70; i++) parts.push({ x: rnd(0, W), y: rnd(0, H * .5), r: rnd(.8, 2.2), ph: rnd(0, 6.3), sp: rnd(.02, .05) });
        } else if (s === 'clouds' || s === 'fog') {
            n = s === 'fog' ? 7 : 6;
            for (i = 0; i < n; i++) parts.push({ x: rnd(-W * .3, W), y: s === 'fog' ? rnd(H * .15, H * .95) : rnd(H * .02, H * .35), w: rnd(220, 420), vx: rnd(.2, .55), a: s === 'fog' ? rnd(.10, .2) : rnd(.35, .6) });
        }
    }

    function piece(s, y) {
        var petal = s === 'petals' || s === 'marigold';
        return { x: rnd(0, W), y: y, w: petal ? rnd(9, 14) : rnd(7, 12), h: petal ? rnd(6, 9) : rnd(4, 7), col: pick(PAL[s]), petal: petal,
                 vy: petal ? rnd(.6, 1.3) : rnd(1.4, 2.6), vx: rnd(-.4, .4), ph: rnd(0, 6.3), rot: rnd(0, 6.3), vr: rnd(-.06, .06), flip: rnd(0, 6.3), vf: rnd(.05, .12) };
    }
    function floater(s, y) {
        var cross = s === 'care' && Math.random() < .45;
        return { x: rnd(0, W), y: y, size: rnd(9, 18), cross: cross, col: cross ? '#14b8a6' : pick(['#ef4444', '#f43f5e', '#ec4899']),
                 vy: rnd(.6, 1.2), sway: rnd(.3, .9), ph: rnd(0, 6.3), a: rnd(.55, .85) };
    }
    function ember(y) {
        return { x: rnd(0, W), y: y, r: rnd(1.2, 2.6), vy: rnd(.4, 1), sway: rnd(.2, .7), ph: rnd(0, 6.3), col: pick(['#fbbf24', '#f59e0b', '#fde047', '#fb923c']) };
    }
    function dust(y) {
        return { x: rnd(0, W), y: y, r: rnd(2, 4.5), vy: rnd(.5, 1.2), sway: rnd(.3, .9), ph: rnd(0, 6.3), col: pick(PAL.holi), a: rnd(.45, .8) };
    }
    function puff(x, y) {   // a cloud of colour powder: grows and fades
        parts.push({ t: 'puff', x: x, y: y, r: 6, max: rnd(70, 140), life: 1, decay: rnd(.006, .01), col: pick(PAL.holi) });
    }
    function rgba(hex, a) { var n = parseInt(hex.slice(1), 16); return 'rgba(' + (n >> 16) + ',' + (n >> 8 & 255) + ',' + (n & 255) + ',' + a + ')'; }
    function diya(x, y, s, flick) {   // a clay oil lamp with a flickering flame
        ctx.fillStyle = '#b45309'; ctx.beginPath(); ctx.ellipse(x, y, s, s * .42, 0, 0, Math.PI); ctx.fill();
        ctx.fillStyle = '#d97706'; ctx.beginPath(); ctx.ellipse(x, y, s, s * .18, 0, 0, 6.3); ctx.fill();
        var fh = s * (1.05 + .25 * flick);
        var g = ctx.createRadialGradient(x, y - fh * .4, 0, x, y - fh * .4, s * 2.4);
        g.addColorStop(0, 'rgba(253,224,71,.55)'); g.addColorStop(1, 'rgba(253,224,71,0)');
        ctx.fillStyle = g; ctx.beginPath(); ctx.arc(x, y - fh * .4, s * 2.4, 0, 6.3); ctx.fill();
        ctx.fillStyle = '#f97316'; ctx.beginPath(); ctx.moveTo(x, y - fh); ctx.quadraticCurveTo(x + s * .38, y - fh * .35, x, y - s * .1);
        ctx.quadraticCurveTo(x - s * .38, y - fh * .35, x, y - fh); ctx.fill();
        ctx.fillStyle = '#fef08a'; ctx.beginPath(); ctx.ellipse(x, y - fh * .32, s * .12, s * .26, 0, 0, 6.3); ctx.fill();
    }
    function lantern(x, top, len, sw, glow, col) {   // a hanging lantern swinging a little
        var ex = x + Math.sin(sw) * 8, ey = top + len;
        ctx.strokeStyle = 'rgba(180,140,60,.7)'; ctx.lineWidth = 1; ctx.beginPath(); ctx.moveTo(x, top); ctx.lineTo(ex, ey); ctx.stroke();
        var g = ctx.createRadialGradient(ex, ey + 16, 0, ex, ey + 16, 34);
        g.addColorStop(0, rgba(col, .45 * glow)); g.addColorStop(1, rgba(col, 0));
        ctx.fillStyle = g; ctx.beginPath(); ctx.arc(ex, ey + 16, 34, 0, 6.3); ctx.fill();
        ctx.fillStyle = '#a16207'; ctx.fillRect(ex - 6, ey, 12, 4); ctx.fillRect(ex - 5, ey + 30, 10, 3);
        ctx.fillStyle = rgba(col, .85); ctx.beginPath(); ctx.moveTo(ex - 6, ey + 4); ctx.quadraticCurveTo(ex - 13, ey + 17, ex - 5, ey + 30);
        ctx.lineTo(ex + 5, ey + 30); ctx.quadraticCurveTo(ex + 13, ey + 17, ex + 6, ey + 4); ctx.closePath(); ctx.fill();
        ctx.fillStyle = 'rgba(254,249,195,' + (.6 + .4 * glow) + ')'; ctx.beginPath(); ctx.ellipse(ex, ey + 17, 3, 6, 0, 0, 6.3); ctx.fill();
    }
    function heart(x, y, s) {
        ctx.beginPath(); ctx.moveTo(x, y + s * .9);
        ctx.bezierCurveTo(x - s * 1.2, y + s * .1, x - s * .55, y - s * .75, x, y - s * .2);
        ctx.bezierCurveTo(x + s * .55, y - s * .75, x + s * 1.2, y + s * .1, x, y + s * .9); ctx.fill();
    }
    function star(x, y, r, rot) {
        ctx.beginPath();
        for (var j = 0; j < 10; j++) { var rr = j % 2 ? r * .45 : r, an = rot + j * Math.PI / 5; ctx.lineTo(x + Math.cos(an) * rr, y + Math.sin(an) * rr); }
        ctx.closePath(); ctx.fill();
    }
    // lower on the page = fainter, so cards and text stay readable
    function depth(y) { return Math.max(.4, 1 - Math.max(0, y - 280) / (H * 1.1)); }
    function launch(pal) {
        parts.push({ t: 'r', x: rnd(W * .1, W * .9), y: H + 10, vy: -rnd(11, 15), ty: rnd(H * .08, H * .35), col: pick(pal || PAL.fireworks), pal: pal });
    }
    function burst(x, y, col, pal) {
        var n = intro ? 70 : 46, col2 = Math.random() < .4 ? pick(pal || PAL.fireworks) : col;
        for (var j = 0; j < n; j++) {
            var an = j / n * 6.283 + rnd(-.05, .05), sp = rnd(1.6, 4.4);
            parts.push({ t: 's', x: x, y: y, vx: Math.cos(an) * sp, vy: Math.sin(an) * sp, life: 1, decay: rnd(.008, .013), col: j % 3 ? col : col2, r: rnd(2, 3.2) });
        }
    }

    // one rocket or spark of a firework (shared by New Year and Diwali); removes it when done
    function rocket(p, i, k, fade) {
        if (p.t === 'r') {
            p.y += p.vy * k;
            ctx.globalAlpha = fade; ctx.strokeStyle = p.col; ctx.lineWidth = 2;
            ctx.beginPath(); ctx.moveTo(p.x, p.y); ctx.lineTo(p.x, p.y + 14); ctx.stroke();
            if (p.y <= p.ty) { burst(p.x, p.y, p.col, p.pal); parts.splice(i, 1); }
        } else {
            p.x += p.vx * k; p.y += p.vy * k; p.vy += .045 * k; p.vx *= Math.pow(.985, k); p.vy *= Math.pow(.985, k); p.life -= p.decay * k;
            if (p.life <= 0) { parts.splice(i, 1); return; }
            ctx.globalAlpha = fade * Math.max(0, p.life); ctx.fillStyle = p.col;
            ctx.beginPath(); ctx.arc(p.x, p.y, p.r, 0, 6.3); ctx.fill();
        }
    }

    function cloud(x, y, w, a) {
        ctx.fillStyle = 'rgba(255,255,255,' + a + ')';
        ctx.beginPath();
        ctx.ellipse(x, y, w * .5, w * .16, 0, 0, 6.3); ctx.ellipse(x - w * .2, y - w * .08, w * .2, w * .14, 0, 0, 6.3);
        ctx.ellipse(x + w * .12, y - w * .12, w * .24, w * .17, 0, 0, 6.3);
        ctx.fill();
    }

    // a snow crystal (six arms with side branches) and a soft round flake, drawn once and reused; the blue-grey edge
    // keeps them visible on white cards as well as on the purple greeting
    function makeSprites() {
        function sprite(px, draw) { var c = document.createElement('canvas'); c.width = c.height = px; var g = c.getContext('2d'); draw(g, px / 2); return c; }
        var crystal = sprite(64, function (g, m) {
            g.translate(m, m); g.lineCap = 'round';
            function arms(color, width) {
                g.strokeStyle = color; g.lineWidth = width;
                for (var a = 0; a < 6; a++) {
                g.save(); g.rotate(a * Math.PI / 3);
                g.beginPath(); g.moveTo(0, 0); g.lineTo(0, -26);
                g.moveTo(0, -11); g.lineTo(-8, -18); g.moveTo(0, -11); g.lineTo(8, -18);
                g.moveTo(0, -19); g.lineTo(-5, -24); g.moveTo(0, -19); g.lineTo(5, -24);
                g.stroke(); g.restore();
                }
            }
            g.shadowColor = 'rgba(30,64,175,.45)'; g.shadowBlur = 3;
            arms('rgba(96,140,210,.85)', 6.5);                 // blue edge: shows on white
            g.shadowBlur = 0;
            arms('#ffffff', 3.2);                              // white core: shows on the purple greeting
            g.fillStyle = '#fff'; g.beginPath(); g.arc(0, 0, 4, 0, 6.3); g.fill();
        });
        var dot = sprite(32, function (g, m) {
            g.shadowColor = 'rgba(30,64,175,.5)'; g.shadowBlur = 4;
            var r = g.createRadialGradient(m, m, 0, m, m, m - 5);
            r.addColorStop(0, '#ffffff'); r.addColorStop(.5, '#e0f2fe'); r.addColorStop(1, 'rgba(120,165,225,.95)');
            g.fillStyle = r; g.beginPath(); g.arc(m, m, m - 5, 0, 6.3); g.fill();
        });
        return { crystal: crystal, dot: dot };
    }

    function frame(t) {
        var age = t - started, k = last ? Math.min(3, (t - last) / 16.7) : 1;   // the same speed on 60 / 120 Hz screens
        last = t;
        var fade = Math.min(1, age / 800);
        ctx.clearRect(0, 0, W, H);
        ctx.globalAlpha = fade;
        var i, p;
        if (scene === 'snow' || scene === 'winter') {
            for (i = 0; i < parts.length; i++) {
                p = parts[i]; p.y += p.vy * k; p.ph += .02 * k; p.x += Math.sin(p.ph) * p.sway * .6 * k; p.rot += p.vr * k;
                if (p.y > H + 20) { p.y = -20; p.x = rnd(0, W); }
                if (p.x < -20) p.x = W + 20; else if (p.x > W + 20) p.x = -20;
                // full strength over the greeting, fading out lower down so the cards and text stay clear
                ctx.globalAlpha = fade * p.a * Math.max(.4, 1 - Math.max(0, p.y - 260) / (H * 1.1));
                var img = p.crystal ? sprites.crystal : sprites.dot, d = p.size;
                if (p.crystal) {
                    ctx.save(); ctx.translate(p.x, p.y); ctx.rotate(p.rot); ctx.drawImage(img, -d / 2, -d / 2, d, d); ctx.restore();
                } else ctx.drawImage(img, p.x - d / 2, p.y - d / 2, d, d);
            }
        } else if (scene === 'rain' || scene === 'thunder') {
            ctx.strokeStyle = 'rgba(96,165,250,1)'; ctx.lineWidth = 1.3; ctx.lineCap = 'round';
            for (i = 0; i < parts.length; i++) {
                p = parts[i]; p.y += p.vy * k; p.x -= p.vy * .22 * k;
                if (p.y > H) { p.y = rnd(-60, 0); p.x = rnd(0, W * 1.2); }
                ctx.globalAlpha = fade * p.a;
                ctx.beginPath(); ctx.moveTo(p.x, p.y); ctx.lineTo(p.x + p.len * .22, p.y - p.len); ctx.stroke();
            }
            if (scene === 'thunder' && age > 1500 && Math.random() < .004 * k && t - flash > 6000) {
                flash = t; document.body.classList.add('wx-flash'); setTimeout(function () { document.body.classList.remove('wx-flash'); }, 380);
            }
        } else if (scene === 'sun') {
            var cx = W - 120, cy = 70, rot = age / 4000;
            var g = ctx.createRadialGradient(cx, cy, 10, cx, cy, 420);
            g.addColorStop(0, 'rgba(253,224,71,.55)'); g.addColorStop(.35, 'rgba(251,191,36,.18)'); g.addColorStop(1, 'rgba(251,191,36,0)');
            ctx.fillStyle = g; ctx.fillRect(0, 0, W, H);
            ctx.save(); ctx.translate(cx, cy); ctx.rotate(rot);
            for (i = 0; i < 12; i++) {
                ctx.rotate(Math.PI / 6);
                ctx.fillStyle = 'rgba(253,224,71,.13)';
                ctx.beginPath(); ctx.moveTo(0, -8); ctx.lineTo(360, -28); ctx.lineTo(360, 28); ctx.closePath(); ctx.fill();
            }
            ctx.restore();
            ctx.fillStyle = 'rgba(253,230,138,.95)'; ctx.beginPath(); ctx.arc(cx, cy, 34, 0, 6.3); ctx.fill();
            for (i = 0; i < parts.length; i++) {
                p = parts[i]; p.y -= p.vy; p.ph += .03; if (p.y < -5) { p.y = H + 5; p.x = rnd(0, W); }
                ctx.globalAlpha = fade * (.35 + .35 * Math.sin(p.ph)); ctx.fillStyle = '#fbbf24';
                ctx.beginPath(); ctx.arc(p.x, p.y, p.r, 0, 6.3); ctx.fill();
            }
        } else if (scene === 'night') {
            var sky = ctx.createLinearGradient(0, 0, 0, H * .45);
            sky.addColorStop(0, 'rgba(30,27,75,.38)'); sky.addColorStop(1, 'rgba(30,27,75,0)');
            ctx.fillStyle = sky; ctx.fillRect(0, 0, W, H * .6);
            for (i = 0; i < parts.length; i++) {
                p = parts[i]; p.ph += p.sp;
                ctx.globalAlpha = fade * (.35 + .6 * Math.abs(Math.sin(p.ph))); ctx.fillStyle = '#fff';
                ctx.beginPath(); ctx.arc(p.x, p.y, p.r, 0, 6.3); ctx.fill();
            }
            var mx = W - 130, my = 80;
            ctx.save();
            ctx.beginPath(); ctx.rect(0, 0, W, H); ctx.moveTo(mx + 39, my - 9); ctx.arc(mx + 13, my - 9, 26, 0, Math.PI * 2, true); ctx.clip('evenodd');
            ctx.globalAlpha = fade; ctx.fillStyle = 'rgba(254,249,195,.97)'; ctx.shadowColor = 'rgba(254,240,138,.9)'; ctx.shadowBlur = 28;
            ctx.beginPath(); ctx.arc(mx, my, 30, 0, 6.3); ctx.fill();
            ctx.restore();
        } else if (scene === 'tricolour' || scene === 'confetti' || scene === 'petals' || scene === 'marigold') {
            var keep = Math.round(32 * Math.max(.7, W * H / 1e6)), introOver = age > 9000;
            for (i = parts.length - 1; i >= 0; i--) {
                p = parts[i]; p.y += p.vy * k; p.ph += .03 * k; p.x += (p.vx + Math.sin(p.ph) * .7) * k; p.rot += p.vr * k; p.flip += p.vf * k;
                if (p.y > H + 20) {
                    if (introOver && parts.length > keep) { parts.splice(i, 1); continue; }   // the burst thins out to a light fall
                    parts[i] = piece(scene, -20); continue;
                }
                ctx.globalAlpha = fade * depth(p.y);
                ctx.save(); ctx.translate(p.x, p.y); ctx.rotate(p.rot); ctx.scale(1, Math.cos(p.flip));
                ctx.fillStyle = p.col;
                if (p.petal) { ctx.beginPath(); ctx.ellipse(0, 0, p.w / 2, p.h / 2, 0, 0, 6.3); ctx.fill(); }
                else ctx.fillRect(-p.w / 2, -p.h / 2, p.w, p.h);
                if (p.col === '#ffffff') { ctx.strokeStyle = 'rgba(100,116,139,.55)'; ctx.lineWidth = .8; if (p.petal) ctx.stroke(); else ctx.strokeRect(-p.w / 2, -p.h / 2, p.w, p.h); }
                ctx.restore();
            }
        } else if (scene === 'care' || scene === 'hearts') {
            var keepF = Math.round(18 * Math.max(.7, W * H / 1e6)), overF = age > 12000;
            for (i = parts.length - 1; i >= 0; i--) {
                p = parts[i]; p.y -= p.vy * k; p.ph += .02 * k; p.x += Math.sin(p.ph) * p.sway * k;
                if (p.y < -30) {
                    if (overF && parts.length > keepF) { parts.splice(i, 1); continue; }
                    parts[i] = floater(scene, H + 20); continue;
                }
                ctx.globalAlpha = fade * p.a * Math.max(.6, depth(p.y)) * Math.min(1, p.y / 140);   // fade out near the top
                ctx.fillStyle = p.col;
                if (p.cross) { var c2 = p.size * .6; ctx.fillRect(p.x - c2 * .3, p.y - c2, c2 * .6, c2 * 2); ctx.fillRect(p.x - c2, p.y - c2 * .3, c2 * 2, c2 * .6); }
                else heart(p.x, p.y, p.size * .8);
            }
        } else if (scene === 'fireworks') {
            // rockets go up and burst: quickly during the opening burst, then one every few seconds
            if (t > nextShot) { launch(); if (intro && age < 8000 && Math.random() < .5) launch(); nextShot = t + (intro && age < 8000 ? rnd(300, 600) : rnd(2600, 4200)); }
            for (i = parts.length - 1; i >= 0; i--) {
                rocket(parts[i], i, k, fade);
            }
        } else if (scene === 'diwali') {
            // a row of diyas along the bottom, golden sparks rising, and a few golden rockets (more in the opening burst)
            if (t > nextShot) { launch(PAL.diwali); nextShot = t + (intro && age < 7000 ? rnd(450, 800) : rnd(4500, 7000)); }
            var keepE = Math.round(26 * Math.max(.7, W * H / 1e6));
            for (i = parts.length - 1; i >= 0; i--) {
                p = parts[i];
                if (p.t) { rocket(p, i, k, fade); continue; }
                p.y -= p.vy * k; p.ph += .03 * k; p.x += Math.sin(p.ph) * p.sway * k;
                if (p.y < H * .25) {
                    if (age > 9000 && parts.length > keepE + 8) { parts.splice(i, 1); continue; }
                    parts[i] = ember(H + 10); continue;
                }
                ctx.globalAlpha = fade * Math.min(1, (p.y - H * .25) / 160) * (.5 + .5 * Math.abs(Math.sin(p.ph * 2)));
                ctx.fillStyle = p.col; ctx.beginPath(); ctx.arc(p.x, p.y, p.r, 0, 6.3); ctx.fill();
            }
            var dg = Math.max(70, Math.min(110, W / 14));
            for (var dx = dg / 2, di = 0; dx < W; dx += dg, di++) {
                ctx.globalAlpha = fade * .9;
                diya(dx, H - 14, 11, Math.sin(age / 90 + di * 2.1) * .5 + Math.sin(age / 37 + di) * .5);
            }
        } else if (scene === 'holi') {
            // powder puffs opening here and there (many in the opening burst), fine powder drifting down
            if (t > nextShot) {
                puff(rnd(W * .05, W * .95), rnd(H * .05, H * (intro && age < 7000 ? .7 : .4)));
                nextShot = t + (intro && age < 7000 ? rnd(180, 380) : rnd(1800, 3200));
            }
            var keepD = Math.round(26 * Math.max(.7, W * H / 1e6));
            for (i = parts.length - 1; i >= 0; i--) {
                p = parts[i];
                if (p.t === 'puff') {
                    p.r += (p.max - p.r) * .035 * k; p.life -= p.decay * k;
                    if (p.life <= 0) { parts.splice(i, 1); continue; }
                    var pg = ctx.createRadialGradient(p.x, p.y, 0, p.x, p.y, p.r);
                    pg.addColorStop(0, rgba(p.col, .5 * p.life)); pg.addColorStop(.6, rgba(p.col, .22 * p.life)); pg.addColorStop(1, rgba(p.col, 0));
                    ctx.globalAlpha = fade * depth(p.y); ctx.fillStyle = pg; ctx.beginPath(); ctx.arc(p.x, p.y, p.r, 0, 6.3); ctx.fill();
                    continue;
                }
                p.y += p.vy * k; p.ph += .025 * k; p.x += Math.sin(p.ph) * p.sway * k;
                if (p.y > H + 10) {
                    if (age > 9000 && parts.length > keepD + 6) { parts.splice(i, 1); continue; }
                    parts[i] = dust(-10); continue;
                }
                ctx.globalAlpha = fade * p.a * depth(p.y); ctx.fillStyle = p.col;
                ctx.beginPath(); ctx.arc(p.x, p.y, p.r, 0, 6.3); ctx.fill();
            }
        } else if (scene === 'eid') {
            // crescent moon with a star, twinkling stars, lanterns swinging from the top
            for (i = 0; i < parts.length; i++) {
                p = parts[i]; p.ph += p.sp * k;
                ctx.globalAlpha = fade * (.3 + .6 * Math.abs(Math.sin(p.ph))); ctx.fillStyle = '#fde68a';
                ctx.beginPath(); ctx.arc(p.x, p.y, p.r, 0, 6.3); ctx.fill();
            }
            var ex0 = W - 150, ey0 = 78;
            ctx.save(); ctx.globalAlpha = fade;
            ctx.beginPath(); ctx.rect(0, 0, W, H); ctx.moveTo(ex0 + 42, ey0 - 8); ctx.arc(ex0 + 14, ey0 - 8, 28, 0, Math.PI * 2, true); ctx.clip('evenodd');
            ctx.fillStyle = '#fcd34d'; ctx.shadowColor = 'rgba(252,211,77,.9)'; ctx.shadowBlur = 24;
            ctx.beginPath(); ctx.arc(ex0, ey0, 32, 0, 6.3); ctx.fill();
            ctx.restore();
            ctx.globalAlpha = fade; ctx.fillStyle = '#fcd34d'; ctx.shadowColor = 'rgba(252,211,77,.9)'; ctx.shadowBlur = 10;
            star(ex0 + 40, ey0 - 2, 9, age / 3000); ctx.shadowBlur = 0;
            // lanterns only over the empty right half of the greeting, short, so the name and chips stay clear
            var lcols = ['#f59e0b', '#10b981', '#ef4444', '#8b5cf6', '#06b6d4'], lgap = Math.max(110, W / 12);
            for (var lx2 = Math.max(W * .5, 620), li = 0; lx2 < W - 230; lx2 += lgap, li++) {
                ctx.globalAlpha = fade * .9;
                lantern(lx2, 0, 8 + (li % 3) * 12, age / 1400 + li * 1.3, .6 + .4 * Math.abs(Math.sin(age / 900 + li)), lcols[li % lcols.length]);
            }
        } else if (scene === 'christmas') {
            // a string of twinkling lights along the top, light snow and a few gold stars
            var gap = 46, sag = 14;
            ctx.globalAlpha = fade * .55; ctx.strokeStyle = '#166534'; ctx.lineWidth = 1.5; ctx.beginPath();
            for (var lx = 0; lx <= W + gap; lx += 8) { var ly = 6 + sag * Math.abs(Math.sin(lx / (gap * 2) * Math.PI)); if (lx === 0) ctx.moveTo(lx, ly); else ctx.lineTo(lx, ly); }
            ctx.stroke();
            for (var bx = gap / 2, bi = 0; bx < W; bx += gap, bi++) {
                var by = 8 + sag * Math.abs(Math.sin(bx / (gap * 2) * Math.PI)), on = .45 + .55 * Math.abs(Math.sin(age / 700 + bi * 1.7));
                var col = PAL.christmas.at(bi % PAL.christmas.length);
                ctx.globalAlpha = fade * on; ctx.fillStyle = col; ctx.shadowColor = col; ctx.shadowBlur = 10 * on;
                ctx.beginPath(); ctx.ellipse(bx, by + 6, 4, 6, 0, 0, 6.3); ctx.fill(); ctx.shadowBlur = 0;
            }
            for (i = 0; i < parts.length; i++) {
                p = parts[i]; p.y += p.vy * k; p.ph += .02 * k; p.x += Math.sin(p.ph) * p.sway * .6 * k; p.rot += p.vr * k;
                if (p.y > H + 20) { p.y = -20; p.x = rnd(0, W); }
                ctx.globalAlpha = fade * p.a * depth(p.y);
                if (p.kind === 'star') { ctx.fillStyle = '#eab308'; ctx.shadowColor = 'rgba(234,179,8,.7)'; ctx.shadowBlur = 6; star(p.x, p.y, p.size * .55, p.rot); ctx.shadowBlur = 0; }
                else { ctx.save(); ctx.translate(p.x, p.y); ctx.rotate(p.rot); ctx.drawImage(sprites.crystal, -p.size / 2, -p.size / 2, p.size, p.size); ctx.restore(); }
            }
        } else if (scene === 'clouds' || scene === 'fog') {
            for (i = 0; i < parts.length; i++) {
                p = parts[i]; p.x += p.vx; if (p.x - p.w > W) p.x = -p.w;
                ctx.globalAlpha = fade;
                if (scene === 'fog') { ctx.fillStyle = 'rgba(226,232,240,' + p.a + ')'; ctx.fillRect(p.x - p.w, p.y, p.w * 3, 26); }
                else { ctx.shadowColor = 'rgba(100,116,139,.35)'; ctx.shadowBlur = 18; cloud(p.x, p.y, p.w, p.a); ctx.shadowBlur = 0; }
            }
        }
        ctx.globalAlpha = 1;
        raf = requestAnimationFrame(frame);
    }

    function play(s, force, full) {   // full: the opening burst of a special day
        if (reduce || (!force && effectsOff())) return;
        intro = !!full; nextShot = 0;
        stop();
        canvas = document.createElement('canvas');
        canvas.className = 'wx-canvas wx-canvas-' + s;
        canvas.setAttribute('aria-hidden', 'true');
        document.body.appendChild(canvas);
        ctx = canvas.getContext('2d');
        size(); scene = s; seed(s); started = performance.now(); flash = 0; last = 0;
        raf = requestAnimationFrame(frame);
    }
    window.addEventListener('resize', function () { if (canvas) { size(); intro = false; seed(scene); } });
    // pause while the tab is hidden, go on when it is back (the animation runs as long as Home is open)
    document.addEventListener('visibilitychange', function () {
        if (!canvas) return;
        if (document.hidden) { cancelAnimationFrame(raf); raf = 0; }
        else if (!raf) { last = 0; raf = requestAnimationFrame(frame); }
    });

    showOccasion();
    start();
})();
