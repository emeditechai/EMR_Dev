/* IPD > Insurance Desk > TPA case (SQLScripts/2693-2696). Config: window.TpaCasePage */
(function () {
    'use strict';
    const P = window.TpaCasePage, $ = id => document.getElementById(id), esc = v => Ipd.esc(v), money = v => Ipd.money(v), T = window.TpaDesk;
    const can = !!P.can, dis = can ? '' : 'disabled';
    const d10 = v => v ? String(v).substring(0, 10) : '';
    const card = (title, icon, body, extra) => `<div class="reg-section mb-3"><div class="reg-section-header d-flex justify-content-between align-items-center"><span><i class="bi ${icon} me-2"></i>${title}</span>${extra || ''}</div><div class="reg-section-body">${body}</div></div>`;
    const done = (at, by) => at ? `<span class="badge text-bg-success"><i class="bi bi-check2 me-1"></i>${Ipd.dt(at)}${by ? ' · ' + esc(by) : ''}</span>` : '<span class="badge text-bg-warning">pending</span>';
    let H = null, X = null, Y = null;

    async function load() {
        try {
            const [d, x] = await Promise.all([Ipd.get(P.base + 'CaseData?id=' + P.id), Ipd.get(P.base + 'ExtrasData?id=' + P.id).catch(() => null)]);
            Y = await Ipd.get(P.base + 'MoreData?id=' + P.id).catch(() => null);
            X = x || { options: {}, nonPayable: [], heads: [], implants: [], room: null };
            H = d.head; if (!H) { $('caseBody').innerHTML = '<div class="text-danger small">The admission was not found.</div>'; return; }
            render(d);
        } catch (e) { $('caseBody').innerHTML = `<div class="text-danger small">${esc(e.message)}</div>`; }
    }

    function render(d) {
        const h = H;
        $('hName').textContent = `· ${h.PatientName} (${h.IpNo})`;
        $('hSub').innerHTML = `${esc(h.WardName || '')}${h.BedNumber ? ' / ' + esc(h.BedNumber) : ''} · ${esc(h.DoctorName || '')} · admitted ${Ipd.dt(h.AdmissionAt)} (${esc((h.AdmissionType || '').toLowerCase())})
            · <b>${esc(h.PayerName || 'no insurer')}</b>${h.PolicyNo ? ' · policy ' + esc(h.PolicyNo) : ''}${h.MemberId ? ' · member ' + esc(h.MemberId) : ''}`;
        const used = h.Approved > 0 ? Math.round(h.BillSoFar * 100 / h.Approved) : null;
        const lim = used == null ? '' : used >= 100 ? 'bg-danger' : used >= h.WarnPercent ? 'bg-warning' : 'bg-success';
        const open = h.IsOpen && h.AdmissionStatus !== 'CANCELLED';
        const isIns = h.PayerType === 'INSURANCE';

        const top = `<div class="reg-section mb-3"><div class="reg-section-body">
            <div class="d-flex flex-wrap gap-3 align-items-center justify-content-between">
              <div>${T.chip(h.Status)} <span class="small ms-2">${T.clock(h)}</span>${h.OwnerName ? `<span class="small text-muted ms-2">· desk: ${esc(h.OwnerName)}</span>` : ''}</div>
              <div class="d-flex gap-2">${can && open ? `<button class="btn btn-sm btn-light border" id="takeCase"><i class="bi bi-person-check me-1"></i>Take the case</button>` : ''}
                ${can && open && isIns && !h.BillNo ? `<button class="btn btn-sm btn-outline-danger" id="toCash"><i class="bi bi-cash me-1"></i>Convert to cash</button>` : ''}</div>
            </div>
            <div class="mt-3">${T.stepBar(h.Step, false)}</div>
            ${h.Approved > 0 ? `<div class="row g-2 mt-2 small">
                <div class="col-auto">Approved <b>${money(h.Approved)}</b></div><div class="col-auto">Bill so far <b>${money(h.BillSoFar)}</b></div>
                <div class="col-auto">Balance <b class="${used >= 100 ? 'text-danger' : ''}">${money(h.Approved - h.BillSoFar)}</b></div>
                <div class="col"><div class="progress" style="height:10px" title="${used} % of the approval used (warning at ${h.WarnPercent} %)"><div class="progress-bar ${lim}" style="width:${Math.min(used, 100)}%"></div></div></div>
                ${used >= h.WarnPercent ? `<div class="col-12 ${used >= 100 ? 'text-danger' : 'text-warning'} fw-semibold"><i class="bi bi-exclamation-triangle me-1"></i>${used >= 100 ? 'The bill is over the approved amount' : `The bill is at ${used} % of the approval`}: ask for an enhancement on the Insurance tab, or tell the patient their share (record the counselling below).</div>` : ''}
              </div>` : `<div class="small text-muted mt-2">Bill so far ${money(h.BillSoFar)} · nothing approved yet.</div>`}
            ${h.ConvertedToCashAt ? `<div class="alert alert-secondary small mt-3 mb-0">Converted to cash on ${Ipd.dt(h.ConvertedToCashAt)}: ${esc(h.ConvertReason || '')}</div>` : ''}
            ${h.Gaps && h.PreAuthChecks && ['INTIMATION_PENDING', 'ELIGIBILITY_PENDING', 'PREAUTH_PENDING', 'PREAUTH_DRAFT'].includes(h.Status) ? `<div class="alert alert-warning small mt-3 mb-0"><i class="bi bi-info-circle me-1"></i>Before the pre-auth request: ${esc(h.Gaps.replace(/; $/, ''))}.</div>` : ''}
          </div></div>`;

        const intim = card('1. TPA intimation', 'bi-megaphone', `<div class="row g-2 align-items-end">
            <div class="col-md-3"><label class="form-label small fw-semibold">When told</label><input id="inAt" type="datetime-local" class="form-control form-control-sm" value="${h.IntimatedAt ? Ipd.local(h.IntimatedAt) : Ipd.local()}" max="${Ipd.local()}" ${dis}></div>
            <div class="col-md-3"><label class="form-label small fw-semibold">How</label><select id="inMode" class="form-select form-select-sm" ${dis}>${[['PORTAL', 'TPA / insurer portal'], ['EMAIL', 'E-mail'], ['PHONE', 'Phone / toll-free'], ['OTHER', 'Other']].map(m => `<option value="${m[0]}" ${h.IntimationMode === m[0] ? 'selected' : ''}>${m[1]}</option>`).join('')}</select></div>
            <div class="col-md-3"><label class="form-label small fw-semibold">TPA reference</label><input id="inRef" class="form-control form-control-sm" maxlength="60" value="${esc(h.IntimationRef || '')}" ${dis}></div>
            <div class="col-md-3">${can ? '<button class="btn btn-sm btn-primary w-100" id="inSave">Save intimation</button>' : ''}</div>
            <div class="col-12 small text-muted">Within ${h.IntimationHours} h of admission${h.TollFreeNo ? ' · toll-free ' + esc(h.TollFreeNo) : ''}${h.PreAuthEmail ? ' · ' + esc(h.PreAuthEmail) : ''}${h.PortalUrl ? ` · <a href="${esc(h.PortalUrl)}" target="_blank" rel="noopener">portal</a>` : ''}</div></div>`, done(h.IntimatedAt));

        const elig = card('2. Policy / eligibility check', 'bi-card-checklist', `<div class="row g-2">
            <div class="col-md-2"><label class="form-label small fw-semibold">Policy from</label><input id="elFrom" type="date" class="form-control form-control-sm" value="${d10(h.PolicyFrom)}" ${dis}></div>
            <div class="col-md-2"><label class="form-label small fw-semibold">Policy to</label><input id="elTo" type="date" class="form-control form-control-sm" value="${d10(h.PolicyTo || h.PolicyValidTo)}" ${dis}></div>
            <div class="col-md-2"><label class="form-label small fw-semibold">Sum insured</label><input id="elSi" type="number" min="0" step="0.01" class="form-control form-control-sm" value="${h.SumInsured ?? ''}" ${dis}></div>
            <div class="col-md-2"><label class="form-label small fw-semibold">Balance</label><input id="elBal" type="number" min="0" step="0.01" class="form-control form-control-sm" value="${h.BalanceSumInsured ?? ''}" ${dis}></div>
            <div class="col-md-4"><label class="form-label small fw-semibold">Room eligibility</label><input id="elRoom" class="form-control form-control-sm" maxlength="100" placeholder="e.g. single room / 1 % of SI per day" value="${esc(h.RoomEligibility || '')}" ${dis}></div>
            <div class="col-md-9"><label class="form-label small fw-semibold">Cover notes</label><input id="elNotes" class="form-control form-control-sm" maxlength="500" placeholder="waiting periods, exclusions, sub-limits, maternity / newborn, co-pay" value="${esc(h.CoverNotes || '')}" ${dis}></div>
            <div class="col-md-3 align-self-end">${can ? '<button class="btn btn-sm btn-primary w-100" id="elSave">Save policy check</button>' : ''}</div></div>`, done(h.EligibilityAt, h.EligibilityByName));

        const consent = card('3. Consent and MLC', 'bi-pen', `<div class="d-flex flex-wrap gap-3 align-items-center small">
            <div>Patient / family consent to share medical records with the insurer / TPA: ${done(h.ConsentAt, h.ConsentByName)}</div>
            ${can && !h.ConsentAt ? '<button class="btn btn-sm btn-outline-primary" id="coSave">Consent taken</button>' : ''}
            ${h.IsMlc ? `<div>MLC case · MLC no.: ${h.MlcNo ? '<b>' + esc(h.MlcNo) + '</b>' : '<span class="text-danger fw-semibold">missing (enter it in the MLC record on the patient page)</span>'}</div>` : ''}</div>`);

        const codes = card('4. Diagnosis and procedure codes', 'bi-upc', `<div class="row g-2 align-items-end">
            <div class="col-md-3"><label class="form-label small fw-semibold">ICD-10</label><input id="cdIcd" class="form-control form-control-sm text-uppercase" maxlength="20" value="${esc(h.Icd10Code || '')}" ${dis}></div>
            <div class="col-md-3"><label class="form-label small fw-semibold">Procedure code</label><input id="cdProc" class="form-control form-control-sm text-uppercase" maxlength="30" value="${esc(h.ProcedureCode || '')}" ${dis}></div>
            <div class="col-md-3">${can ? '<button class="btn btn-sm btn-primary w-100" id="cdSave">Save codes</button>' : ''}</div></div>`);

        const flags = (d.flags || []);
        const vig = card('5. Vigilance and red flags', 'bi-shield-exclamation', `<div class="row g-2 align-items-end mb-2">
            <div class="col-md-4"><label class="form-label small fw-semibold">Investigation</label><select id="ivSt" class="form-select form-select-sm" ${dis}>
                <option value="" ${!h.InvestigationStatus ? 'selected' : ''}>None</option><option value="UNDER" ${h.InvestigationStatus === 'UNDER' ? 'selected' : ''}>Under investigation</option><option value="CLEARED" ${h.InvestigationStatus === 'CLEARED' ? 'selected' : ''}>Investigation cleared</option></select></div>
            <div class="col-md-3">${can ? '<button class="btn btn-sm btn-outline-primary w-100" id="ivSave">Save status</button>' : ''}</div>
            <div class="col-md-5 small text-muted">Record each investigator visit below (type "Investigator visit").</div></div>
            ${flags.length ? `<div class="small fw-semibold text-danger">Red flags (checked before the claim is sent${h.RedFlagCheck ? '; a reason is needed to send it' : ''}):</div><ul class="small mb-0">${flags.map(f => `<li>${esc(f.Label)}</li>`).join('')}</ul>` : '<div class="small text-success"><i class="bi bi-check2-circle me-1"></i>No red flags.</div>'}`);

        const claims = (d.claims || []);
        const cl = card('6. Claims', 'bi-file-earmark-medical', claims.length ? `<div class="table-responsive"><table class="table table-sm small mb-0"><thead><tr><th>Claim</th><th>Status</th><th class="text-end">Amount</th><th class="text-end">Outstanding</th><th>Submitted</th><th>Due</th></tr></thead><tbody>
            ${claims.map(c => {
                const due = c.Status === 'OPEN' && h.BillNo ? null : c.Status === 'QUERY' && c.LastQueryAt ? new Date(new Date(c.LastQueryAt).getTime() + h.QueryReplyDays * 864e5) : null;
                return `<tr><td>${esc(c.ClaimNo)}</td><td>${esc(c.Status)}</td><td class="text-end">${money(c.ClaimAmount)}</td><td class="text-end">${money(c.Outstanding)}</td>
                <td>${c.SubmittedAt ? Ipd.dt(c.SubmittedAt) + ' · ' + esc((c.SubmissionMode || '').toLowerCase()) + (c.SubmissionRef ? ' · ' + esc(c.SubmissionRef) : '') : '<span class="text-muted">not yet</span>'}</td>
                <td>${c.Status === 'OPEN' ? `send within ${h.ClaimSubmitDays} days of the bill` : due ? `<span class="${due < new Date() ? 'text-danger fw-semibold' : ''}">query reply by ${Ipd.dt(due)}</span>` : ''}</td></tr>`; }).join('')}
            </tbody></table></div><div class="small text-muted mt-1">Documents, submission (courier / docket no.), queries and settlements are on TPA Claims.</div>` : '<div class="small text-muted">The claim is made with the final bill.</div>');

        const add = can ? card('Add an entry', 'bi-journal-plus', `<div class="row g-2">
            <div class="col-md-3"><label class="form-label small fw-semibold">Type</label><select id="lgKind" class="form-select form-select-sm">
                <option value="NOTE">Note</option><option value="HANDOVER">Shift handover</option><option value="COUNSELLING">Financial counselling</option>
                <option value="INVESTIGATION">Investigator visit</option><option value="GRIEVANCE">Reconsideration / grievance</option>
                ${X.options.DoctorQuery ? '<option value="DOCTOR_QUERY">TPA query to the doctor</option><option value="DOCTOR_REPLY">Doctor\'s reply</option>' : ''}
                ${X.options.SentLog ? '<option value="SENT">Document / e-mail sent to the payer</option>' : ''}</select></div>
            <div class="col-md-3"><label class="form-label small fw-semibold">When</label><input id="lgAt" type="datetime-local" class="form-control form-control-sm" value="${Ipd.local()}" max="${Ipd.local()}"></div>
            <div class="col-md-6 d-none" id="lgExtraBox"><label class="form-label small fw-semibold" id="lgExtraLbl"></label><input id="lgExtra" class="form-control form-control-sm" maxlength="400"></div>
            <div class="col-12"><label class="form-label small fw-semibold">Details <span class="text-danger">*</span></label><textarea id="lgRem" class="form-control form-control-sm" rows="2" maxlength="1000"></textarea></div>
            <div class="col-md-3"><button class="btn btn-sm btn-primary w-100" id="lgSave">Add</button></div></div>`) : '';

        $('caseBody').innerHTML = top + `<div class="row g-3"><div class="col-lg-7">${intim}${elig}${consent}${codes}${vig}${cl}${extras()}${more()}${add}</div>
            <div class="col-lg-5">${card('Timeline', 'bi-clock-history', T.timeline(d.timeline))}</div></div>`;
        wire();
    }

    // ── 2697: optional parts (Hospital Settings > IPD > TPA switches) ───────────────────────────────────────────
    function extras() {
        const o = X.options || {}, h = H, out = [], info = [];
        if (o.DeathAt) info.push(`<div class="alert alert-dark small mb-2"><i class="bi bi-info-circle me-1"></i>Death in hospital on ${Ipd.dt(o.DeathAt)}: ask for the final authorisation at once; the body is not held for the TPA${o.BodyHandedAt ? ' (handed over ' + Ipd.dt(o.BodyHandedAt) + ')' : ''}.</div>`);
        if (o.ReadmitOfIpNo) info.push(`<div class="alert alert-info small mb-2">Re-admission of ${esc(o.ReadmitOfIpNo)}${o.ReadmitOfClaimNo ? ` · earlier claim ${esc(o.ReadmitOfClaimNo)} (${esc(o.ReadmitOfClaimStatus)})` : ''}: mention it to the payer.</div>`);
        out.push(info.join(''));
        if (o.Prints) out.push(card('Prints', 'bi-printer', [['PREAUTH', 'Pre-auth request (Part A)'], ['INTERIM', 'Interim bill'], ['CLAIM', 'Claim summary (Part B)'], ['ESTIMATE', "Patient's estimated share"]]
            .map(k => `<a class="btn btn-sm btn-outline-secondary me-2 mb-1" target="_blank" href="${esc((P.printUrls || {})[k[0]] || '#')}">${k[1]}</a>`).join('')));
        if (o.NonPayableCheck) {
            const np = X.nonPayable || [], tot = np.reduce((a, r) => a + r.Net, 0);
            out.push(card('Non-payable items on the bill', 'bi-slash-circle', np.length ? `<table class="table table-sm small mb-1"><tbody>${np.map(r => `<tr><td>${esc(r.ItemName)}</td><td class="text-muted">${esc(r.Keyword)}</td><td class="text-end">${money(r.Net)}</td></tr>`).join('')}</tbody></table>
                <div class="small">Total <b>${money(tot)}</b>: the patient pays these. Put the total in the non-payables of the patient share on the Insurance tab.</div>` : '<div class="small text-success">No non-payable items found on the bill.</div>'));
        }
        if (o.RoomProportionate) {
            const r = X.room;
            out.push(card('Room rent and proportionate deduction', 'bi-door-open', !r || !r.EligiblePerDay ? `<div class="small text-muted">No room-rent rule for this payer (TPA master: % of sum insured or a fixed cap)${o.RoomRentRule === 'PCT_SI' && !h.SumInsured ? ', or the sum insured is not entered in the policy check' : ''}.</div>`
                : `<div class="small">Charged ${money(r.PerDay)} a day for ${r.BedDays} day(s); eligible ${money(r.EligiblePerDay)} a day.
                   ${r.Deduction > 0 ? `<div class="text-danger fw-semibold mt-1">Proportionate deduction estimate ${money(r.Deduction)} (room difference plus ${Math.round((1 - r.Ratio) * 100)} % of the associated charges ${money(r.Associated)}). Tell the patient and take consent for the higher room.</div>` : '<div class="text-success mt-1">Within the eligibility.</div>'}</div>`));
        }
        if (o.ApprovalHeads) {
            const rows = X.heads || [];
            const names = [...new Set(['BED', 'DOCTOR', 'LAB', 'SERVICE', 'PHARMACY', 'OT', 'PACKAGE', ...rows.map(r => r.Head)])];
            out.push(card('Approved per head (approval letter)', 'bi-list-columns', `<table class="table table-sm small mb-2"><thead><tr><th>Head</th><th style="width:150px">Approved</th><th class="text-end">Billed</th><th class="text-end">Difference</th></tr></thead><tbody>
                ${names.map(n => { const r = rows.find(x => x.Head === n) || { Approved: 0, Billed: 0 }; return `<tr><td>${esc(n)}</td><td><input type="number" min="0" step="0.01" class="form-control form-control-sm ah-amt" data-head="${esc(n)}" value="${r.Approved || ''}" ${dis}></td>
                <td class="text-end">${money(r.Billed)}</td><td class="text-end ${r.Approved && r.Billed > r.Approved ? 'text-danger fw-semibold' : ''}">${r.Approved ? money(r.Approved - r.Billed) : ''}</td></tr>`; }).join('')}</tbody></table>
                ${can ? '<button class="btn btn-sm btn-primary" id="ahSave">Save heads</button>' : ''}`));
        }
        if (o.Implants) {
            const im = X.implants || [];
            out.push(card('Implants', 'bi-gear', `${im.length ? `<table class="table table-sm small"><thead><tr><th>Implant</th><th>Batch / serial</th><th class="text-end">MRP</th><th>Invoice</th><th>Sticker</th><th></th></tr></thead><tbody>
                ${im.map(r => `<tr><td>${esc(r.Name)}<div class="text-muted">${esc(r.Make || '')}</div></td><td>${esc(r.BatchNo || '')} ${esc(r.SerialNo || '')}</td><td class="text-end">${r.Mrp != null ? money(r.Mrp) : ''}</td><td>${esc(r.InvoiceNo || '')}</td><td>${r.StickerKept ? 'kept' : '-'}</td>
                <td>${can ? `<button class="btn btn-sm btn-link text-danger p-0" data-imdel="${r.ImplantId}">remove</button>` : ''}</td></tr>`).join('')}</tbody></table>` : '<div class="small text-muted mb-2">No implants.</div>'}
                ${can ? `<div class="row g-2"><div class="col-md-4"><input id="imName" class="form-control form-control-sm" placeholder="Implant *" maxlength="150"></div><div class="col-md-3"><input id="imMake" class="form-control form-control-sm" placeholder="Make" maxlength="100"></div>
                <div class="col-md-2"><input id="imBatch" class="form-control form-control-sm" placeholder="Batch" maxlength="60"></div><div class="col-md-3"><input id="imSerial" class="form-control form-control-sm" placeholder="Serial" maxlength="60"></div>
                <div class="col-md-3"><input id="imMrp" type="number" min="0" step="0.01" class="form-control form-control-sm" placeholder="MRP"></div><div class="col-md-3"><input id="imInv" class="form-control form-control-sm" placeholder="Invoice no." maxlength="60"></div>
                <div class="col-md-3"><div class="form-check"><input type="checkbox" class="form-check-input" id="imStk"><label class="form-check-label small" for="imStk">Sticker kept</label></div></div>
                <div class="col-md-2"><button class="btn btn-sm btn-primary w-100" id="imAdd">Add</button></div></div>` : ''}`));
        }
        return out.join('');
    }

    // ── 2698: more optional parts (claim PDF, reopen, second payer, doctor fee adjustment, day-care cycles) ──────────
    function more() {
        const o = X.options || {}, m = Y || {}, out = [];
        const claims = m.claims || [];
        if (claims.length && (o.ClaimPdf || o.ClaimReopen || o.SecondaryPayer)) {
            out.push(card('Claim actions', 'bi-receipt', `<table class="table table-sm small mb-0"><thead><tr><th>Claim</th><th>Payer</th><th>Status</th><th class="text-end">Claimed</th><th class="text-end">Written off</th><th></th></tr></thead><tbody>
                ${claims.map(c => { const r = c.row; return `<tr><td class="font-monospace">${esc(r.ClaimNo)}</td><td>${r.PayerSeq === 2 ? 'second: ' : ''}${esc(r.TpaName || '')}</td><td>${esc(r.Status)}</td>
                <td class="text-end">${money(r.ClaimAmount)}</td><td class="text-end">${money(r.WrittenOffAmount)}${r.ReopenedAmount > 0 ? `<div class="text-muted">reopened ${money(r.ReopenedAmount)}</div>` : ''}</td>
                <td class="text-end text-nowrap">${o.ClaimPdf ? `<a class="btn btn-sm btn-outline-secondary" target="_blank" href="${esc(c.pdf)}"><i class="bi bi-file-earmark-pdf"></i> Claim file</a>` : ''}
                ${o.ClaimReopen && m.canSettle && ['SETTLED', 'PART_SETTLED'].includes(r.Status) && r.WrittenOffAmount > 0 ? ` <button class="btn btn-sm btn-outline-warning" data-reopen="${r.ClaimId}" data-max="${r.WrittenOffAmount}">Reopen</button>` : ''}
                ${o.SecondaryPayer && m.canSettle && r.CanSecond ? ` <button class="btn btn-sm btn-outline-primary" data-second="${r.ClaimId}" data-max="${r.ToPatientAmount}" ${m.second ? '' : 'disabled title="Add payer no. 2 (insurance / TPA) on the admission first"'}>Claim from ${esc(m.second?.TpaName || 'second payer')}</button>` : ''}</td></tr>`; }).join('')}</tbody></table>`));
        }
        if (o.DoctorFeeAdjust) {
            const rows = m.adjust || [];
            out.push(card('Doctor fee adjustment (TPA deductions)', 'bi-person-badge', `${rows.length ? `<table class="table table-sm small"><thead><tr><th>Doctor</th><th>Claim</th><th class="text-end">Amount</th><th>Reason</th><th>Status</th><th></th></tr></thead><tbody>
                ${rows.map(r => `<tr><td>${esc(r.DoctorName)}</td><td>${esc(r.ClaimNo || '')}</td><td class="text-end">${money(r.Amount)}</td><td>${esc(r.Reason)}${r.DoneRemarks ? `<div class="text-muted">${esc(r.DoneRemarks)}</div>` : ''}</td><td>${esc(r.Status)}</td>
                <td class="text-nowrap">${can && r.Status === 'PENDING' ? `<button class="btn btn-sm btn-link p-0 me-2" data-adj="${r.AdjustId}" data-act="DONE">done</button><button class="btn btn-sm btn-link text-danger p-0" data-adj="${r.AdjustId}" data-act="CANCEL">cancel</button>` : ''}</td></tr>`).join('')}</tbody></table>` : '<div class="small text-muted mb-2">No adjustments.</div>'}
                ${can ? `<div class="row g-2"><div class="col-md-4"><select id="adDoc" class="form-select form-select-sm"><option value="">Doctor *</option>${(m.doctors || []).map(d => `<option value="${d.DoctorId}">${esc(d.DoctorName)}</option>`).join('')}</select></div>
                <div class="col-md-3"><select id="adClaim" class="form-select form-select-sm"><option value="">Claim</option>${claims.map(c => `<option value="${c.row.ClaimId}">${esc(c.row.ClaimNo)}</option>`).join('')}</select></div>
                <div class="col-md-2"><input id="adAmt" type="number" min="0" step="0.01" class="form-control form-control-sm" placeholder="Amount *"></div>
                <div class="col-md-3"><input id="adWhy" class="form-control form-control-sm" maxlength="400" placeholder="TPA deduction *"></div>
                <div class="col-md-2"><button class="btn btn-sm btn-primary w-100" id="adAdd">Add</button></div></div>` : ''}`));
        }
        if (o.DayCareCycles) {
            const cy = m.cycles || [], own = cy.find(c => c.IsOwn), linked = cy.find(c => c.ThisCycleNo), others = cy.filter(c => !c.IsOwn && (c.CyclesApproved || 0) > c.CyclesUsed);
            let body = '';
            if (linked) body = `<div class="small">This admission is cycle <b>${linked.ThisCycleNo}</b> of ${linked.CyclesApproved} under approval ${esc(linked.PreAuthNo)} (${esc(linked.IpNo)}).</div>`;
            else if (own) body = `<div class="small mb-2">This approval covers <b>${own.CyclesApproved || 0}</b> cycle(s); ${own.CyclesUsed} used, ${money(own.Approved - own.UsedAmount)} of ${money(own.Approved)} left.</div>
                ${can ? `<div class="d-flex gap-2"><input id="cyN" type="number" min="0" max="60" class="form-control form-control-sm" style="width:110px" value="${own.CyclesApproved || ''}" placeholder="Cycles"><button class="btn btn-sm btn-primary" id="cySet" data-pa="${own.PreAuthId}">Save cycles</button></div>` : ''}`;
            else if (others.length) body = `<div class="small mb-2">Link this day-care admission to an approval of the patient that covers cycles:</div>
                ${can ? `<div class="d-flex gap-2 flex-wrap"><select id="cyPa" class="form-select form-select-sm" style="max-width:360px">${others.map(c => `<option value="${c.PreAuthId}">${esc(c.PreAuthNo)} · ${esc(c.IpNo)} · ${c.CyclesUsed}/${c.CyclesApproved} used · ${money(c.Approved - c.UsedAmount)} left</option>`).join('')}</select>
                <input id="cyAmt" type="number" min="0" step="0.01" class="form-control form-control-sm" style="width:140px" placeholder="Amount for this cycle"><button class="btn btn-sm btn-primary" id="cyLink">Link cycle</button></div>` : ''}`;
            else body = '<div class="small text-muted">No approval with cycles for this patient. Approve the first admission, then enter the cycles it covers there.</div>';
            out.push(card('Day-care cycles under one approval', 'bi-arrow-repeat', body));
        }
        return out.join('');
    }

    function wireMore() {
        document.querySelectorAll('[data-reopen]').forEach(b => b.addEventListener('click', async () => {
            const { value: v } = await Swal.fire({ title: 'Reopen the claim', html: `<input id="roAmt" type="number" min="0" step="0.01" class="swal2-input" placeholder="Amount the TPA will pay again (max ${b.dataset.max})">
                <input id="roRef" class="swal2-input" placeholder="Reconsideration / grievance ref."><textarea id="roWhy" class="swal2-textarea" placeholder="Reason / outcome *"></textarea>`,
                showCancelButton: true, confirmButtonText: 'Reopen', preConfirm: () => ({ amount: Number(document.getElementById('roAmt').value), refNo: document.getElementById('roRef').value.trim() || null, reason: document.getElementById('roWhy').value.trim() }) });
            if (!v) return;
            const r = await Ipd.post(P.base + 'ClaimReopen?claimId=' + b.dataset.reopen, v);
            if (!r.success) return Ipd.error(r.error); Ipd.toast('Claim reopened'); load();
        }));
        document.querySelectorAll('[data-second]').forEach(b => b.addEventListener('click', async () => {
            const { value: amt } = await Swal.fire({ title: "Second payer's claim", input: 'number', inputValue: b.dataset.max, inputLabel: `Amount (up to ${b.dataset.max}, moved to the patient by the first payer)`, showCancelButton: true, confirmButtonText: 'Make the claim' });
            if (!amt) return;
            const r = await Ipd.post(P.base + 'SecondaryClaim?claimId=' + b.dataset.second, { amount: Number(amt) });
            if (!r.success) return Ipd.error(r.error); Ipd.toast('Claim ' + (r.data?.ClaimNo || '') + ' made'); load();
        }));
        $('adAdd')?.addEventListener('click', async () => {
            const r = await Ipd.post(P.base + 'DoctorAdjustSave?id=' + P.id, { action: 'ADD', doctorId: Number($('adDoc').value) || null, claimId: Number($('adClaim').value) || null, amount: Number($('adAmt').value) || null, reason: $('adWhy').value.trim() });
            if (!r.success) return Ipd.error(r.error); Ipd.toast('Adjustment recorded'); load();
        });
        document.querySelectorAll('[data-adj]').forEach(b => b.addEventListener('click', async () => {
            const why = await Ipd.reason(b.dataset.act === 'DONE' ? 'Adjusted in the payout' : 'Cancel the adjustment', b.dataset.act === 'DONE' ? 'Payout / month' : 'Reason');
            if (why == null) return;
            const r = await Ipd.post(P.base + 'DoctorAdjustSave?id=' + P.id, { action: b.dataset.act, adjustId: Number(b.dataset.adj), reason: why });
            if (!r.success) return Ipd.error(r.error); load();
        }));
        $('cySet')?.addEventListener('click', async e => {
            const r = await Ipd.post(P.base + 'CycleSave?id=' + P.id, { action: 'CYCLES', preAuthId: Number(e.currentTarget.dataset.pa), cycles: Number($('cyN').value) || 0 });
            if (!r.success) return Ipd.error(r.error); Ipd.toast('Cycles saved'); load();
        });
        $('cyLink')?.addEventListener('click', async () => {
            const r = await Ipd.post(P.base + 'CycleSave?id=' + P.id, { action: 'LINK', parentPreAuthId: Number($('cyPa').value), amount: Number($('cyAmt').value) || null });
            if (!r.success) return Ipd.error(r.error); Ipd.toast('Cycle linked: approved'); load();
        });
    }

    function wireExtras() {
        $('ahSave')?.addEventListener('click', async () => {
            const heads = [...document.querySelectorAll('.ah-amt')].filter(i => i.value !== '').map(i => ({ Head: i.dataset.head, Amount: Number(i.value) }));
            const r = await Ipd.post(P.base + 'HeadsSave?id=' + P.id, { heads });
            if (!r.success) return Ipd.error(r.error); Ipd.toast('Heads saved'); load();
        });
        $('imAdd')?.addEventListener('click', async () => {
            const r = await Ipd.post(P.base + 'ImplantSave?id=' + P.id, { name: $('imName').value.trim(), make: $('imMake').value.trim() || null, batchNo: $('imBatch').value.trim() || null,
                serialNo: $('imSerial').value.trim() || null, mrp: $('imMrp').value === '' ? null : Number($('imMrp').value), invoiceNo: $('imInv').value.trim() || null, stickerKept: $('imStk').checked, remove: false });
            if (!r.success) return Ipd.error(r.error); Ipd.toast('Implant added'); load();
        });
        document.querySelectorAll('[data-imdel]').forEach(b => b.addEventListener('click', async () => {
            if (!await Ipd.confirm('Remove this implant?', '', 'Remove')) return;
            const r = await Ipd.post(P.base + 'ImplantSave?id=' + P.id, { implantId: Number(b.dataset.imdel), remove: true, stickerKept: false });
            if (!r.success) return Ipd.error(r.error); load();
        }));
    }

    async function save(body, msg) {
        const r = await Ipd.post(P.base + 'CaseSave?id=' + P.id, body);
        if (!r.success) return Ipd.error(r.error);
        Ipd.toast(msg); load();
    }
    const num = id => $(id).value === '' ? null : Number($(id).value);

    function wire() {
        $('reload').onclick = load;
        $('inSave')?.addEventListener('click', () => save({ section: 'INTIMATION', intimatedAt: $('inAt').value, intimationMode: $('inMode').value, intimationRef: $('inRef').value.trim() || null }, 'Intimation saved'));
        $('elSave')?.addEventListener('click', () => save({ section: 'ELIGIBILITY', policyFrom: $('elFrom').value || null, policyTo: $('elTo').value || null, sumInsured: num('elSi'),
            balanceSumInsured: num('elBal'), roomEligibility: $('elRoom').value.trim() || null, coverNotes: $('elNotes').value.trim() || null }, 'Policy check saved'));
        $('coSave')?.addEventListener('click', async () => {
            if (!await Ipd.confirm('Consent taken?', 'The patient / family agreed (signed) to share the medical records with the insurer / TPA.', 'Yes, taken')) return;
            save({ section: 'CONSENT' }, 'Consent recorded');
        });
        $('cdSave')?.addEventListener('click', () => save({ section: 'CODES', icd10Code: $('cdIcd').value.trim() || null, procedureCode: $('cdProc').value.trim() || null }, 'Codes saved'));
        $('ivSave')?.addEventListener('click', () => save({ section: 'INVESTIGATION', investigationStatus: $('ivSt').value || null }, 'Investigation status saved'));
        $('takeCase')?.addEventListener('click', () => save({ section: 'OWNER' }, 'The case is yours'));
        $('toCash')?.addEventListener('click', async () => {
            const res = await Swal.fire({ title: 'Convert to cash?', width: 560, showCancelButton: true, confirmButtonText: 'Convert', focusConfirm: false,
                html: `<div class="text-start small">The live pre-auth is cancelled, the payer becomes cash and the hospital's default tariff (Hospital Settings &gt; IPD) re-prices the stay.
                    <label class="form-label fw-semibold mt-2">Reason <span class="text-danger">*</span></label><input id="ccWhy" class="form-control" maxlength="300" placeholder="rejected / short approval / patient's choice">
                    <label class="form-label fw-semibold mt-2">What the patient / family was told <span class="text-danger">*</span></label><textarea id="ccTold" class="form-control" rows="3" maxlength="500"></textarea></div>`,
                preConfirm: () => { const w = $('ccWhy').value.trim(), t = $('ccTold').value.trim(); if (!w || !t) { Swal.showValidationMessage('Enter the reason and the counselling.'); return false; } return { reason: w, counselling: t }; } });
            if (!res.isConfirmed) return;
            const r = await Ipd.post(P.base + 'ConvertToCash?id=' + P.id, res.value);
            if (!r.success) return Ipd.error(r.error); Ipd.toast('Converted to cash'); load();
        });
        wireExtras(); wireMore();
        const kind = $('lgKind');
        if (kind) {
            const sync = () => {
                const k = kind.value, lbl = { INVESTIGATION: 'Investigator name, agency, ID', GRIEVANCE: 'Level and reference (insurer / Bima Bharosa / Ombudsman)',
                    DOCTOR_QUERY: 'Doctor', SENT: 'Sent to (e-mail / portal / courier docket)' }[k];
                $('lgExtraBox').classList.toggle('d-none', !lbl); $('lgExtraLbl').innerHTML = lbl ? lbl + ' <span class="text-danger">*</span>' : '';
            };
            kind.addEventListener('change', sync); sync();
            $('lgSave').addEventListener('click', async () => {
                const r = await Ipd.post(P.base + 'LogAdd?id=' + P.id, { kind: kind.value, eventAt: $('lgAt').value, remarks: $('lgRem').value.trim() || null, extra: $('lgExtra').value.trim() || null });
                if (!r.success) return Ipd.error(r.error); Ipd.toast('Added'); load();
            });
        }
    }
    load();
})();
