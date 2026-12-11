# IPD and HL7 (v2 / FHIR) - where we are and the plan

Status: assessment and plan only (10 Dec 2026).

## 1. Short answer
IPD is complete as a hospital workflow, but it is **not HL7-conformant**: nothing in IPD sends or receives HL7 v2
messages, and no IPD record is available as an HL7 FHIR resource. In India the HL7 standard that matters first is
**FHIR R4 as profiled by NRCeS for ABDM** (the National Digital Health Mission); HL7 v2 is needed only to connect to
other hospital systems (PACS / RIS, external LIS, ADT boards, insurer / TPA systems).

## 2. What exists today

| Area | State |
|---|---|
| IPD workflow | 76 IPD tables: admission, payer / TPA / pre-auth, beds and transfers, orders, MAR, vitals, I/O, nursing notes, progress notes, care plan, ICU, OT (booking, checklist, surgery note, anaesthesia, implants), transfusion, MLC, newborn, death record, LAMA, discharge (clearance, summary), billing, claims |
| Diagnosis coding | `IcdCode` master; `IpdAdmission.DiagnosisCode`, `IpdAdmissionAdvice.DiagnosisCode`, `IpdDeathRecord.UnderlyingIcd`. Pre-op / post-op / pre-auth / discharge diagnoses are free text |
| Lab coding | LOINC (`LoincConcept`, `InvestigationLoincMapping`) - lab results can be coded |
| Other terminologies | No SNOMED CT (procedures, findings, allergies), no drug coding (no RxNorm / CDCI / generic codes on pharmacy items) |
| ABDM | Milestone 1 only: ABHA create / verify, scan-and-share of patient profile (`AbdmAbhaVerification`, `AbdmPatientShare`). No Milestone 2 (care contexts, health-record push to PHR) or 3 (consent / HIU pull) |
| FHIR | None: no FHIR resources, bundles, API or validation |
| HL7 v2 | None in IPD. The analyzer master has an interface-type field only (lab analyzers) |
| Identifiers | Patient code (UHID), IP number, ABHA on the patient; HFR ID on the branch; no HPR ID on doctors |

## 3. What is missing (by HL7 area)

| HL7 need | Missing |
|---|---|
| **FHIR resources** for IPD data | Patient, Practitioner (HPR), Organization (HFR), Encounter (inpatient), Condition (ICD-10 / SNOMED), Procedure (SNOMED), Observation (vitals - LOINC), MedicationRequest / MedicationAdministration, AllergyIntolerance, DiagnosticReport, DocumentReference, Composition, Invoice / Claim |
| **ABDM FHIR documents** (NRCeS IG, FHIR R4) | `DischargeSummaryRecord`, `PrescriptionRecord`, `DiagnosticReportRecord`, `InvoiceRecord`, `OPConsultRecord`, `HealthDocumentRecord` bundles, signed and encrypted (ECDH / Fidelius) for the PHR |
| **ABDM Milestone 2 / 3** | Care context per admission linked to ABHA, user-initiated linking, `notify` on new records, consent artefacts, data push on HIU request |
| **Terminology** | SNOMED CT for procedures / allergies / findings; ICD-10 coded discharge diagnoses (primary + secondary); LOINC for vitals; drug codes for medicines |
| **Structured discharge summary** | Today a document; FHIR needs sections (chief complaint, history, findings, diagnosis, procedures, medications on discharge, advice, follow-up) as coded entries |
| **HL7 v2 interfaces** (only if a client needs them) | ADT A01 admit / A02 transfer / A03 discharge / A08 update / A11 cancel admit; ORM / OML orders and ORU results (radiology / outside lab); MLLP listener and sender, message log, acknowledgements (ACK) |
| **Consent and audit** | Patient consent for sharing, access log per record (who saw / shared what) as FHIR AuditEvent / Consent |

## 4. Plan

| Phase | Work | Effort |
|---|---|---|
| 1. Coding foundation | ICD-10 on every IPD diagnosis (admission, final / discharge, OT pre / post, pre-auth) with a search picker; SNOMED CT subset for procedures and allergies; LOINC on vitals; HPR ID on doctor master; drug code on pharmacy items | 2 weeks |
| 2. Structured discharge summary | Coded sections (diagnoses, procedures, discharge medications, advice, follow-up) captured in the existing discharge screen; print unchanged | 1 week |
| 3. FHIR layer (EMR.Api) | Firely .NET SDK (Hl7.Fhir.R4); mappers from IPD tables to Patient, Encounter, Condition, Procedure, Observation, MedicationRequest, AllergyIntolerance, DiagnosticReport, Composition; validation against NRCeS profiles; read API `/fhir/...` | 3 weeks |
| 4. ABDM Milestone 2 | Care context per admission / OPD visit / lab bill; link to ABHA (HIP-initiated and user-initiated); build DischargeSummary, Prescription, DiagnosticReport and Invoice bundles; encrypt and push on request; notify on new records; sandbox certification | 4-5 weeks |
| 5. ABDM Milestone 3 (optional) | HIU: request consent and view records from other facilities inside the IPD chart | 3 weeks |
| 6. HL7 v2 (on demand) | ADT A01 / A02 / A03 / A08 / A11 out on admission events; ORM / ORU for radiology / outside lab; MLLP service with ACK and a message log screen | 3 weeks, per client need |

Phases 1-4 (about 10-11 weeks) make IPD records shareable to the patient's ABHA in the national standard (needed for
NABH digital health and PM-JAY / ABDM incentives); phase 6 is driven by a client's other systems.

## 5. Points to decide
- ABDM scope first (Milestone 2 = sharing out) or HL7 v2 interfaces first - depends on the clients.
- SNOMED CT licence: India is a member country (free through NRCeS), the subset to load.
- Where the FHIR layer runs (EMR.Api) and whether a FHIR server (e.g. HAPI / Firely Server) is used or bundles are built on
  demand (recommended: on demand, no second database).
- Digital signature of documents (DSC) for discharge summaries pushed to ABDM.
