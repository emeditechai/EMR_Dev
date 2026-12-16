# TPA / Insurance Cashless: gaps and plan (any TPA / insurer in India)

Status: PLAN, nothing built yet. Builds on what exists (SQLScripts 86, 88, 2539–2542, 2571).

## 1. What exists today

| Area | Built | Where |
|---|---|---|
| TPA / insurer master | One table for both (Type, Name, Code, Network category, Authorisation required, Contact) | 86 `InsuranceTPAMaster` |
| Insurance tariff | Rates per payer | 88 `InsuranceTariffMaster` |
| Admission payer | Payer row on the admission | `IpdAdmissionPayer` (2476 / 2571) |
| Pre-authorisation | DRAFT → REQUESTED → QUERY → APPROVED → ENHANCE_REQUESTED → FINAL_REQUESTED → FINAL_APPROVED / REJECTED / CANCELLED; event log; IRDAI 1 h / 3 h clock fields | 2539 `IpdPreAuth`, `IpdPreAuthEvent`; page IpdInsurance/PreAuths |
| Payer split on the bill | Approved, co-pay %, deductible, non-payable (lump sum) → PayerShare / patient | 2541 |
| Document checklist | Master per company (PREAUTH / CLAIM / BOTH), tick + attach | `IpdTpaDocType`, `IpdTpaChecklist` |
| Claim | One per final bill: OPEN → SUBMITTED → QUERY → PART_SETTLED / SETTLED; submission mode and docket | `IpdClaim`, `IpdClaimEvent`; page IpdClaims |
| Settlement | Bank amount, UTR, TDS, disallowed → patient or write-off (approval matrix) | `IpdClaimSettlement`, `IpdClaimWriteOff` |
| Accounts | TPA ledger under Sundry Debtors, TDS receivable, write-off ledger; ageing and statement | 2539 / 2540 |

## 2. Gaps, stage by stage

### A. Masters (to make it work for any TPA)
1. **Insurer and TPA are one row.** In India the claim is the insurer's, often processed by a TPA (for example, an insurer whose claims a TPA handles). We need an insurer master and an insurer ↔ TPA link, with the date it starts.
2. **Rules per payer** are missing:
   - documents needed (the checklist is per company, not per TPA);
   - query reply days and claim submission days (e.g. 7 / 15 / 30 days after discharge);
   - portal URL and e-mail for intimation;
   - escalation contacts;
   - whether the payer gives a hospital discount (MoU %);
   - TDS %;
   - room-rent eligibility rules.
3. **Agreed packages per payer** (GIPSA PPN / MoU packages) are missing. Only tariff rates exist.
4. **Payer types:** retail, group / corporate, PSU (GIPSA), and government schemes (PM-JAY, CGHS, ECHS, state schemes). Their flows differ; the type should drive the rules.
5. **Hospital IDs** for forms: ROHINI ID, PAN, registration no., NABH no.

### A2. TPA-wise bed rate and other charges (gap)
What exists:
- Every rate master (bed / room 76, ICU 83, procedure 80, OT and equipment 81, services 79, ward visits 2625) is priced by **tariff category**.
- Script 2427 seeds one category called "TPA" and one called "Insurance (Direct)". So **all TPAs share one rate card**.
- `InsuranceTariffMaster` (88) holds a rate per TPA per item, but only the package rules (2577) read it. **Bed, ICU, doctor visit, procedure, OT and service charges never use it.**

What is needed:
1. **Each TPA / insurer points to its own tariff category**, for example "TPA – Medi Assist network" or "GIPSA PPN". When the admission's payer is that TPA, the admission takes that category automatically. Then every existing rate master gives TPA-wise bed rates, ICU, visits, procedures, OT and services with no new pricing code. Several TPAs can share one category when the rates are the same.
2. **Fallback order** for each charge line: TPA's own category → common TPA category → General. A missing rate never stops billing.
3. **Room eligibility per policy** (e.g. 1 % of sum insured per day, or a room type). Charge the actual room at the TPA rate, and show the eligible rate next to it, so the proportionate deduction can be worked out (D2).
4. **Payer change in mid-stay** (cash → TPA after approval, or TPA → cash after rejection): re-price the open charges from that date with the new category. The re-price procedure exists (usp_Ipd_RepriceTariff). Hook it to the payer change, with audit.
5. Fold `InsuranceTariffMaster` into this: keep it for TPA-specific **deduction rules** (non-payable, capping, co-pay), not for a second set of rates.
6. Rate-card upload per TPA from Excel (TPAs send their tariff as a sheet).

### B. Intimation to the TPA (missing)
1. No **INTIMATION** step before the pre-auth. Planned admission: before admission. Emergency: within 24 h of admission. Needs time, mode (portal / e-mail / phone), TPA reference and a clock.
2. No **policy / eligibility check**: card no., policy period, sum insured, balance sum insured, waiting periods, exclusions noted, proposer / employee ID.
3. No alert when an insurance patient is admitted and no intimation is logged.

### C. Pre-authorisation
1. **No print of the IRDAI standard pre-auth form (Part A)** filled from the EMR: patient, doctor, diagnosis, ICD-10, procedure, expected days, cost break-up by head.
2. **No ICD-10 / procedure codes** on the pre-auth (needed by every TPA and by NHCX).
3. **IRDAI clock is stored but not watched:** no screen or alert for "decision overdue (> 1 h)" or "final approval overdue (> 3 h)".
4. **No rejection reason list**, and no "convert to cash" step that tells the patient and changes the payer.
5. Approval letters are not linked to the amount per head (room, procedure, medicines…).

### D. During the stay (missing)
1. **Running bill vs approved amount:** no warning at 80 % / 100 % of the approved amount, and no prompt to send an enhancement.
2. **Room-rent capping and proportionate deduction:** if the patient is in a higher room than eligible, the TPA reduces linked charges in the same ratio. The EMR doesn't calculate or warn.
3. **Non-payable items** are one lump sum. The IRDAI list of non-payable items (gloves, admission kit, etc.) should be tagged on the bill lines automatically, so the patient-payable amount is known early.
4. No daily status for the floor / billing: "insurance patients, approved vs used".

### E. Vigilance / investigation (missing)
1. **TPA investigator visit:** no record of the visit:
   - date and time;
   - investigator name, agency and ID;
   - documents given;
   - patient / attendant statement taken;
   - doctor met;
   - outcome.
2. **Hospital's own vigilance checks** before sending the file, as red flags:
   - stay under 24 h;
   - re-admission within 30 days;
   - diagnosis vs investigations mismatch;
   - high bill vs package;
   - claim very close to the policy start date;
   - accident case without an MLC.
3. Investigation status on the claim ("under investigation", "investigation cleared").

### F. Claim file, submission and queries
1. **No single claim file PDF** assembled in the TPA's order: forms, bills, discharge summary, reports, all from the EMR.
2. **No claim form Part B print.**
3. **Submission deadline not tracked:** days since discharge vs the payer's limit.
4. **Queries have no due date or reminder.** Reply by date, pending-query list, and an ageing of queries.
5. No **reconsideration / appeal** status after a short settlement or rejection. This needs a RECONSIDER step and a link to the grievance / ombudsman route.

### G. Settlement
1. **Deductions are one amount with free text.** We need line-wise deductions with a reason category:
   - non-payable;
   - excess room rent / proportionate;
   - package difference;
   - co-pay;
   - MoU discount;
   - not medically necessary;
   - other.
   Without these there is no deduction analysis per TPA.
2. **One bank payment covering many claims** (TPA remittance advice for one UTR) can't be entered. Settlement is one claim at a time. We need bulk settlement, by Excel upload or by picking claims.
3. **Bank reconciliation** of UTRs against the bank statement is missing.
4. **Hospital (MoU) discount** should be its own line, separate from disallowance.

### H. Reports / MIS (partly missing)
- Turnaround time per stage, per TPA (intimation → approval → final → submission → settlement).
- Rejection and deduction analysis per TPA and reason.
- Claims not yet submitted, and queries pending, with days.
- Ageing exists; add an ageing per insurer and per TPA.

### I. Later: integration
- **NHCX** (National Health Claims Exchange, FHIR) for pre-auth and claim e-submission. The tables should already carry what NHCX needs (ICD codes, ROHINI ID, ABHA).
- E-mail intake: attach TPA approval letters from a mailbox.

## 2A. Workflow status of a patient under TPA (one status per admission)

One **TPA status** on the admission, moved by the steps below. It is shown on the bed board, the admission list, the billing page, the discharge screen and the insurance desk worklist. Each move is logged with time and user, and each status has a clock against the payer's limit.

| # | Status | Moves here when | Who acts next | Clock / alert |
|---|---|---|---|---|
| 1 | INTIMATION_PENDING | Admitted with payer = TPA / insurer | Insurance desk | Emergency: 24 h from admission; planned: before admission |
| 2 | INTIMATED | Intimation logged (mode, TPA ref) | Desk: verify policy | — |
| 3 | ELIGIBILITY_CHECKED | Card, policy period, balance sum insured, room eligibility recorded | Desk: send pre-auth | — |
| 4 | PREAUTH_SENT | Pre-auth Part A sent | TPA | IRDAI 1 h |
| 5 | PREAUTH_QUERY | TPA raised a query | Desk / doctor | Payer's reply days |
| 6 | APPROVED_INITIAL | Initial approval with amount | Ward / billing | Running bill vs approved (80 % / 100 %) |
| 7 | ENHANCEMENT_SENT | Enhancement asked | TPA | — |
| 8 | UNDER_INVESTIGATION | TPA investigator visit logged / TPA says investigation | Desk / doctor | Payer's limit |
| 9 | DISCHARGE_INITIATED | Discharge advised, final bill draft ready | Desk: final authorisation | — |
| 10 | FINAL_AUTH_SENT | Final bill + summary sent | TPA | IRDAI 3 h |
| 11 | FINAL_APPROVED | Final approval, patient pays the patient share | Billing: discharge | — |
| 12 | DISCHARGED_CLAIM_PENDING | Discharged; claim file not yet sent | Claims team | Payer's submission days (e.g. 7 / 15 / 30) |
| 13 | CLAIM_SUBMITTED | File sent (portal / courier, docket) | TPA | — |
| 14 | CLAIM_QUERY | Claim query raised | Claims team | Reply due date |
| 15 | RECONSIDERATION | Short settlement / rejection disputed | TPA / insurer | — |
| 16 | PART_SETTLED | Part payment received | Claims / accounts | Ageing |
| 17 | SETTLED | Fully settled or balance written off / recovered | — | Closed |

Side exits:
- **REJECTED → CONVERTED_TO_CASH.** The payer changes to cash, the charges are re-priced at the cash rate, and the patient is told. This can happen at any point before discharge.
- **CANCELLED.**

**Admission list as a TPA dashboard** (Phase 2):
- **Status tiles at the top** with the count of insurance patients in each status: Intimation pending, Pre-auth sent, Query, Approved, Enhancement sent, Final auth sent, Discharged – claim pending, Overdue. Clicking a tile filters the list.
- **Columns for insurance patients:**
  - payer (insurer / TPA);
  - TPA status chip in colour;
  - time in the status against its limit;
  - approved amount, bill so far and balance (warnings at 80 % and 100 %);
  - TPA reference no.
- **Approval flow on each row:** a step bar (Intimated → Eligibility → Pre-auth → Approved → Enhancement → Final auth → Final approved → Claim → Settled) showing the step reached. Clicking it opens the timeline with the date, time, amount and user of every step.
- **Filters:** payer, TPA status, overdue only, ward, doctor. Export to Excel.

The detailed pre-auth and claim statuses (2539) stay as they are. This admission-level status is worked out from them plus the new steps, so old records show correctly.

## 2B. Further gaps against the standards (IRDAI, GI Council, NABH, tax, data law)

Check each against the latest circular before building. The rules change; keep the numbers (hours, days, %) in settings, not in code.

### Regulator: IRDAI Health Master Circular (2024) and GI Council
| # | Rule | What the EMR must do | Phase |
|---|---|---|---|
| S1 | Cashless decision within 1 h of the request; final discharge authorisation within 3 h of the request | Clock both; record the payer's response time; report delays (an insurer delay beyond 3 h is the insurer's cost, so the hospital needs proof) | 3 |
| S2 | Death in hospital: the body is released at once, without waiting on the claim | A "death" path: final authorisation request flagged, no discharge block, body release recorded | 3 / 6 |
| S3 | **Cashless Everywhere** (GI Council): cashless also at non-network hospitals; intimation at least 48 h before a planned admission and within 48 h of an emergency admission | Payer flag "network / non-network"; intimation clocks set per payer and per rule, not fixed at 24 h | 1 / 2 |
| S4 | **Reimbursement claims** (patient pays, claims later): the hospital must give the documents | "Reimbursement" payer mode: no pre-auth; document pack (bills, summary, reports, payment receipts) printed for the patient | 6 |
| S5 | **Pre- and post-hospitalisation** expenses (e.g. 30 / 60 days) and **day-care** procedures | Link OP bills before admission and after discharge to the claim; day-care admission type with under-24 h stay that is still claimable | 4 / 6 |
| S6 | Waiting periods, moratorium, exclusions, sub-limits (cataract, knee, etc.), maternity and newborn cover | Fields on the eligibility check; sub-limit per procedure shown against the estimate | 2 |
| S7 | Standard list of **non-payable items** (IRDAI annexure) | Seed list; tag bill lines (D3) | 1 / 4 |
| S8 | **More than one policy / top-up / corporate buffer** (coordination of benefits) | Primary and secondary payer on one admission; the second claim takes the first one's settlement letter; split of the bill between payers | 1 / 7 |
| S9 | Claim rejection or deduction must be in writing with reasons; grievance → insurer → Bima Bharosa → Ombudsman | Store the reason letter; RECONSIDERATION with grievance ref and level | 6 |
| S10 | **NHCX** (National Health Claims Exchange) is the target route for all cashless claims | Keep ICD-10, procedure code, ROHINI, ABHA on every pre-auth / claim now | 3 / 9 |
| S11 | Insurance fraud monitoring framework | Red flags and investigator log (E); hospital-side audit trail on every amount change | 5 |

### Hospital standards: NABH (Access, Assessment & Continuity of Care; Patient Rights)
| # | Rule | What the EMR must do | Phase |
|---|---|---|---|
| S12 | Patient told the **estimate** and what the insurance may not pay, before or at admission | Estimate print with the "patient may have to pay" part (co-pay, non-payables, room difference), signed by the patient | 2 / 4 |
| S13 | **Financial counselling** when the approval falls short or is rejected | Log the counselling (who, when, what was told, patient's choice: pay / convert to cash / shift room) | 4 |
| S14 | Patient's **consent** to share records with the insurer / TPA | Consent form on file before the first pre-auth is sent | 2 |
| S15 | Discharge not delayed by paperwork | Discharge-to-exit time report for TPA patients (final auth wait time) | 8 |

### Money, tax and accounts
| # | Rule | What the EMR must do | Phase |
|---|---|---|---|
| S16 | **TDS** deducted by the insurer (Income-tax sec. 194J, rate set in settings) | Exists; add TDS certificate (Form 16A) matching per quarter | 7 |
| S17 | **GST on room rent**: non-ICU room above the notified daily limit is taxable (5 %, no input credit); ICU and other healthcare are exempt | Check the current rule; tax line on such room charges for all payers, and show it in the TPA bill | 4 |
| S18 | Hospital **MoU discount** to the TPA is a discount on the bill, not a bad debt | Separate discount line and ledger (G4) | 7 |
| S19 | **Patient refund / recovery** after settlement: patient paid a deposit and the TPA paid more, or the TPA paid less | Settlement works out the balance per party; refund or demand note to the patient automatically | 7 |
| S20 | Claim money received **before** the bill is final, or an unknown UTR | "Unallocated receipt" against the TPA ledger, allocated later | 7 |
| S21 | Period-end: claims not yet submitted / not settled are receivables | Unbilled and unsettled TPA receivable report for month-end | 8 |

### Agreement with the TPA (empanelment)
| # | Rule | What the EMR must do | Phase |
|---|---|---|---|
| S22 | Empanelment / MoU **valid from–to**, suspension or de-empanelment | Dates and status on the payer; block a new cashless admission when it has expired or is suspended, with a warning at renewal time | 1 |
| S23 | Agreed rates change each year | Rate category with effective dates (already in the rate masters); upload per year | 1 |

### Data and records
| # | Rule | What the EMR must do | Phase |
|---|---|---|---|
| S24 | **DPDP Act 2023**: share only what the payer needs, with consent; keep a log of what was sent to whom | "Sent to payer" log of each document and e-mail | 6 |
| S25 | Records kept for the claim / audit period | Claim file and letters kept, not deleted with the admission | 6 |

### Hospital-side flow gaps that break the business if missed
| # | Gap | What the EMR must do | Phase |
|---|---|---|---|
| S26 | **Doctor's fee in a TPA package** (surgeon, anaesthetist share) | Doctor payout from the TPA-approved amount, not the gross bill; adjust after the settlement | 7 |
| S27 | Pharmacy / consumables issued after the final approval | Block or warn; a supplementary claim, or charge to the patient | 4 |
| S28 | Room shift to a higher room during a TPA stay | Warning with the eligibility difference; patient consent for the extra cost | 4 |
| S29 | Discharge against medical advice / transfer to another hospital / death | Claim path for each (partial claim, documents differ) | 6 |
| S30 | Re-admission for the same illness within the policy's limit | Link to the earlier claim | 5 |
| S31 | A claim closed and then reopened (late document, reconsideration paid) | Reopen with reason; the ledger posts only the difference | 7 |

### More hospital-side gaps
| # | Gap | What the EMR must do | Phase |
|---|---|---|---|
| S32 | **Emergency admission before insurance details are known** | Admit as cash; "switch to TPA" later with re-price (A2.4) and the 48 h intimation clock starting from admission | 2 |
| S33 | **Deposit for TPA patients** (token deposit, or none, set per payer); refund after final approval | Deposit rule per payer on admission; refund prompt at final approval / settlement | 1 / 7 |
| S34 | **Card and ID capture at the front desk** (photo of the e-card, policy, ID, KYC) | Upload at admission straight into the pre-auth checklist | 2 |
| S35 | **Doctor's input for TPA queries** (clinical notes, justification, line of treatment) | Query goes to the treating doctor's worklist / notification; the doctor's reply and documents come back to the desk; clock on the doctor's part | 3 / 6 |
| S36 | **Discharge summary ready on time** for the final authorisation | Discharge summary sign-off status on the final-auth step; alert to the doctor when it holds up the file | 3 |
| S37 | **Implants and high-value items**: invoice, sticker, batch, MRP, as TPAs ask | Capture on issue (OT / pharmacy), attach to the claim file automatically | 4 / 6 |
| S38 | Reports (lab, radiology, OT notes, case sheet) **attached automatically** from the EMR, not scanned again | Claim file builder pulls them (F1) | 6 |
| S39 | **Package vs itemised** billing per payer, and costs beyond the package (extra stay, ICU, implants) | Package rules exist (2577); add the payer's choice and "outside package" approval request | 4 |
| S40 | **Interim bills** sent to the TPA for enhancement | Interim bill print with the approved amount, used so far, and the balance | 4 |
| S41 | **Roles and rights**: insurance desk, claims team, accounts, approver | Page and control rights per role; approval matrix for discount, write-off, convert to cash, reopen; maker never approves | all |
| S42 | **Patient and family kept informed** (approval received, query pending, amount to pay) | SMS / WhatsApp / e-mail templates at each status change (switch on per company) | 2 / 4 |
| S43 | **Desk shift handover** for open TPA cases | Worklist by status and clock (2A); handover note on the case | 1A |
| S44 | **Courier / physical file tracking** for claims not sent on a portal | Docket no., courier, dispatch date, received-by-TPA date | 6 |
| S45 | **Branch-wise desks** with a central claims team | Worklists by branch; claims team sees all branches; rules per company | all |
| S46 | **OPD / day-care cashless** (OPD cover, dialysis, chemotherapy cycles) | Payer flow for OP bills and repeat day-care visits under one approval | 4 |
| S47 | **MLC / police case** for accidents | MLC no. and copy required before the pre-auth is sent for accident cases | 2 |
| S48 | **Report to management** (daily cash-flow view): approvals expected, claims to submit, money due this week | Dashboard tile set for the insurance desk and finance | 8 |

## 3. Plan, in phases

| Phase | Content | Main pieces |
|---|---|---|
| **1. Masters, rules and TPA-wise rates** | Insurer master + insurer ↔ TPA link; payer type; rules per payer (documents, days, discount %, TDS %, room eligibility); hospital IDs (ROHINI); **TPA → tariff category, so bed / ICU / visit / procedure / OT / service rates are TPA-wise, with fallback; Excel rate-card upload; re-price on payer change**; PPN / MoU packages per payer | new tables, Master pages, seed of the common payer types and the IRDAI non-payable list |
| **1A. TPA workflow status and admission-list dashboard** | Admission-level TPA status (section 2A) with clocks; admission list with status tiles, status / approved / used columns, approval step bar and timeline; shown on bed board, billing, discharge; insurance desk worklist by status | status function + worklist page |
| **2. Intimation and eligibility** | INTIMATION status before REQUESTED; policy check fields; 24 h alert for emergency admissions; insurance desk worklist | `IpdPreAuth` new status / fields, desk page |
| **3. Pre-auth upgrade** | ICD-10 / procedure codes; Part A print from the EMR; rejection reasons; convert to cash; IRDAI clock board (1 h / 3 h overdue) | print view, worklist with timers |
| **4. During stay control** | Approved vs running bill (80 % / 100 %), enhancement prompt; room-rent proportionate deduction calculator; non-payable tagging on bill lines; patient-payable estimate | bill functions, ward and billing tiles |
| **5. Vigilance** | Investigator visit log; red-flag checks before submission; claim investigation status | new table + tab on the claim |
| **6. Claim file and queries** | Claim file PDF in checklist order; Part B print; submission deadline; query due dates and reminders; RECONSIDER status | PDF builder, claim worklist |
| **7. Settlement upgrade** | Line-wise deductions with reason codes; MoU discount line; bulk settlement for one UTR (Excel upload); bank reconciliation | settlement tables and page |
| **8. MIS** | TAT, deduction / rejection analysis, pending lists | reports |
| **9. NHCX (later)** | e-pre-auth and e-claim through NHCX | integration service |

Everything is set per company (applies to all branches) and per payer, with no TPA hard-coded, so any TPA or insurer can be added from the master.

## 4. Decisions taken (14 Dec 2026)
1. Government schemes (PM-JAY, CGHS, ECHS, state schemes): **separate module**. The payer type stays in the master for it.
2. Bulk settlement: **both** Excel upload and picking claims on screen.
3. Claim file PDF: **both** EMR documents and scanned uploads.
4. Order: Phases 1–2, then **3–5 (admission to discharge)**, then 6, 7–8, 9; NHCX later.
5. Pilot TPAs: open.

## 5. Progress

### Phase 1: masters, rules, TPA-wise rates (built 16 Dec 2026, on Dev, not committed, waiting for screen test)
| Plan item | Done in | Where on screen |
|---|---|---|
| A1 insurer ↔ TPA link with dates | 2670 `InsuranceTpaInsurerLink` | Insurance / TPA › Details › tab 1 |
| A2 rules per payer: days, MoU %, TDS %, room-rent limit, portal, e-mails, escalation, IRDAI no., our provider ID, agreement dates | 2670 columns on `InsuranceTPAMaster` | Insurance / TPA › Add / Edit, sections 4–7 |
| A2 documents per payer (none ticked = company checklist) | 2670 `InsuranceTpaDocRule` | Insurance / TPA › Details › tab 2 |
| A3 agreed PPN / MoU packages per payer | 2670 `InsuranceTpaPackage` | Insurance / TPA › Details › tab 3 |
| A4 payer type (retail / group / PSU / government) | 2670 `PayerType` | Insurance / TPA › Add / Edit, section 4 |
| A5 hospital IDs: ROHINI, clinical establishment reg. no., PAN | 2670 `HospitalSettings` | Hospital Settings › Edit (next to NABH) |
| A2.1 each payer has its own rate card | 2670 `TariffCategoryId` | Insurance / TPA › Add / Edit "Rate card"; New Admission and Edit Admission pick it by themselves |
| A2.2 fallback: own card → its fallback card → hospital default | 2671 `FallbackTariffCategoryId` + the 5 rate functions | Tariff Category › Edit "If a rate is missing here, use" |
| A2.4 re-price on payer change | already existed (`usp_Ipd_RepriceTariff` from admission edit, with audit) | Edit Admission |
| A2.6 rate card from Excel | 2672 | Tariff Category › Details › Rate card (download, check, save from a date) |
| Delete guard | 2670 | a payer used on admissions can only be made inactive |

Left for later: A2.3 / D2 proportionate deduction (Phase 4 uses the room-rent limit set here), A2.5 fold `InsuranceTariffMaster` into deduction rules, seed of the IRDAI non-payable list (Phase 4).
Note: Hospital Settings › IPD default tariff category is empty on Dev, so the last fallback step has nothing to use there.
