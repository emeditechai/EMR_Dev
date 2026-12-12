/* IPD Patient > Doctor Visits > Prescribe (SQLScripts/2627): what the doctor recommended at a visit.
   The doctor's lines are collected in the dialog, then "Save & send" makes each one through its own flow, with that flow's rules
   and permission (same as on the other tabs), and links it to the visit:
     Medicine / Procedure-service / Diet / Nursing instruction -> IpdClinical/SaveOrder  (allergy, interaction, verbal order + countersign;
                                                                 no pharmacy indent here: indents are raised on the Medicines tab)
     LAB test / Radiology                                      -> IpdLab/Order          (on the IP bill, sample + token)
     Cross-consultation                                        -> IpdClinical/CrossConsult
     Bed / ward transfer                                       -> IpdClinical/TransferRequest (ward staff transfer with Transfer Bed)
   then IpdClinical/VisitRxLink. A line that fails stays in the list with its error; the others are saved. Then IpdClinical/VisitRxNotify
   alerts the Nursing Station of the patient's ward (its screen) and the Nursing Station users (bell, pushed live / desktop).
   Needs window.IpdClin (clinical.js config), window.IpdLab, js/ipd/clin-common.js. */
(function () {
    'use strict';
    const C = window.IpdClin, L = window.IpdLab, U = window.IpdClinUi;
    if (!C || !U) return;
    const { E, $ } = U, base = C.base;
    const KIND = {
        MED: ['Medicine', 'bi-capsule-pill', '#2563eb'], LAB: ['LAB test', 'bi-droplet-half', '#dc2626'], RAD: ['Radiology', 'bi-radioactive', '#7c3aed'],
        SERVICE: ['Procedure / service', 'bi-scissors', '#0891b2'], DIET: ['Diet', 'bi-egg-fried', '#16a34a'], NURSING: ['Nursing instruction', 'bi-chat-square-text', '#d97706'],
        CONSULT: ['Cross-consultation', 'bi-people', '#db2777'], TRANSFER: ['Bed / ward transfer', 'bi-arrow-left-right', '#475569']
    };
    const ROUTES = [['PO', 'Oral (PO)'], ['IV', 'Intravenous (IV)'], ['IM', 'Intramuscular (IM)'], ['SC', 'Subcutaneous (SC)'], ['SL', 'Sublingual'],
        ['INH', 'Inhalation'], ['NEB', 'Nebulisation'], ['TOP', 'Topical'], ['PR', 'Per rectal'], ['PV', 'Per vaginal'], ['RT', 'Ryle\'s tube'], ['ID', 'Intradermal'],
        ['EYE', 'Eye'], ['EAR', 'Ear'], ['NASAL', 'Nasal'], ['TD', 'Transdermal'], ['OTHER', 'Other']];
    const DIETS = ['Normal diet', 'Soft diet', 'Semi-solid diet', 'Liquid diet', 'Clear liquid diet', 'Diabetic diet', 'Low salt diet', 'Renal diet', 'Cardiac diet',
        'High protein diet', 'Low fat diet', 'NPO (nothing by mouth)', 'Ryle\'s tube feed', 'Other'];
    const PRI = [['ROUTINE', 'Routine'], ['URGENT', 'Urgent'], ['STAT', 'STAT']];
    const STATUS = {
        ACTIVE: ['active', 'text-bg-primary'], COMPLETED: ['completed', 'text-bg-success'], STOPPED: ['stopped', 'text-bg-secondary'], CANCELLED: ['cancelled', 'text-bg-light border'],
        ORDERED: ['ordered', 'text-bg-primary'], IN_PROCESS: ['in process', 'text-bg-info'], REPORTED: ['reported', 'text-bg-success'],
        REQUESTED: ['requested', 'text-bg-warning'], SEEN: ['seen', 'text-bg-success'], DONE: ['done', 'text-bg-success']
    };
    const can = {
        order: !!C.can.order, consult: !!C.can.consult, lab: !!(L && L.can && L.can.order)
    };
    let clin = null, data = null, visit = null, lines = [], kind = 'MED', labItems = {}, pick = null, picks = [];

    const st = () => (clin && clin.state && clin.state[0]) || {};
    const kindAllowed = k => ['LAB', 'RAD'].includes(k) ? can.lab : k === 'CONSULT' ? can.consult : can.order;
    window.IpdRx = { canPrescribe: () => C.open && (can.order || can.consult || can.lab) };

    async function loadData() {
        data = await Ipd.get(`${base}VisitRxData?id=${C.id}`);
        return data;
    }

    // ── badges on the visit rows: "Rx 3" + View prescription in the menu ──
    async function decorate() {
        const rows = document.querySelectorAll('tr[data-head="DOCTOR"][data-charge]');
        if (!rows.length) return;
        try { await loadData(); } catch { return; }
        rows.forEach(tr => {
            const id = Number(tr.dataset.charge), items = (data.items || []).filter(i => i.ChargeId === id), rx = (data.rx || []).find(x => x.ChargeId === id);
            tr.querySelector('.rx-badge')?.remove();
            if (!items.length && !(rx && rx.Advice)) return;
            const open = items.filter(i => ['ACTIVE', 'ORDERED', 'IN_PROCESS', 'REQUESTED'].includes(i.Status)).length;
            const cell = tr.children[1];
            cell.insertAdjacentHTML('beforeend', `<div class="rx-badge mt-1"><button type="button" class="btn btn-sm rx-chip rx-open" data-charge="${id}" data-view="1" title="View prescription">
                <i class="bi bi-prescription2 me-1"></i>${items.length} item${items.length === 1 ? '' : 's'}${open ? ` · ${open} open` : ''}${rx && rx.Advice ? ' · advice' : ''}</button>
                ${items.slice(0, 6).map(i => `<span class="rx-k" style="--k:${KIND[i.Kind][2]}" title="${E(KIND[i.Kind][0])}: ${E(i.Summary || '')}"><i class="bi ${KIND[i.Kind][1]}"></i></span>`).join('')}</div>`);
            tr.querySelector('.rx-view-li')?.classList.remove('d-none');
        });
    }
    document.addEventListener('ipd:charges-rendered', decorate);

    // ── the dialog ──
    document.addEventListener('click', async e => {
        const b = e.target.closest('.rx-open'); if (!b) return;
        e.preventDefault();
        await openRx(Number(b.dataset.charge), !!b.dataset.view);
    });

    async function openRx(chargeId, viewOnly) {
        try {
            if (!clin) clin = await Ipd.get(`${base}Data?id=${C.id}`);
            await loadData();
        } catch (er) { Ipd.error(er.message); return; }
        const rx = (data.rx || []).find(x => x.ChargeId === chargeId), v = (data.visits || []).find(x => x.ChargeId === chargeId);
        if (!v) { Ipd.error('The visit was not found.'); return; }
        visit = { chargeId, rx, doctorId: v.DoctorId, doctorName: v.DoctorName, title: v.ItemName, at: Ipd.dt(v.ChargeAt), posted: v.Status === 'POSTED' };
        lines = []; pick = null; picks = [];
        const canWrite = !viewOnly && visit.posted && window.IpdRx.canPrescribe() && st().ClinicalOpen;
        const kinds = Object.keys(KIND).filter(kindAllowed);
        if (!kinds.includes(kind)) kind = kinds[0] || 'MED';
        const head = `<div class="rx-head"><div><i class="bi bi-person-badge me-1"></i><b>${E(visit.doctorName || '')}</b> · ${E(visit.title || '')}<div class="small text-muted">${E(visit.at)}</div></div>
            <div class="small text-end">${st().KnownAllergies ? `<span class="text-danger"><i class="bi bi-exclamation-octagon me-1"></i>Allergies: ${E(st().KnownAllergies)}</span>` : '<span class="text-muted">No allergies recorded</span>'}</div></div>`;
        const body = head + (canWrite ? `<div class="row g-3">
            <div class="col-12 col-lg-7">
                <div class="rx-kinds mb-2">${kinds.map(k => `<button type="button" class="rx-kind ${k === kind ? 'on' : ''}" data-k="${k}" style="--k:${KIND[k][2]}"><i class="bi ${KIND[k][1]}"></i>${KIND[k][0]}</button>`).join('')}</div>
                <div class="rx-form" id="rxForm"></div>
                ${whoBlock()}
            </div>
            <div class="col-12 col-lg-5">
                <div class="rx-side">
                    <div class="fw-semibold small text-uppercase text-muted mb-1">To send <span class="badge text-bg-primary" id="rxCount">0</span></div>
                    <div id="rxLines" class="rx-lines"></div>
                    <label class="form-label small fw-semibold mt-2 mb-1" for="rxAdvice">Advice / notes of the visit</label>
                    <textarea id="rxAdvice" class="form-control form-control-sm" rows="3" maxlength="2000" placeholder="e.g. continue same treatment, review tomorrow, ambulate">${E(rx ? rx.Advice || '' : '')}</textarea>
                </div>
            </div></div>` : (rx && rx.Advice ? `<div class="rx-advice"><b>Advice:</b> ${E(rx.Advice)}</div>` : ''))
            + `<div class="mt-3"><div class="fw-semibold small text-uppercase text-muted mb-1">Prescribed at this visit</div><div id="rxDone"></div></div>`;
        U.modal('rxModal', '<i class="bi bi-prescription2 me-1 text-primary"></i>' + (canWrite ? 'Prescribe' : 'Prescription'), body,
            canWrite ? '<button type="button" class="btn btn-primary" id="rxSend"><i class="bi bi-send me-1"></i>Save &amp; send</button>' : '', 'modal-xl');
        renderDone();
        if (!canWrite) return;
        renderForm(); renderLines();
        $('rxModal').querySelectorAll('.rx-kind').forEach(btn => btn.addEventListener('click', () => {
            kind = btn.dataset.k; $('rxModal').querySelectorAll('.rx-kind').forEach(x => x.classList.toggle('on', x === btn)); renderForm();
        }));
        $('rxSend').addEventListener('click', send);
    }

    // who gave the order: the visit's doctor; a login that is not that doctor writes it as a verbal / telephone order (read back, countersigned)
    const isVisitDoctor = () => st().MyDoctorId && st().MyDoctorId === visit.doctorId;
    function whoBlock() {
        if (isVisitDoctor() || !can.order) return '';
        return `<div class="clin-verbal mt-2"><div class="small mb-1"><i class="bi bi-telephone me-1"></i>Orders are written for <b>${E(visit.doctorName || 'the visiting doctor')}</b>${st().MyDoctorId ? ' (you are another doctor)' : ''}: a <b>verbal / telephone order</b>, countersigned by the doctor within ${E(st().CountersignHours || 24)} hours.</div>
            <div class="row g-2 align-items-end">${U.field('rxSrc', 'Given', U.sel('rxSrc', [['VERBAL', 'In person (verbal)'], ['TELEPHONE', 'By telephone']]), 'col-6 col-md-4')}
            <div class="col-6 col-md-8"><div class="form-check"><input class="form-check-input" type="checkbox" id="rxRead" /><label class="form-check-label small" for="rxRead">Read back to the doctor and confirmed</label></div></div></div></div>`;
    }
    const who = () => isVisitDoctor() ? { doctorId: visit.doctorId } : { doctorId: visit.doctorId, source: U.v('rxSrc') || 'VERBAL', readBack: U.chk('rxRead') };

    function renderForm() {
        pick = null; picks = [];
        const f = $('rxForm'), add = `<div class="col-12 text-end"><button type="button" class="btn btn-sm btn-outline-primary" id="rxAdd"><i class="bi bi-plus-lg me-1"></i>Add to prescription</button></div>`;
        if (kind === 'MED') {
            const fr = (clin.frequencies || []).map(x => [x.FrequencyCode, x.FrequencyName]);
            f.innerHTML = `<div class="row g-2">
                <div class="col-12 position-relative"><label class="form-label small fw-semibold mb-1" for="rxDrug">Medicine <span class="text-danger">*</span></label>
                    <input id="rxDrug" class="form-control form-control-sm" placeholder="Type to search the pharmacy item list, or type the name" autocomplete="off" />
                    <div id="rxDrugSug" class="sug-list list-group" style="display:none"></div><div id="rxAlerts"></div></div>
                ${U.field('rxDose', 'Dose', U.text('rxDose', '', 'placeholder="e.g. 500 mg, 1 tab"'), 'col-6 col-md-3', true)}
                ${U.field('rxRoute', 'Route', U.sel('rxRoute', ROUTES, 'PO'), 'col-6 col-md-3', true)}
                ${U.field('rxFreq', 'Frequency', U.sel('rxFreq', fr, 'BD'), 'col-6 col-md-3', true)}
                ${U.field('rxDays', 'Days', U.num('rxDays', 1, 90, 1, 5), 'col-6 col-md-3')}
                ${U.field('rxStart', 'Start', U.when('rxStart'), 'col-6 col-md-4', true)}
                ${U.field('rxPri', 'Priority', U.sel('rxPri', PRI, 'ROUTINE'), 'col-6 col-md-3')}
                ${U.field('rxNote', 'Instructions', U.text('rxNote', '', 'placeholder="e.g. after food" maxlength="1000"'), 'col-12 col-md-5')}
                <div class="col-12 small text-muted"><i class="bi bi-info-circle me-1"></i>The medicine goes on the nurses' eMAR; the indent to the pharmacy is raised from the Medicines tab.</div>
                ${add}</div>`;
            suggest('rxDrug', 'rxDrugSug', async q => (await Ipd.get(`${C.phBase}IndentItems?id=${C.id}&q=${encodeURIComponent(q)}`)).items || [],
                x => `${E(x.ItemName)}${x.IsHighAlert ? ' <span class="badge text-bg-danger">high alert</span>' : ''} <span class="small text-muted">· stock ${Number(x.Stock || 0)} ${E(x.SaleUom || '')}</span>`,
                x => { pick = x; $('rxDrug').value = x.ItemName; medAlerts(x.ItemId, null); },
                () => { pick = null; $('rxAlerts').innerHTML = ''; });
            $('rxDrug').addEventListener('change', () => { if (!pick && U.v('rxDrug')) medAlerts(null, U.v('rxDrug')); });
        } else if (kind === 'LAB' || kind === 'RAD') {
            f.innerHTML = `<div class="row g-2">
                <div class="col-12 position-relative"><label class="form-label small fw-semibold mb-1" for="rxTest">${kind === 'LAB' ? 'Tests / profiles' : 'Imaging'} <span class="text-danger">*</span></label>
                    <input id="rxTest" class="form-control form-control-sm" placeholder="Type the test name or code" autocomplete="off" />
                    <div id="rxTestSug" class="sug-list list-group" style="display:none"></div><div id="rxPicks" class="d-flex flex-wrap gap-1 mt-2"></div></div>
                <div class="col-6 col-md-4"><div class="form-check mt-2"><input class="form-check-input" type="checkbox" id="rxUrgent" /><label class="form-check-label small" for="rxUrgent">Urgent</label></div></div>
                ${U.field('rxNote', 'Remarks', U.text('rxNote', '', 'maxlength="300" placeholder="e.g. fasting sample, clinical details"'), 'col-12 col-md-8')}
                <div class="col-12 small text-muted">Charged to the IP bill at the IPD LAB rate when sent; the LAB gets the sample request.</div>${add}</div>`;
            const k = kind;
            suggest('rxTest', 'rxTestSug', async q => {
                if (!labItems[k]) { const d = await Ipd.get(`${L.base}LabItems?id=${C.id}&kind=${k}`); labItems[k] = d.items || []; }
                const v = q.toLowerCase();
                return labItems[k].filter(x => (x.Name || '').toLowerCase().includes(v) || (x.Code || '').toLowerCase().includes(v)).slice(0, 25);
            }, x => `<span class="badge text-bg-light border me-1">${E(x.ItemType)}</span>${E(x.Name)} <span class="small text-muted">${E(x.Code || '')}</span><span class="float-end">${Ipd.money(x.Rate)}</span>`,
            x => { if (!picks.some(p => p.ItemType === x.ItemType && p.ItemId === x.ItemId)) picks.push(x); $('rxTest').value = ''; drawPicks(); }, () => { });
        } else if (kind === 'SERVICE') {
            f.innerHTML = `<div class="row g-2">
                <div class="col-12 position-relative"><label class="form-label small fw-semibold mb-1" for="rxSvc">Procedure / service <span class="text-danger">*</span></label>
                    <input id="rxSvc" class="form-control form-control-sm" placeholder="Type to search Hospital Services and Procedures" autocomplete="off" />
                    <div id="rxSvcSug" class="sug-list list-group" style="display:none"></div><div class="small text-muted mt-1">Charged to the bill when the nurse marks it done.</div></div>
                ${U.field('rxQty', 'Quantity', U.num('rxQty', 1, 100, 1, 1), 'col-6 col-md-3', true)}
                ${U.field('rxPri', 'Priority', U.sel('rxPri', PRI, 'ROUTINE'), 'col-6 col-md-3')}
                ${U.field('rxNote', 'Instructions', U.text('rxNote', '', 'maxlength="1000"'), 'col-12 col-md-6')}${add}</div>`;
            suggest('rxSvc', 'rxSvcSug', async q => await Ipd.get(`${base}Services?q=${encodeURIComponent(q)}`) || [],
                x => `${E(x.Name)} <span class="small text-muted">· ${x.Kind === 'PROCEDURE' ? 'procedure' : 'service'}${x.Code ? ' · ' + E(x.Code) : ''}</span>`, x => { pick = x; $('rxSvc').value = x.Name; }, () => { pick = null; });
        } else if (kind === 'DIET') {
            f.innerHTML = `<div class="row g-2">${U.field('rxDiet', 'Diet', U.sel('rxDiet', DIETS, '', '-- choose --'), 'col-12 col-md-6', true)}
                ${U.field('rxNote', 'Details', U.text('rxNote', '', 'placeholder="e.g. 1800 kcal, fluid restriction 1.5 l/day" maxlength="1000"'), 'col-12 col-md-6')}
                <div class="col-12 small text-muted">A new diet order replaces the running one.</div>${add}</div>`;
        } else if (kind === 'NURSING') {
            f.innerHTML = `<div class="row g-2">${U.field('rxNote', 'Instruction', U.area('rxNote', '', 3, 1000), 'col-12', true)}
                ${U.field('rxPri', 'Priority', U.sel('rxPri', PRI, 'ROUTINE'), 'col-6 col-md-3')}${add}</div>`;
        } else if (kind === 'CONSULT') {
            f.innerHTML = `<div class="row g-2">${U.field('rxCxDoc', 'Ask the opinion of', U.sel('rxCxDoc', (clin.doctors || []).filter(d => d.DoctorId !== visit.doctorId).map(d => [d.DoctorId, d.FullName]), '', '-- choose the doctor --'), 'col-12 col-md-7', true)}
                ${U.field('rxCxUrg', 'Urgency', U.sel('rxCxUrg', [['ROUTINE', 'Routine'], ['URGENT', 'Urgent']]), 'col-12 col-md-5')}
                ${U.field('rxNote', 'Reason / question', U.area('rxNote', '', 3, 1000), 'col-12', true)}${add}</div>`;
        } else {
            const wards = (data.wards || []).map(w => [w.Id, `${w.Name}${w.WardType ? ' · ' + w.WardType : ''} · ${w.FreeBeds} free`]);
            f.innerHTML = `<div class="row g-2">${U.field('rxWard', 'Move to ward', U.sel('rxWard', wards, '', '-- any ward --'), 'col-12 col-md-7')}
                ${U.field('rxCat', 'Bed category', U.sel('rxCat', (data.bedCategories || []).map(c => [c.Id, c.Name]), '', '-- any --'), 'col-12 col-md-5')}
                ${U.field('rxTrUrg', 'Urgency', U.sel('rxTrUrg', [['ROUTINE', 'Routine'], ['URGENT', 'Urgent']]), 'col-6 col-md-4')}
                ${U.field('rxNote', 'Reason', U.text('rxNote', '', 'maxlength="500" placeholder="e.g. needs ICU monitoring, isolation, step-down to ward"'), 'col-12 col-md-8', true)}
                <div class="col-12 small text-muted">The ward staff see the request on the Bed &amp; Transfers tab and move the patient with Transfer Bed; it is marked done then.</div>${add}</div>`;
        }
        $('rxAdd').addEventListener('click', addLine);
    }
    function drawPicks() {
        $('rxPicks').innerHTML = picks.map((x, i) => `<span class="rx-pick">${E(x.Name)} <small>${Ipd.money(x.Rate)}</small><button type="button" data-i="${i}" title="Remove">&times;</button></span>`).join('');
        $('rxPicks').querySelectorAll('button').forEach(b => b.addEventListener('click', () => { picks.splice(Number(b.dataset.i), 1); drawPicks(); }));
    }

    // ── a line from the form ──
    function addLine() {
        const note = U.v('rxNote') || null;
        let l = null;
        if (kind === 'MED') {
            const drug = pick ? pick.ItemName : U.v('rxDrug');
            if (!drug) return Ipd.error('Choose the medicine (or type its name).');
            if (!U.v('rxDose')) return Ipd.error('Enter the dose.');
            if ($('rxAlgWhy') && !U.v('rxAlgWhy')) return Ipd.error('Enter the reason to order it despite the allergy.');
            if ($('rxIntWhy') && !U.v('rxIntWhy')) return Ipd.error('Enter the reason to order it despite the interaction / duplicate.');
            const fq = $('rxFreq').options[$('rxFreq').selectedIndex]?.text || U.v('rxFreq');
            l = { kind, summary: `${drug} ${U.v('rxDose')} · ${U.v('rxRoute')} · ${fq}${U.n('rxDays') ? ' · ' + U.n('rxDays') + ' days' : ''}`,
                  body: { orderType: 'MED', priority: U.v('rxPri'), details: note, itemId: pick ? pick.ItemId : null, drugName: pick ? null : drug, dose: U.v('rxDose'), route: U.v('rxRoute'),
                          frequencyCode: U.v('rxFreq'), startAt: U.v('rxStart') || null, durationDays: U.n('rxDays'), allergyOverride: U.v('rxAlgWhy') || null, interactionOverride: U.v('rxIntWhy') || null, fromVisitRx: true } };
        } else if (kind === 'LAB' || kind === 'RAD') {
            if (!picks.length) return Ipd.error('Choose at least one test.');
            const urgent = U.chk('rxUrgent');
            l = { kind, summary: picks.map(x => x.Name).join(', ') + (urgent ? ' (urgent)' : ''), amount: picks.reduce((s, x) => s + Number(x.Rate || 0), 0),
                  body: { items: picks.map(x => ({ itemType: x.ItemType, itemId: x.ItemId, isUrgent: urgent })), doctorId: visit.doctorId, remarks: note } };
        } else if (kind === 'SERVICE') {
            if (!pick) return Ipd.error('Choose the procedure / service from the list.');
            l = { kind, summary: `${pick.Name} × ${U.n('rxQty') || 1}`, body: { orderType: 'SERVICE', priority: U.v('rxPri'), details: note, serviceKind: pick.Kind, refId: pick.RefId, qty: U.n('rxQty') || 1 } };
        } else if (kind === 'DIET') {
            if (!U.v('rxDiet')) return Ipd.error('Choose the diet.');
            l = { kind, summary: U.v('rxDiet') + (note ? ' · ' + note : ''), body: { orderType: 'DIET', dietType: U.v('rxDiet'), details: note } };
        } else if (kind === 'NURSING') {
            if (!note) return Ipd.error('Write the instruction.');
            l = { kind, summary: note, body: { orderType: 'NURSING', priority: U.v('rxPri'), details: note } };
        } else if (kind === 'CONSULT') {
            if (!U.n('rxCxDoc')) return Ipd.error('Choose the doctor.');
            if (!note) return Ipd.error('Enter the reason / question.');
            l = { kind, summary: `${$('rxCxDoc').options[$('rxCxDoc').selectedIndex].text}: ${note}`, body: { toDoctorId: U.n('rxCxDoc'), urgency: U.v('rxCxUrg'), reason: note } };
        } else {
            if (!U.n('rxWard') && !U.n('rxCat')) return Ipd.error('Choose the ward or the bed category.');
            if (!note) return Ipd.error('Enter the reason for the transfer.');
            if (lines.some(x => x.kind === 'TRANSFER')) return Ipd.error('One transfer request at a time.');
            const to = [U.n('rxWard') ? $('rxWard').options[$('rxWard').selectedIndex].text.split(' · ')[0] : '', U.n('rxCat') ? $('rxCat').options[$('rxCat').selectedIndex].text : ''].filter(Boolean).join(' · ');
            l = { kind, summary: `To ${to}${U.v('rxTrUrg') === 'URGENT' ? ' (urgent)' : ''}: ${note}`,
                  body: { doctorId: visit.doctorId, toWardId: U.n('rxWard'), toBedCategoryId: U.n('rxCat'), urgency: U.v('rxTrUrg'), reason: note } };
        }
        lines.push(l); renderLines(); renderForm();
    }
    function renderLines() {
        $('rxCount').textContent = lines.length;
        $('rxLines').innerHTML = lines.length ? lines.map((l, i) => `<div class="rx-line ${l.error ? 'err' : ''}" style="--k:${KIND[l.kind][2]}">
            <i class="bi ${KIND[l.kind][1]}"></i><div class="flex-grow-1"><div class="small text-muted">${KIND[l.kind][0]}${l.amount ? ' · ' + Ipd.money(l.amount) : ''}</div><div>${E(l.summary)}</div>
            ${l.error ? `<div class="small text-danger"><i class="bi bi-exclamation-circle me-1"></i>${E(l.error)}</div>` : ''}</div>
            <button type="button" class="btn btn-sm btn-link text-danger p-0" data-rm="${i}" title="Remove"><i class="bi bi-x-lg"></i></button></div>`).join('')
            : '<div class="small text-muted py-2">Add medicines, tests, instructions… from the left; they are sent together.</div>';
        $('rxLines').querySelectorAll('[data-rm]').forEach(b => b.addEventListener('click', () => { lines.splice(Number(b.dataset.rm), 1); renderLines(); }));
    }
    function renderDone() {
        const items = (data.items || []).filter(i => i.ChargeId === visit.chargeId);
        $('rxDone').innerHTML = items.length ? `<div class="table-responsive"><table class="table table-sm align-middle mb-0"><tbody>${items.map(i => {
            const s = STATUS[i.Status] || [String(i.Status || '').toLowerCase(), 'text-bg-light border'];
            return `<tr><td style="width:34px"><span class="rx-k" style="--k:${KIND[i.Kind][2]}"><i class="bi ${KIND[i.Kind][1]}"></i></span></td>
                <td><div class="small text-muted">${KIND[i.Kind][0]}</div>${E(i.Summary || '')}</td>
                <td class="small"><span class="badge ${s[1]}">${E(s[0])}</span>${i.StatusNote ? `<div class="text-muted">${E(i.StatusNote)}</div>` : ''}</td>
                <td class="small text-muted text-nowrap">${Ipd.dt(i.CreatedAt)}<div>${E(i.CreatedByName || '')}</div></td></tr>`;
        }).join('')}</tbody></table></div>
            <div class="small text-muted mt-1">Follow them on their tabs: medicines and orders on Clinical / Medicines, tests on LAB / Radiology, transfers on Bed &amp; Transfers.</div>`
            : '<div class="small text-muted">Nothing yet.</div>';
    }

    // ── Save & send: each line through its own flow, then linked to the visit ──
    async function make(l) {
        if (['MED', 'SERVICE', 'DIET', 'NURSING'].includes(l.kind)) {
            const r = await Ipd.post(`${base}SaveOrder?id=${C.id}`, Object.assign({}, l.body, who()));
            if (!r.success) throw new Error(r.error);
            return r.data.OrderId;
        }
        if (l.kind === 'LAB' || l.kind === 'RAD') {
            const r = await Ipd.post(`${L.base}Order?id=${C.id}`, l.body);
            if (!r.success) throw new Error(r.error);
            return r.data.LabOrderId;
        }
        if (l.kind === 'CONSULT') {
            const r = await Ipd.post(`${base}CrossConsult?id=${C.id}`, l.body);
            if (!r.success) throw new Error(r.error);
            return r.data.ConsultId;
        }
        const r = await Ipd.post(`${base}TransferRequest?id=${C.id}`, l.body);
        if (!r.success) throw new Error(r.error);
        return r.data.ReqId;
    }
    async function send() {
        const advice = U.v('rxAdvice'), adviceChanged = advice !== ((visit.rx && visit.rx.Advice) || '');
        if (!lines.length && !adviceChanged) return Ipd.error('Add something to the prescription (or write the advice).');
        if (lines.some(l => ['MED', 'SERVICE', 'DIET', 'NURSING'].includes(l.kind)) && !isVisitDoctor() && !U.chk('rxRead'))
            return Ipd.error('Read the orders back to the doctor and tick "Read back and confirmed".');
        const btn = $('rxSend'); btn.disabled = true;
        let ok = 0, lab = false, urgent = false;
        const saved = []; let alerted = '';
        try {
            for (const l of [...lines]) {
                try {
                    const refId = await make(l);
                    const k = await Ipd.post(`${base}VisitRxLink?id=${C.id}`, { chargeId: visit.chargeId, kind: l.kind, refId, summary: l.summary });
                    if (!k.success) throw new Error('Saved, but not linked to the visit: ' + k.error);
                    lines.splice(lines.indexOf(l), 1); ok++; saved.push(k.data.RxItemId);
                    const b = l.body || {};
                    if (['URGENT', 'STAT'].includes(b.priority) || b.urgency === 'URGENT' || (b.items || []).some(x => x.isUrgent)) urgent = true;
                    if (l.kind === 'LAB' || l.kind === 'RAD') lab = true;
                } catch (er) { l.error = er.message; }
            }
            if (adviceChanged) {
                const a = await Ipd.post(`${base}VisitRxAdvice?id=${C.id}`, { chargeId: visit.chargeId, advice });
                if (!a.success) Ipd.error(a.error); else if (visit.rx) visit.rx.Advice = advice; else visit.rx = { Advice: advice };
            }
            // the Nursing Station of the patient's ward is told (its screen + bell / push to the Nursing Station users)
            if (saved.length || adviceChanged) {
                const n = await Ipd.post(`${base}VisitRxNotify?id=${C.id}`, { chargeId: visit.chargeId, itemIds: saved, adviceChanged, urgent }).catch(er => ({ success: false, error: er.message }));
                if (n.success) alerted = ` · ${n.data.station || n.data.ward || 'the ward'} alerted${n.data.notified ? ` (${n.data.notified} notified)` : ''}`;
                else Ipd.error('The prescription is saved, but the ward was not alerted: ' + (n.error || ''));
            }
        } finally { btn.disabled = false; }
        await loadData().catch(() => { });
        renderLines(); renderDone();
        if (ok || adviceChanged) Ipd.toast((lines.length ? `${ok} sent; ${lines.length} need attention` : 'Prescription saved') + alerted);
        if (lab) window.IpdBillRefresh?.();
        document.dispatchEvent(new CustomEvent('ipd:rx-changed'));
        decorate();
        if (!lines.length) U.hide('rxModal');
    }

    // allergy / interaction / duplicate alerts of a medicine (SQLScripts/2572); the reason is asked where the save needs one
    async function medAlerts(itemId, drugName) {
        const box = $('rxAlerts'); if (!box || !C.gapsBase) return;
        box.innerHTML = '';
        try {
            const q = new URLSearchParams({ id: C.id }); if (itemId) q.set('itemId', itemId); if (drugName) q.set('drugName', drugName);
            const r = await Ipd.get(`${C.gapsBase}MedCheck?${q}`);
            const al = r.alerts || [];   // no "record the allergy status first" here (SQLScripts/2628): only a known allergy / interaction / duplicate
            let h = '';
            al.forEach(x => { h += `<div class="alert ${x.Severity === 'MAJOR' ? 'alert-danger' : 'alert-warning'} py-1 px-2 small mt-2 mb-1"><i class="bi bi-shield-exclamation me-1"></i>${E(x.Message)}</div>`; });
            if (al.some(x => x.NeedsReason === 'ALLERGY')) h += U.field('rxAlgWhy', 'Reason to order despite the allergy', U.text('rxAlgWhy', '', 'maxlength="300"'), 'col-12', true);
            if (al.some(x => x.NeedsReason === 'INTERACTION')) h += U.field('rxIntWhy', 'Reason to order despite the interaction / duplicate', U.text('rxIntWhy', '', 'maxlength="300"'), 'col-12', true);
            box.innerHTML = h;
        } catch { /* the save checks again */ }
    }

    /** search-as-you-type list under an input */
    function suggest(inputId, boxId, fetcher, label, onPick, onClear) {
        const inp = $(inputId), box = $(boxId); let t, items = [], idx = 0;
        const draw = () => { box.innerHTML = items.map((x, i) => `<button type="button" class="list-group-item list-group-item-action sug py-2 px-3 ${i === idx ? 'active' : ''}" data-i="${i}">${label(x)}</button>`).join(''); box.style.display = items.length ? 'block' : 'none'; };
        inp.addEventListener('input', () => {
            onClear(); clearTimeout(t); const q = inp.value.trim();
            if (q.length < 2) { box.style.display = 'none'; return; }
            t = setTimeout(async () => { try { items = await fetcher(q); } catch { items = []; } idx = 0; draw(); }, 250);
        });
        inp.addEventListener('keydown', e => {
            if (box.style.display !== 'block') return;
            if (e.key === 'ArrowDown' || e.key === 'ArrowUp') { e.preventDefault(); idx = (idx + (e.key === 'ArrowDown' ? 1 : -1) + items.length) % items.length; draw(); }
            else if (e.key === 'Enter') { e.preventDefault(); onPick(items[idx]); box.style.display = 'none'; }
            else if (e.key === 'Escape') box.style.display = 'none';
        });
        box.addEventListener('mousedown', e => e.preventDefault());
        box.addEventListener('click', e => { const b = e.target.closest('[data-i]'); if (b) { onPick(items[Number(b.dataset.i)]); box.style.display = 'none'; } });
    }

    // ── Bed & Transfers tab: transfer requests ──
    async function transfers() {
        const box = document.getElementById('trReqs'); if (!box) return;
        let rows;
        try { rows = await Ipd.get(`${base}TransferRequests?id=${C.id}`) || []; } catch (er) { box.innerHTML = `<div class="text-danger small p-3">${E(er.message)}</div>`; return; }
        const sec = box.closest('.reg-section');
        if (sec) sec.classList.toggle('d-none', !rows.length);
        box.innerHTML = rows.map(r => {
            const open = r.Status === 'REQUESTED', s = STATUS[r.Status] || ['', ''];
            return `<div class="tr-req ${open ? 'open' : ''} ${r.Urgency === 'URGENT' && open ? 'urgent' : ''}">
                <div class="flex-grow-1"><div><b>To ${E([r.ToWardName, r.ToBedCategoryName].filter(Boolean).join(' · ') || 'another bed')}</b>
                    ${r.Urgency === 'URGENT' ? '<span class="badge text-bg-danger ms-1">urgent</span>' : ''} <span class="badge ${s[1]} ms-1">${E(s[0])}</span></div>
                    <div class="small">${E(r.Reason)}</div>
                    <div class="small text-muted">Asked by Dr ${E(r.DoctorName || '')} · ${Ipd.dt(r.RequestedAt)} (${E(r.RequestedByName || '')})${r.VisitChargeId ? ' · from a doctor\'s visit' : ''}
                    ${r.Status === 'DONE' ? ` · moved ${Ipd.dt(r.DoneAt)} to ${E(r.DoneWardName || '')} ${E(r.DoneBedNumber || '')}` : ''}${r.Status === 'CANCELLED' ? ` · cancelled: ${E(r.CancelReason || '')} (${E(r.CancelledByName || '')})` : ''}</div></div>
                ${open ? `<div class="d-flex gap-1 align-items-start">${document.querySelector('.btn-transfer') ? '<button type="button" class="btn btn-sm btn-warning tr-go"><i class="bi bi-arrow-left-right me-1"></i>Transfer now</button>' : ''}
                    ${can.order ? `<button type="button" class="btn btn-sm btn-light border text-danger tr-cancel" data-id="${r.ReqId}">Cancel</button>` : ''}</div>` : ''}</div>`;
        }).join('');
    }
    document.addEventListener('click', async e => {
        if (e.target.closest('.tr-go')) { document.querySelector('.btn-transfer')?.click(); return; }
        const c = e.target.closest('.tr-cancel'); if (!c) return;
        const reason = await Ipd.reason('Cancel this transfer request?', 'Reason'); if (!reason) return;
        const r = await Ipd.post(`${base}TransferRequest?id=${C.id}`, { reqId: Number(c.dataset.id), cancel: true, cancelReason: reason });
        if (!r.success) return Ipd.error(r.error);
        Ipd.toast('Transfer request cancelled'); transfers(); decorate();
    });
    document.addEventListener('ipd:rx-changed', transfers);
    Ipd.onShow('tab-bed', transfers);   // on first open of Bed & Transfers
})();
