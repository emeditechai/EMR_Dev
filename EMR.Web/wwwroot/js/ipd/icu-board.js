/* IPD > ICU Board (Phase 8, SQLScripts/2493; plain words, warning score, safety flags, lines & care checks, fluid: 2653;
   medicines, doctor round, critical LAB values with 'inform the under-care doctor', nurse on duty, handover: 2662).
   Config window.IcuBoard = { base, canPatient, canInform }. Refreshes every minute. */
(function () {
    'use strict';
    const P = window.IcuBoard, E = v => Ipd.esc(v), $ = id => document.getElementById(id);
    const ABN = { Hr: [50, 120], Sbp: [90, 180], Map: [65, 110], Rr: [10, 30], SpO2: [92, 100], TempC: [36, 38.3], Gcs: [9, 15] };
    const bad = (k, x) => x != null && ABN[k] && (Number(x) < ABN[k][0] || Number(x) > ABN[k][1]);
    // arrow against the reading before: up / down when it moved by more than a small step
    const STEP = { Hr: 10, Sbp: 10, SpO2: 2, Rr: 3, TempC: 0.5 };
    const arrow = (k, now, prev) => {
        if (now == null || prev == null || !STEP[k]) return '';
        const d = Number(now) - Number(prev);
        return Math.abs(d) < STEP[k] ? '' : `<i class="bi bi-arrow-${d > 0 ? 'up' : 'down'}-short" title="was ${E(Number(prev))}"></i>`;
    };
    const vt = (label, k, val, raw, prev) => `<div><small>${label}</small><span class="${bad(k, raw) ? 'abn' : ''}">${val == null || val === '' ? '—' : E(val)}${arrow(k, raw, prev)}</span></div>`;

    // warning score (NEWS2) in plain words
    const SCORE = {
        HIGH: ['danger', 'Danger: call the doctor now'],
        MEDIUM: ['urgent', 'Needs urgent review'],
        LOW_MEDIUM: ['watch', 'One reading is far off: tell the doctor'],
        LOW: ['ok', 'Stable']
    };
    const CODE = { DNR: 'Do not resuscitate (DNR)', DNI: 'Do not put in a breathing tube (DNI)', DNR_DNI: 'No CPR, no breathing tube (DNR / DNI)', LIMITED: 'Limited treatment only' };
    const highRisk = x => x === 'HIGH' || x === 'VERY_HIGH';
    const CARE = { VAP: 'Breathing tube care', CLABSI: 'Central line care', CAUTI: 'Urine catheter care' };

    function score(p) {
        if (p.News2 == null) return `<div class="icu-score none" title="NEWS2 needs heart rate, BP, breathing rate, oxygen level, temperature and GCS in the last reading">Warning score: not ready <small>(a reading is missing)</small></div>`;
        const [cls, words] = SCORE[p.News2Risk] || SCORE.LOW;
        let trend = '';
        if (p.PrevNews2 != null && p.PrevNews2 !== p.News2)
            trend = p.News2 > p.PrevNews2 ? `<span class="trend worse"><i class="bi bi-arrow-up"></i> getting worse (was ${p.PrevNews2})</span>`
                : `<span class="trend better"><i class="bi bi-arrow-down"></i> getting better (was ${p.PrevNews2})</span>`;
        return `<div class="icu-score ${cls}"><b>${p.News2}</b> ${words} ${trend}</div>`;
    }

    function flags(p) {
        const f = [];
        if (p.Allergies) f.push(`<span class="icu-flag red" title="Known allergies"><i class="bi bi-exclamation-octagon"></i> Allergy: ${E(p.Allergies)}</span>`);
        if (p.CodeStatus && CODE[p.CodeStatus]) f.push(`<span class="icu-flag dark"><i class="bi bi-heartbreak"></i> ${CODE[p.CodeStatus]}</span>`);
        if (p.IsolationType) f.push(`<span class="icu-flag amber" title="${E(p.IsolationReason || '')}"><i class="bi bi-shield-exclamation"></i> Isolation: ${E(String(p.IsolationType).toLowerCase())}</span>`);
        if (highRisk(p.FallRisk)) f.push('<span class="icu-flag amber"><i class="bi bi-person-down"></i> High fall risk</span>');
        if (highRisk(p.SoreRisk)) f.push('<span class="icu-flag amber"><i class="bi bi-bandaid"></i> High bed-sore risk</span>');
        return f.length ? `<div class="icu-flags">${f.join('')}</div>` : '';
    }

    function lines(p) {
        const ls = (p.Lines || '').split(';').filter(Boolean).map(x => x.split('|'));
        const done = {}; (p.ChecksToday || '').split(';').filter(Boolean).forEach(x => { const [b, d, t] = x.split('|'); done[b] = [Number(d), Number(t)]; });
        const need = [p.NeedVap && 'VAP', p.NeedClabsi && 'CLABSI', p.NeedCauti && 'CAUTI'].filter(Boolean);
        if (!ls.length && !need.length) return '';
        const chips = ls.map(([name, days]) => `<span class="icu-line" title="in place for ${days} day(s)">${E(name)} · day ${E(days)}</span>`).join('');
        const checks = need.map(b => {
            const d = done[b];
            if (!d) return `<span class="icu-check due"><i class="bi bi-clipboard-x"></i> ${CARE[b]}: not done today</span>`;
            return d[0] === d[1] ? `<span class="icu-check ok"><i class="bi bi-clipboard-check"></i> ${CARE[b]}: done</span>`
                : `<span class="icu-check part"><i class="bi bi-clipboard-minus"></i> ${CARE[b]}: ${d[0]} of ${d[1]} steps</span>`;
        }).join('');
        return `<div class="icu-sec"><small>Lines &amp; tubes</small>${chips || '<span class="text-muted small">none</span>'}${checks ? `<div class="mt-1">${checks}</div>` : ''}</div>`;
    }

    function fluid(p) {
        const inn = Number(p.InMl || 0), out = Number(p.UrineMl || 0) + Number(p.OtherMl || 0);
        if (!inn && !out && p.Urine6h == null) return '';
        const bal = inn - out;
        let urine = '';
        if (p.Urine6h != null) {
            const perKg = p.WeightKg ? Number(p.Urine6h) / Number(p.WeightKg) / 6 : null;
            urine = `<span class="${perKg != null && perKg < 0.5 ? 'abn' : ''}" title="${perKg != null ? 'Less than 0.5 ml per kg per hour is low' : 'Record the weight to see ml per kg per hour'}">Urine last 6 h: <b>${p.Urine6h} ml</b>${perKg != null ? ` (${perKg.toFixed(1)} ml/kg/h${perKg < 0.5 ? ', low' : ''})` : ''}</span>`;
        }
        return `<div class="icu-sec"><small>Fluid since 8 AM</small><span>In <b>${inn}</b> ml · Out <b>${out}</b> ml · Balance <b class="${bal > 0 ? 'text-primary' : 'text-danger'}">${bal > 0 ? '+' : ''}${bal}</b> ml</span>${urine ? '<br>' + urine : ''}</div>`;
    }

    // medicines, doctor round, nurse on duty, handover (2662)
    function care(p) {
        const it = [];
        if (p.MedsMissed) it.push(`<span class="icu-check due"><i class="bi bi-capsule"></i> ${p.MedsMissed} medicine dose(s) missed</span>`);
        if (p.MedsDue) it.push(`<span class="icu-check part"><i class="bi bi-alarm"></i> ${p.MedsDue} dose(s) due within the hour</span>`);
        it.push(p.RoundToday ? `<span class="icu-check ok" title="${E(Ipd.dt(p.LastRoundAt))}"><i class="bi bi-person-check"></i> Doctor round done (${E(p.LastRoundBy || '')})</span>`
            : `<span class="icu-check due" title="${p.LastRoundAt ? 'Last round ' + E(Ipd.dt(p.LastRoundAt)) : 'No round note yet'}"><i class="bi bi-person-x"></i> No doctor round today</span>`);
        const who = `<div class="small mt-1"><i class="bi bi-person-badge text-primary"></i> Nurse now: ${p.NurseNow ? '<b>' + E(p.NurseNow) + '</b>' : '<span class="text-danger fw-semibold">none given</span>'}
            · <i class="bi bi-stethoscope text-primary"></i> Under care of <b>${E(p.CareDoctorName || '—')}</b>
            ${p.LastHandoverAt ? ` · Handover ${E(Ipd.dt(p.LastHandoverAt))}${p.HandoverPending ? ' <span class="text-danger fw-semibold">(not received)</span>' : ''}` : ''}</div>`;
        return `<div class="icu-sec"><small>Care today</small>${it.join('')}${who}</div>`;
    }
    let crits = {};
    function critical(p) {
        const list = crits[p.AdmissionId] || []; if (!list.length) return '';
        return `<div class="icu-crit">${list.map(c => `<div class="d-flex align-items-center gap-1 flex-wrap">
            <span class="badge ${c.Severity === 'PANIC' ? 'text-bg-danger' : 'text-bg-warning'}">${c.Severity === 'PANIC' ? 'PANIC' : 'Critical'}</span>
            <b>${E(c.TestName)} ${E(c.TestValue)} ${E(c.Unit || '')}</b>
            ${c.DoctorInformed ? '<span class="icu-check ok ms-auto"><i class="bi bi-check2"></i> doctor told</span>'
                : `<span class="icu-check due ms-auto">doctor not told</span>${P.canInform ? `<button type="button" class="btn btn-sm btn-danger py-0 px-2" data-inform="${c.LabEntryDetailId}" data-adm="${p.AdmissionId}">Inform doctor</button>` : ''}`}
            </div>`).join('')}</div>`;
    }

    // time in ICU as "2 d 5 h 07 min" / "5 h 07 min" / "42 min"
    const icuTime = m => { m = Math.max(0, Number(m) || 0); const d = Math.floor(m / 1440), h = Math.floor(m % 1440 / 60), mi = m % 60;
        return (d ? d + ' d ' : '') + (d || h ? h + ' h ' : '') + String(mi).padStart(d || h ? 2 : 1, '0') + ' min'; };
    // small graph of the last 24 hours: heart rate, top BP, oxygen level, each on its own scale
    function spark(rows) {
        if (!rows || rows.length < 2) return '';
        const W = 260, H = 34, t0 = new Date(rows[0].ObservedAt).getTime(), t1 = new Date(rows[rows.length - 1].ObservedAt).getTime() || t0 + 1;
        const line = (k, color) => {
            const pts = rows.filter(r => r[k] != null); if (pts.length < 2) return '';
            const vs = pts.map(r => Number(r[k])), lo = Math.min(...vs), hi = Math.max(...vs), span = hi - lo || 1;
            const d = pts.map(r => `${((new Date(r.ObservedAt).getTime() - t0) / (t1 - t0 || 1) * W).toFixed(1)},${(H - 3 - (Number(r[k]) - lo) / span * (H - 6)).toFixed(1)}`).join(' ');
            return `<polyline points="${d}" fill="none" stroke="${color}" stroke-width="1.6" />`;
        };
        return `<div class="icu-sec"><small>Last 24 hours <span class="lg"><i style="background:#dc2626"></i>heart rate <i style="background:#2563eb"></i>BP <i style="background:#16a34a"></i>oxygen</span></small>
            <svg class="icu-mini" viewBox="0 0 ${W} ${H}" preserveAspectRatio="none">${line('Hr', '#dc2626')}${line('Sbp', '#2563eb')}${line('SpO2', '#16a34a')}</svg></div>`;
    }

    let links = {};   // admission id -> patient page on the ICU tab, encrypted by the server (CLAUDE.md)
    async function load() {
        let D;
        try { D = await Ipd.get(P.base + 'BoardData'); links = D.links || {}; } catch (e) { $('cards').innerHTML = `<div class="alert alert-danger">${E(e.message)}</div>`; return; }
        const pts = D.patients || [], beds = (D.beds || [])[0] || {}, rets = D.returns || [], series = {};
        crits = {}; (D.criticals || []).forEach(c => (crits[c.AdmissionId] = crits[c.AdmissionId] || []).push(c));
        window.__icuPts = pts;
        (D.series || []).forEach(r => (series[r.AdmissionId] = series[r.AdmissionId] || []).push(r));
        const late = pts.filter(p => p.MinutesSinceObs == null || p.MinutesSinceObs > 60);
        const danger = pts.filter(p => p.News2Risk === 'HIGH' || p.News2Risk === 'MEDIUM');
        const checksDue = pts.reduce((n, p) => {
            const done = (p.ChecksToday || '').split(';').filter(Boolean).map(x => x.split('|')[0]);
            return n + [p.NeedVap && 'VAP', p.NeedClabsi && 'CLABSI', p.NeedCauti && 'CAUTI'].filter(b => b && !done.includes(b)).length;
        }, 0);
        const k = (c, label, val, sub) => `<div class="ipdx-kpi"><small>${label}</small><b style="color:${c}">${val}</b><span class="small text-muted">${sub}</span></div>`;
        $('kpis').innerHTML = k('#6d28d9', 'Patients in ICU', pts.length, `${beds.Occupied || 0} of ${beds.IcuBeds || 0} ICU beds in use`)
            + k('#b91c1c', 'Need a doctor now', danger.length, 'warning score 5 or more')
            + k('#7c3aed', 'On breathing machine', pts.filter(p => p.OnVentilator).length, 'ventilator / BiPAP')
            + k('#0f766e', 'Care checks due', checksDue, 'lines & tubes, today')
            + k('#b45309', 'Readings late', late.length, 'nothing in the last hour')
            + k('#be123c', 'Came back to ICU', rets.length, 'within 48 h, last 30 days')
            + k('#dc2626', 'Critical lab, doctor not told', pts.reduce((n, p) => n + (p.CriticalNotTold || 0), 0), 'inform the under-care doctor')
            + k('#c2410c', 'Doses missed', pts.reduce((n, p) => n + (p.MedsMissed || 0), 0), 'last 24 h, not charted')
            + k('#475569', 'No doctor round', pts.filter(p => !p.RoundToday).length, 'today');
        // sickest first: danger, urgent, watch, then the rest in bed order
        const rank = p => p.CriticalNotTold ? -1 : (({ HIGH: 0, MEDIUM: 1, LOW_MEDIUM: 2 })[p.News2Risk] ?? 3);
        const sorted = pts.slice().sort((a, b) => rank(a) - rank(b));
        $('cards').innerHTML = sorted.length ? sorted.map(p => `<div class="icu-card ${p.News2Risk === 'HIGH' ? 'danger' : p.IsReturn48h ? 'ret' : (p.MinutesSinceObs == null || p.MinutesSinceObs > 60) ? 'late' : ''}" data-id="${p.AdmissionId}">
            <div class="d-flex justify-content-between"><span class="bed">${E(p.WardName || '')} · ${E(p.BedNumber)}</span><span class="small text-muted" title="In ICU since ${p.IcuInAt ? Ipd.dt(p.IcuInAt) : ''}">${icuTime(p.IcuMinutes)} in ICU</span></div>
            <div class="name">${E(p.PatientName)} <small class="text-muted fw-normal">${E(p.AgeText || '')} ${E(p.Gender || '')}</small></div>
            <div class="sub">${E(p.IpNo)} · ${E(p.ConsultantName || '')}${p.ProvisionalDiagnosis ? ' · ' + E(p.ProvisionalDiagnosis) : ''}</div>
            ${score(p)}${critical(p)}${flags(p)}
            <div class="mt-1">${p.OnVentilator ? '<span class="icu-badge vent">On breathing machine</span> ' : ''}${p.RunningInfusions ? `<span class="icu-badge vent" title="${E(p.InfusionDrugs)}">${p.RunningInfusions} drip(s) running</span> ` : ''}
                ${p.IsReturn48h ? '<span class="icu-badge ret">Came back within 48 h</span> ' : ''}${p.MinutesSinceObs == null ? '<span class="icu-badge late">No reading yet</span>' : p.MinutesSinceObs > 60 ? `<span class="icu-badge late">Last reading ${p.MinutesSinceObs} min ago</span>` : ''}</div>
            <div class="icu-vitals">${vt('Heart', 'Hr', p.Hr, p.Hr, p.PrevHr)}${vt('BP', 'Sbp', p.Sbp != null ? p.Sbp + '/' + p.Dbp : null, p.Sbp, p.PrevSbp)}${vt('MAP', 'Map', p.Map, p.Map)}${vt('Oxygen', 'SpO2', p.SpO2 != null ? Number(p.SpO2) + '%' : null, p.SpO2, p.PrevSpO2)}
                ${vt('Breaths', 'Rr', p.Rr, p.Rr, p.PrevRr)}${vt('Temp', 'TempC', p.TempC != null ? Number(p.TempC) : null, p.TempC, p.PrevTempC)}${vt('GCS', 'Gcs', p.Gcs, p.Gcs)}${vt('FiO2', '', p.FiO2 != null ? p.FiO2 + (p.VentMode ? ' ' + p.VentMode : '') : null, null)}</div>
            ${spark(series[p.AdmissionId])}${care(p)}${lines(p)}${fluid(p)}
          </div>`).join('') : '<div class="alert alert-light border">No patient in an ICU bed.</div>';
        $('returns').innerHTML = rets.length ? rets.map(r => `<tr><td>${E(r.PatientName)}</td><td>${E(r.IpNo)}</td><td>${Ipd.dt(r.PrevOutAt)}</td><td>${Ipd.dt(r.InAt)}</td><td class="text-end">${Number(r.HoursSincePrev).toFixed(1)}</td></tr>`).join('')
            : '<tr><td colspan="5" class="text-muted small">None in the last 30 days.</td></tr>';
        $('nabh').innerHTML = (D.nabh || []).map(r => {
            const pct = r.DeviceDays ? Math.round(r.FullCheckDays * 100 / r.DeviceDays) : null;
            return `<tr><td class="fw-semibold">${CARE[r.Bundle]} <small class="text-muted">${E(r.Bundle)}</small></td><td class="text-end">${r.DeviceDays}</td><td class="text-end">${r.FullCheckDays}</td>
                <td class="text-end fw-semibold ${pct == null ? 'text-muted' : pct >= 90 ? 'text-success' : pct >= 70 ? 'text-warning' : 'text-danger'}">${pct == null ? '—' : pct + '%'}</td></tr>`;
        }).join('');
        $('asOf').textContent = 'As of ' + new Date().toLocaleTimeString('en-US', { hour: '2-digit', minute: '2-digit' });
    }
    $('cards').addEventListener('click', e => {
        const b = e.target.closest('[data-inform]'); if (b) { e.stopPropagation(); return inform(Number(b.dataset.inform), Number(b.dataset.adm)); }
        const c = e.target.closest('.icu-card'); const u = c && P.canPatient && links[c.dataset.id]; if (u) window.location.href = u; });
    // inform the under-care doctor of a critical value: WhatsApp (message sent), phone call or in person
    async function inform(entryId, admId) {
        const p = (window.__icuPts || []).find(x => x.AdmissionId === admId) || {}, c = (crits[admId] || []).find(x => x.LabEntryDetailId === entryId) || {};
        const r = await Swal.fire({
            title: 'Inform the under-care doctor',
            html: `<div class="text-start small"><div class="mb-2"><b>${E(p.PatientName || '')}</b> · ${E(p.BedNumber || '')}<br><span class="text-danger fw-semibold">${E(c.TestName)} ${E(c.TestValue)} ${E(c.Unit || '')}</span></div>
                <label class="form-label small fw-semibold">Doctor</label><input id="iName" class="form-control form-control-sm mb-2" value="${E(p.CareDoctorName || '')}" />
                <label class="form-label small fw-semibold">How</label><select id="iMode" class="form-select form-select-sm mb-2">
                    <option value="WHATSAPP">WhatsApp message (sent now)</option><option value="PHONE">Phone call (I spoke to the doctor)</option>
                    <option value="SMS">SMS</option><option value="EMAIL">E-mail (sent now)</option><option value="INPERSON">In person</option></select>
                <label class="form-label small fw-semibold">Mobile / e-mail</label><input id="iContact" class="form-control form-control-sm mb-2" value="${E(p.CareDoctorPhone || '')}" />
                <div class="form-check mb-2"><input class="form-check-input" type="checkbox" id="iRead" /><label class="form-check-label" for="iRead">The doctor read the value back</label></div>
                <label class="form-label small fw-semibold">Remarks (doctor's advice)</label><input id="iRem" class="form-control form-control-sm" maxlength="500" /></div>`,
            didOpen: () => { document.getElementById('iMode').addEventListener('change', ev => { document.getElementById('iContact').value = ev.target.value === 'EMAIL' ? (p.CareDoctorEmail || '') : (p.CareDoctorPhone || ''); }); },
            showCancelButton: true, confirmButtonText: 'Save', confirmButtonColor: '#dc2626',
            preConfirm: () => ({ name: document.getElementById('iName').value.trim(), mode: document.getElementById('iMode').value, contact: document.getElementById('iContact').value.trim(),
                readBack: document.getElementById('iRead').checked, remarks: document.getElementById('iRem').value.trim() })
        });
        if (!r.isConfirmed) return;
        const v = r.value;
        const x = await Ipd.post(P.base + 'InformDoctor', { labEntryDetailId: entryId, mode: v.mode, contactNo: v.contact || null, informedName: v.name || null,
            readBack: v.readBack, remarks: v.remarks || null, sendMessage: v.mode === 'WHATSAPP' || v.mode === 'EMAIL' });
        if (!x.success) return Ipd.error(x.error);
        Ipd.toast(x.data && x.data.Queued ? 'Saved; the message is being sent to the doctor' : 'Saved'); load();
    }
    $('refresh').addEventListener('click', load);
    load(); setInterval(load, 60000);
})();
