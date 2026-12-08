-- Doctor sign-up documents brought in line with the public website
-- (afyamkononi.app), word for word (header and article; navigation, table of
-- contents and related-documents links left out), as for patients in
-- 20261222000025:
--   DOCTOR_TERMS    <- /doctor-terms   2.2, December 8, 2026
--   PRIVACY_NOTICE  <- /doctor-privacy 1.1, December 8, 2026
-- The 1.0 texts still described the removed payments (a 20% platform charge
-- on doctor earnings) and Microsoft Azure hosting. The Professional
-- Verification and Telemedicine & Confidentiality declarations are unchanged.
--
-- Legal text is versioned, never edited in place: earlier versions and every
-- acceptance of them stay as recorded. Existing doctors are not asked to
-- re-accept; the new versions apply to new registrations, which must accept
-- the current version of every required document (auth_handlers::doctor_register).

-- Inserted not current first: legal_documents_one_current is a partial
-- unique index per document_type and is not deferrable.
INSERT INTO legal_documents (document_type, version, title, required, is_current, body) VALUES
('DOCTOR_TERMS', '2.2', 'Doctor Terms and Professional Declaration', true, false, $doc$Official Public Document · Version 2.2 · Updated: December 8, 2026

Doctor Terms and Professional Declaration

Professional obligations, licensing verification, clinical independence and patient confidentiality for healthcare professionals practicing on the AfyaMkononi Care application.

Governance & Operating Structure
AfyaMkononi | Operated by Global Health Innovations (GHI)
Platform: AfyaMkononi.app | Technology Partner: Research and Management Consultants Ltd. (RMCL)
Direct Contact & Inquiries
Contact: info@rm-consultants.asia

AfyaMkononi is the Kenyan patient and doctor mobile application operated by Global Health Innovations (GHI) under the AfyaMkononi.app platform name. Research and Management Consultants Ltd. (RMCL) provides agreed technology and operational services under its partnership with GHI.

These Doctor Terms and Professional Declaration (“Doctor Terms”) govern the onboarding, verification, professional conduct, clinical duties, and data protection obligations of licensed medical practitioners and healthcare professionals (“Doctor”, “Clinician”, or “Practitioner”) utilizing the AfyaMkononi Care Android Application and the AfyaMkononi.app clinician infrastructure provided in partnership with Research and Management Consultants Ltd. (RMCL) in the Republic of Kenya.

Professional Governance Framework

Practitioners operating on AfyaMkononi are independent medical professionals bound by the Medical Practitioners and Dentists Act (Cap 253, Laws of Kenya), the Health Act, 2017, the Digital Health Act, 2023, the Kenya Data Protection Act, 2019, and the ethical codes established by the Kenya Medical Practitioners and Dentists Council (KMPDC).

1. Professional Eligibility & Practising Authority

To apply for, activate, or maintain a Doctor account on the AfyaMkononi application, you represent and warrant that:

- You hold a recognized medical qualification from an accredited institution;
- You are duly registered and licensed to practice medicine or your stated clinical specialty by the Kenya Medical Practitioners and Dentists Council (KMPDC) or the statutory health professional regulatory board applicable to your cadre;
- You hold a currently valid, unexpired Annual Practising Licence (APL) in Kenya;
- Your medical registration is in good standing and has not been suspended, revoked, conditioned, or subjected to active disciplinary censure.

2. Registration & License Information

You agree to furnish complete, authentic, and accurate documentation during onboarding, including: full legal and professional name, KMPDC registration number, annual licence number, certified specialty credentials, curriculum vitae, and professional indemnity insurance records where applicable. You must notify AfyaMkononi within twenty-four (24) hours of any change in your licensing status.

3. KMPDC & Regulatory Verification Process

AfyaMkononi verifies practitioner credentials prior to enabling patient-facing consultations.

Notice on Verification Mechanism

Credential verification on AfyaMkononi is conducted as a structured internal compliance procedure by AfyaMkononi credentialing officers against physical documents, certified digital copies, and published statutory regulatory registers (such as KMPDC public registers). AfyaMkononi does not claim an automated, real-time statutory council API integration unless such an integration is officially gazetted and deployed.

4. Verification Status Lifecycle

A Doctor account transitions through predefined regulatory states:

PENDING:Application submitted; documents awaiting manual administrative credential review. Consultation features disabled.
VERIFIED:Credentials verified against official records; Annual Practising Licence valid. Full telemedicine consultation features active.
REJECTED:Credentials invalid, incomplete, unverified, or ineligible. Access denied.
REVOKED / SUSPENDED:Licence expired, patient grievance under investigation, regulatory sanction, or terms breach. Clinical access halted immediately.

5. Clinical Independence & Medical Responsibility

You exercise complete, uncompromised, and independent clinical judgment when conducting consultations on AfyaMkononi. AfyaMkononi does not dictate, influence, or intervene in your medical determinations, diagnostic assessments, or treatment plans. You are exclusively responsible for the clinical advice and medical care you deliver to patients.

6. Patient Confidentiality & Statutory Secrecy

You are bound by strict medical confidentiality under the Hippocratic Oath, the Kenya Health Act, 2017, the Digital Health Act, 2023, and Section 44 of the Kenya Data Protection Act, 2019. You must protect patient records and consultation messages from unauthorized disclosure at all times.

7. Patient Access Boundaries

You may access a patient’s information only for consultations booked with you: their name, the reason for consultation, the documents they upload and your messages and video session with them.

For continuity of care you may also view a summary of the patient’s earlier AfyaMkononi consultations (date, doctor and specialty, presenting problem, clinical notes, prescription and documents) from 15 minutes before your consultation with them until 24 hours after it ends. Every such view is recorded in an audit log.

Attempting to browse, search, or access records of patients outside your direct clinical treatment relationship is an actionable breach of medical ethics and these Terms, resulting in immediate account revocation and regulatory reporting.

8. What Patients and Others See About You

Patients see your name, profile photo, KMPDC licence number and licensing authority, specialty, years of experience, current hospital, qualifications, verification status and whether you are on duty. Your email address and phone number are never shown to patients, and AfyaMkononi does not publish ratings or reviews of doctors.

Authorized AfyaMkononi administrators see your account details and the documents you submit for verification, with every access recorded in audit logs, as described in the Privacy Policy.

9. Telemedicine Standard of Care & In-Person Referral

The standard of care for telemedicine consultations is identical to an in-person clinical encounter. You must assess whether remote consultation is clinically appropriate for the presenting complaint. If a patient exhibits acute red-flag symptoms, respiratory distress, unstable vitals, or conditions requiring hands-on examination, you have a professional duty to advise immediate in-person attendance at a hospital casualty department or physical healthcare facility.

10. Prescribing Responsibilities & Statutory Drug Laws

Electronic prescriptions authored through AfyaMkononi must comply with Pharmacy and Poisons Board (PPB) guidelines and Kenyan prescribing regulations:

- You must establish a valid clinical indication and check for known contraindications and drug interactions;
- You must not prescribe scheduled controlled substances, Class A narcotics, psychotropic drugs, or medications requiring mandatory prior laboratory confirmation unless authorized under specific clinical telemedicine guidelines;
- You are solely responsible for dosage accuracy, route of administration, and instructions for use.

11. Consultation Records & Clinical Retention

You acknowledge that all clinical consultation messages, uploaded files, and prescriptions are recorded on the platform to maintain an authoritative, timestamped medical record. Records are retained in accordance with Kenyan healthcare documentation standards.

12. Administrative Audit & Grievance Investigation

You agree that authorized AfyaMkononi medical governance and compliance officers may review consultation logs, chat transcripts, and operational traces where a formal patient complaint, grievance, or medical malpractice allegation has been registered.

13. Schedule & Availability Accuracy

You agree to maintain your availability calendar accurately. If you are unable to fulfill an active availability block or scheduled consultation due to emergency, you must promptly update your status in the application.

14. Cancellation & Rescheduling Protocol

Repeated unnotified failure to attend scheduled consultations (“no-shows”) or habitual late cancellations degrades clinical care and constitutes grounds for availability de-prioritization or account suspension.

15. Security, Credential Protection & Data Export Bans

You must safeguard your account authentication credentials with utmost diligence. You are strictly prohibited from sharing your login credentials with colleagues, clinical assistants, or third parties. Exporting, screen-recording, or exfiltrating patient health data outside authorized clinical care channels is strictly forbidden.

16. Document Storage & Personal Device Restrictions

You must not download or store unencrypted patient clinical photographs, lab reports, or consultation histories onto personal, unsecured mobile devices, public laptops, or unencrypted external drives.

17. Doctor-Authored Articles & Educational Content

Practitioners who contribute educational medical articles to the AfyaMkononi platform warrant that the content is evidence-based, medically sound, and contains zero patient identifiable information. AfyaMkononi reserves the right to unpublish misleading or unscientific submissions.

18. Prohibited Professional Conduct

Practitioners must not:

- Misrepresent professional qualifications, board certifications, or practicing licence numbers;
- Delegate consultations or allow unauthorized surrogates to impersonate the clinician;
- Ask patients booked through AfyaMkononi for private payments, gifts or favours;
- Falsify medical records, electronic prescriptions, or diagnosis summaries;
- Engage in harassing, unbefitting, or exploitative behavior with patients.

19. Suspension & Account Revocation Grounds

AfyaMkononi reserves the right to suspend or revoke practitioner accounts immediately upon notification of KMPDC disciplinary action, expiry or suspension of annual practicing licence, substantiated patient grievance, fraud, or breach of these Terms.

20. Data Protection & Privacy Obligations

You acknowledge that your handling of patient data is subject to our Privacy Policy and Data Retention Policy. You agree to cooperate fully with AfyaMkononi’s Data Protection Officer during privacy audits.

21. Doctor Professional Declaration & Solemn Attestation

During practitioner onboarding, you must execute the mandatory solemn professional declaration by affirming the following attestation:

Solemn Practitioner Professional Declaration

“I confirm that the professional information, licensing credentials, qualifications, and registration numbers I have provided are authentic, true, and currently valid under the laws of Kenya. I affirm that I will use AfyaMkononi, operated by Global Health Innovations (GHI) under the AfyaMkononi.app platform, strictly within the scope of my lawful professional authority, adhering at all times to clinical standards of care, patient confidentiality, statutory prescribing laws, and applicable medical codes of ethics.”

22. Versioned Acceptance Tracking

Backend Acceptance Record: AM-KE-DOCTOR-TERMS-v2.2
Acceptance of these Doctor Terms is immutably timestamped and cryptographically hashed upon clinician onboarding, recording the Practitioner ID, the document version and its SHA-256 hash, and the UTC server timestamp. The KMPDC number is held on the practitioner’s verified profile.

Document ID: AM-KE-DOCTOR-TERMS-v2.2
Jurisdiction: Republic of Kenya (ODPC, KMPDC) | Global Health Innovations (GHI) & Research and Management Consultants Ltd. (RMCL)
Regulatory & Legal Notice
AfyaMkononi is the Kenyan patient and doctor mobile application operated by Global Health Innovations (GHI) under the AfyaMkononi.app platform name. Research and Management Consultants Ltd. (RMCL) provides agreed technology and operational services under its partnership with GHI. This document sets out governance and operational principles for the AfyaMkononi mobile applications and AfyaMkononi.app digital platform services in Kenya. Medical practitioners operating on AfyaMkononi remain subject to professional codes of ethics and licensing obligations under the Kenya Medical Practitioners and Dentists Council (KMPDC).$doc$),
('PRIVACY_NOTICE', '1.1', 'Doctor Privacy Notice', true, false, $doc$Official Public Document · Version 1.1 · Updated: December 8, 2026

Doctor Privacy Notice

What AfyaMkononi holds about doctors, why, who can see it, how long it is kept and your rights under Kenyan law.

Governance & Operating Structure
AfyaMkononi | Operated by Global Health Innovations (GHI)
Platform: AfyaMkononi.app | Technology Partner: Research and Management Consultants Ltd. (RMCL)
Direct Contact & Inquiries
Contact: info@rm-consultants.asia

This notice explains how AfyaMkononi handles the personal data of doctors: medical practitioners registered with the Kenya Medical Practitioners and Dentists Council (KMPDC) who provide consultations to AfyaMkononi users through the AfyaMkononi Care app and Doctor Web.

AfyaMkononi is operated by Global Health Innovations (GHI) under the AfyaMkononi.app platform name. Research and Management Consultants Ltd. (RMCL) provides agreed technology and operational services under its partnership with GHI.

Doctors accept the AfyaMkononi Privacy & Data Processing Notice when they register, together with the Doctor Terms, the Professional Verification Declaration and the Telemedicine & Confidentiality Declaration. This page sets out that notice in full. How AfyaMkononi handles patients’ data is described in the main Privacy Policy.

2. What We Hold About You

We hold:

- your full name, email address and phone number;
- your KMPDC registration number, medical specialty, qualifications, years of experience and current hospital or facility;
- your residential address and county;
- your account credentials and sign-in security data, in protected form;
- your verification status, Admin review notes and the agreements you accepted, with their versions and dates;
- your optional profile photo and your consultation schedule;
- the consultations you take part in: bookings, messages, call records, clinical notes and the prescriptions you upload;
- technical and usage data needed to run and secure the platform, such as device, sign-in and audit records.

3. Why We Use It

We use this information to verify your professional credentials, to run your account and clinical workflow (schedule, bookings, chat, video calls and prescriptions), to keep the platform safe and secure, to investigate grievances, and to meet legal and regulatory obligations.

Depending on the activity, processing relies on performance of our contract with you (the Doctor Terms), a legal obligation, our legitimate interest in running a safe service, or your consent, for example optional product updates.

4. Who Sees It

- Patients see your name, KMPDC registration number, specialty, qualifications, years of experience, current hospital, verification status, profile photo, whether you are on duty and your available times.
- Peer Navigators see your name, specialty, current hospital and next available time, so they can refer patients to you.
- Admins see your account and review details, to verify and oversee doctors.

Your email address, phone number and residential address are never shown to patients or Peer Navigators.

5. Patient Information You See

Patient information, including health information, is sensitive personal data under the Kenya Data Protection Act, 2019.

You see a patient’s information only for the consultations they book with you. Use it only to provide their care, and keep it confidential as set out in the Doctor Terms and your professional obligations under KMPDC.

6. How Long We Keep It

We keep your professional and account records while your account is active, and afterwards for as long as required to meet legal, regulatory, audit and dispute-resolution obligations. Consultation records are kept as clinical records under Kenyan law.

The Data Retention Policy describes AfyaMkononi’s retention and deletion practices in full.

7. Your Rights

You may request access to, correction of, or deletion of your personal data, and object to or restrict processing. Some records, including clinical records, may be kept where the law requires it.

You may also complain to the Office of the Data Protection Commissioner (ODPC) at www.odpc.go.ke.

8. Security, Service Providers & Hosting

Doctor data is protected, processed by service providers and hosted in the same way as all AfyaMkononi data. Some infrastructure, including cloud hosting, may be operated outside Kenya, with contractual and technical safeguards consistent with the Kenya Data Protection Act, 2019. See the Privacy Policy sections on service providers, international transfers and data security.

9. Contact

For questions about this notice or to exercise your rights, contact the Data Protection Office:

Telehealth Operator: Global Health Innovations (GHI)
Technology Partner: Research and Management Consultants Ltd. (RMCL)
Contact: info@rm-consultants.asia
Address: Nairobi, Kenya

Regulatory & Legal Notice
AfyaMkononi is the Kenyan patient and doctor mobile application operated by Global Health Innovations (GHI) under the AfyaMkononi.app platform name. Research and Management Consultants Ltd. (RMCL) provides agreed technology and operational services under its partnership with GHI. This document sets out governance and operational principles for the AfyaMkononi mobile applications and AfyaMkononi.app digital platform services in Kenya. Medical practitioners operating on AfyaMkononi remain subject to professional codes of ethics and licensing obligations under the Kenya Medical Practitioners and Dentists Council (KMPDC).$doc$)
-- A version kept by a rollback because someone accepted it is the same
-- text; it is made current again below.
ON CONFLICT (document_type, version) DO NOTHING;

UPDATE legal_documents
   SET is_current = false
 WHERE is_current
   AND document_type IN ('DOCTOR_TERMS', 'PRIVACY_NOTICE');

UPDATE legal_documents d
   SET is_current = true
  FROM (VALUES ('DOCTOR_TERMS', '2.2'),
               ('PRIVACY_NOTICE', '1.1')) AS website(document_type, version)
 WHERE d.document_type::text = website.document_type
   AND d.version = website.version;
