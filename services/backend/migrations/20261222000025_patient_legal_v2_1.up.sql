-- Patient sign-up documents brought in line with the public website
-- (afyamkononi.app). Each body is the page's text word for word (header and
-- article; navigation, table of contents and related-documents links left
-- out), so what a patient ticks at sign-up is exactly what is published:
--   PATIENT_TERMS                 <- /terms           2.1, November 16, 2026
--   PATIENT_PRIVACY_NOTICE        <- /privacy         2.2, December 8, 2026
--   PATIENT_DATA_SHARING_CONSENT  <- /patient-consent 2.2, December 8, 2026
-- The v1.0 texts still described payments, Azure email delivery and a
-- development pilot. Privacy 2.2 names the current providers (DigitalOcean,
-- Cloudflare, Resend, Firebase Cloud Messaging) instead of Microsoft Azure;
-- Consent 2.2 lists only what registration records (user, document version,
-- SHA-256 hash, UTC time), not an IP address or request identifier.
--
-- PATIENT_DATA_RIGHTS ("Data Access, Deletion & Claims") has no website
-- page; the rights it described are in Privacy Policy sections 14-15. It
-- stops being offered (owner decision 2026-12-08) and registration no
-- longer requires it (auth_service::verify_patient_email_otp_with_device).
--
-- Legal text is versioned, never edited in place: earlier versions and every
-- acceptance of them stay as recorded. Existing patients are not asked to
-- re-accept; the new versions apply to new registrations.
--
-- The Privacy Policy is about 25,000 characters, over the original
-- 20,000-character body limit, so the limit becomes 40,000.

ALTER TABLE legal_documents DROP CONSTRAINT legal_documents_body_check;
ALTER TABLE legal_documents ADD CONSTRAINT legal_documents_body_check
    CHECK (char_length(body) BETWEEN 1 AND 40000);

-- Inserted not current first: legal_documents_one_current is a partial
-- unique index per document_type and is not deferrable.
INSERT INTO legal_documents (document_type, version, title, required, is_current, body) VALUES
('PATIENT_TERMS', '2.1', 'AfyaMkononi Terms of Service', false, false, $doc$Official Public Document · Version 2.1 · Updated: November 16, 2026

AfyaMkononi Terms of Service

General terms and conditions governing access to and use of the AfyaMkononi mobile applications, operated by Global Health Innovations (GHI), and AfyaMkononi.app digital health platform services in Kenya.

Governance & Operating Structure
AfyaMkononi | Operated by Global Health Innovations (GHI)
Platform: AfyaMkononi.app | Technology Partner: Research and Management Consultants Ltd. (RMCL)
Direct Contact & Inquiries
Contact: info@rm-consultants.asia

AfyaMkononi is the Kenyan patient and doctor mobile application operated by Global Health Innovations (GHI) under the AfyaMkononi.app platform name. Research and Management Consultants Ltd. (RMCL) provides agreed technology and operational services under its partnership with GHI.

These Terms of Service (“Terms”) constitute a legally binding agreement between you (“User”, “you”, or “your”) and Global Health Innovations (GHI), governing your access to and use of our mobile applications (including the AfyaMkononi Patient Android Application and AfyaMkononi Care Android Application), web portals, digital telemedicine infrastructure provided in partnership with Research and Management Consultants Ltd. (RMCL), and related health technology services in the Republic of Kenya.

Please read these Terms carefully before registering an account, booking a telemedicine consultation, or communicating with healthcare professionals. By creating an account, clicking “I Agree”, or accessing any AfyaMkononi or AfyaMkononi.app service, you acknowledge that you have read, understood, and agreed to be legally bound by these Terms.

CRITICAL: AFYAMKONONI & AFYAMKONONI.APP ARE NOT EMERGENCY SERVICES

AfyaMkononi and the AfyaMkononi.app platform are designed exclusively for non-emergency, routine telemedicine consultations. If you or someone you are assisting is experiencing a medical emergency, acute trauma, severe chest pain, breathing difficulty, uncontrollable bleeding, loss of consciousness, poisoning, or any life-threatening condition, DO NOT USE THIS PLATFORM. You must immediately contact appropriate local emergency services or present directly to the nearest hospital casualty or emergency healthcare facility in Kenya.

GOOGLE PLAY HEALTH APPS DISCLAIMER: NOT A MEDICAL DEVICE

The AfyaMkononi mobile application and AfyaMkononi.app software platform do not constitute a medical device under Kenyan law or international medical software classifications. The software does not independently examine, diagnose, treat, cure, mitigate, or prevent any human disease, condition, or physical symptom. All healthcare advice, clinical diagnoses, treatment plans, and prescriptions are provided exclusively by independent, licensed healthcare professionals exercising independent clinical judgment through the platform.

1. About AfyaMkononi

AfyaMkononi is a digital health technology solution providing infrastructure that connects patients with licensed healthcare practitioners (such as registered medical doctors and clinical specialists) for remote consultations, health records exchange, electronic prescription delivery, and healthcare administration in Kenya.

Telehealth Operator: Global Health Innovations (GHI)
Technology Partner: Research and Management Consultants Ltd. (RMCL)
Platform Brand: AfyaMkononi.app
Kenyan Mobile App: AfyaMkononi
Registered Kenyan Address: Nairobi, Kenya
Contact: info@rm-consultants.asia

2. Acceptance of Terms

By downloading, installing, registering for, or using the AfyaMkononi mobile application or AfyaMkononi web portals, you represent and warrant that you have the legal power and capacity to enter into these Terms. If you do not agree to these Terms, you must not access or use the platform or mobile application.

3. Eligibility & Capacity

To create an independent Patient account or Doctor account, you must be at least 18 years of age and legally competent under the laws of the Republic of Kenya. Minors under 18 years of age may access telemedicine care solely through a verified dependent profile registered and supervised by a parent or authorized legal guardian.

4. Account Registration

You agree to provide true, accurate, current, and complete information during registration and to maintain and promptly update your account profile. You may not register under a false identity, impersonate any person, or create multiple fraudulent accounts.

5. Account Security & Credentials

You are solely responsible for maintaining the confidentiality of your one-time sign-in codes, account passwords, and device access credentials. You must immediately notify AfyaMkononi at info@rm-consultants.asia if you discover or suspect unauthorized access to your account. AfyaMkononi is not liable for losses resulting from compromised user credentials.

6. Patient and Doctor Roles

AfyaMkononi accommodates three distinct user categories:

- Patients: Individuals seeking remote medical consultations, clinical advice, second opinions, or medical management from licensed professionals;
- Doctors / Clinicians: Independent healthcare practitioners verified and authorized to conduct remote consultations in compliance with our Doctor Terms and Professional Declaration.
- Peer Navigators: Trained people who offer non-clinical peer support through the AfyaMkononi Care app after approval, under the Peer Navigator Terms they accept in the app and the Peer Navigator Privacy Notice.

7. Telemedicine Service Scope

Telemedicine involves the remote delivery of healthcare services using digital telecommunications technology. Telemedicine consultations are subject to inherent clinical limitations, including the inability to perform hands-on physical examinations, palpation, or emergency resuscitation. Treating healthcare professionals retain absolute clinical discretion to determine whether a patient’s clinical condition is suitable for remote care or requires in-person examination or hospital referral.

8. Platform Role vs. Healthcare Professional Responsibility

AfyaMkononi is a technology provider, not a medical clinic or hospital:

- AfyaMkononi does not practice medicine, nursing, or pharmacy;
- AfyaMkononi does not supervise, dictate, or interfere with clinicians’ clinical judgment;
- The clinician-patient treatment relationship is established directly between the patient and the treating doctor;
- The treating clinician is exclusively responsible for all clinical decisions, medical advice, diagnostic evaluations, referrals, and prescriptions issued during consultations.

11. Consultation Booking & Scheduling

Consultations are booked through the application based on doctor availability schedules. AfyaMkononi does not guarantee that a specific doctor will remain continuously available at all times.

12. Chat & Video Consultation Availability

Consultations may be conducted through asynchronous or real-time clinical messaging, document exchange, and—where enabled in the mobile application—live video communication sessions. Real-time video capabilities depend on reliable device hardware, camera permissions, and network connectivity. AfyaMkononi does not record consultation audio or video streams unless a specific clinical archiving feature is introduced with mandatory explicit consent.

13. Electronic Prescriptions & Clinical Records

Prescriptions generated through AfyaMkononi represent professional clinical orders authored solely by the treating doctor. Doctors are bound by Kenya Pharmacy and Poisons Board (PPB) guidelines and must not prescribe scheduled narcotics, controlled substances, or restricted medications without lawful justification. AfyaMkononi does not dispense pharmaceutical medications directly.

14. User-Provided Information & Accuracy

Patients are responsible for providing truthful, complete, and accurate descriptions of symptoms, current medications, drug allergies, and past medical history. Providing misleading or omitted clinical information severely jeopardizes telemedicine safety, and AfyaMkononi and treating clinicians disclaim liability for adverse outcomes resulting from fabricated or withheld patient history.

15. Uploaded Documents & Images

Users may upload medical records, diagnostic test results, and clinical photographs. By uploading, you warrant that you hold lawful rights to the documents. Uploaded clinical files become part of the official consultation record and are preserved in accordance with healthcare record retention obligations.

16. Prohibited Platform Conduct

Users must not under any circumstance:

- Harass, abuse, defame, or threaten healthcare practitioners or platform personnel;
- Solicit or engage in fraudulent prescription generation or drug diversion;
- Attempt to decompile, reverse engineer, intercept, or tamper with platform APIs or security controls;
- Introduce malware, automated scrapers, denial-of-service tools, or destructive code.

17. Intellectual Property Rights

All trademarks, logos, user interface designs, software architecture, databases, algorithms, and documentation of AfyaMkononi are the exclusive intellectual property of AfyaMkononi and its licensors. Users receive a revocable, non-exclusive, non-transferable license to access the applications strictly for their intended healthcare purposes.

18. Doctor-Authored Articles & Public Health Content

Doctors who author educational articles or health advisories published on the platform remain responsible for scientific accuracy. Such content must contain zero patient identifiable information and is for general health literacy only; it does not establish a clinical treatment relationship with readers.

19. Service Availability & Modifications

While we strive for high platform availability, we do not guarantee uninterrupted, error-free operations. Routine maintenance, server updates, telecom outages, and third-party infrastructure failures may occasionally impact service availability.

20. Account Suspension & Termination

AfyaMkononi reserves the right to suspend or terminate user accounts immediately upon evidence of fraud, professional misconduct, security breach, harassment, or breach of these Terms.

21. Account Deletion

Users may terminate their account at any time through our public Account Deletion Resource or by email to info@rm-consultants.asia, subject to statutory clinical record retention mandates under Kenyan health laws.

22. Grievances & Clinical Dispute Handling

Formal disputes regarding clinical care, practitioner communication, or technical failures should be submitted through our Support & Grievance Portal. AfyaMkononi investigates complaints through audited administrative reviews.

23. Privacy & Data Protection Compliance

Our collection, processing, and disclosure of personal data are governed by our Privacy Policy and Data Retention Policy, which are incorporated into these Terms by reference.

Who can see your information is set out in the Privacy Policy.

24. Changes to Terms of Service

We may modify these Terms periodically. Notice of material updates will be provided via the applications or website. Continued use of AfyaMkononi following notice constitutes binding acceptance of updated Terms.

25. Limitation of Platform Liability

To the maximum extent permitted under applicable law, AfyaMkononi provides the technology platform on an “as is” and “as available” basis. AfyaMkononi expressly disclaims liability for clinical errors, medical malpractice, diagnostic inaccuracies, or treatment failures committed by independent treating doctors. In no event shall AfyaMkononi be liable for indirect, punitive, or consequential damages.

26. Governing Law & Jurisdiction

These Terms of Service, the AfyaMkononi mobile application, and all AfyaMkononi platform operations in Kenya are governed by, construed, and enforced exclusively in accordance with the laws of the Republic of Kenya, including the Kenya Data Protection Act, 2019, the Health Act, 2017, the Digital Health Act, 2023, and the Medical Practitioners and Dentists Act (Cap 253, Laws of Kenya).

Any dispute, controversy, or claim arising out of or relating to these Terms, the AfyaMkononi mobile application, or telemedicine services delivered through AfyaMkononi shall be submitted to the exclusive jurisdiction of the competent courts of the Republic of Kenya, without prejudice to statutory patient grievance recourse before the Office of the Data Protection Commissioner (ODPC) or the Kenya Medical Practitioners and Dentists Council (KMPDC).

27. Official Contact Information

For questions or legal notices regarding these Terms of Service, please reach our administrative and legal desks:

Telehealth Operator: Global Health Innovations (GHI)
Technology Partner: Research and Management Consultants Ltd. (RMCL)
Contact: info@rm-consultants.asia
Address: Nairobi, Kenya

Document ID: AM-KE-TERMS-v2.1
Jurisdiction: Republic of Kenya (ODPC, KMPDC) | Global Health Innovations (GHI) & Research and Management Consultants Ltd. (RMCL)
Regulatory & Legal Notice
AfyaMkononi is the Kenyan patient and doctor mobile application operated by Global Health Innovations (GHI) under the AfyaMkononi.app platform name. Research and Management Consultants Ltd. (RMCL) provides agreed technology and operational services under its partnership with GHI. This document sets out governance and operational principles for the AfyaMkononi mobile applications and AfyaMkononi.app digital platform services in Kenya. Medical practitioners operating on AfyaMkononi remain subject to professional codes of ethics and licensing obligations under the Kenya Medical Practitioners and Dentists Council (KMPDC).$doc$),
('PATIENT_PRIVACY_NOTICE', '2.2', 'AfyaMkononi Privacy Policy', false, false, $doc$Official Public Document · Version 2.2 · Updated: December 8, 2026

AfyaMkononi Privacy Policy

Comprehensive disclosure of how personal and health data is processed across the AfyaMkononi mobile applications, operated by Global Health Innovations (GHI), and the AfyaMkononi.app digital health platform under Kenyan law.

Governance & Operating Structure
AfyaMkononi | Operated by Global Health Innovations (GHI)
Platform: AfyaMkononi.app | Technology Partner: Research and Management Consultants Ltd. (RMCL)
Direct Contact & Inquiries
Contact: info@rm-consultants.asia

AfyaMkononi is the Kenyan patient and doctor mobile application operated by Global Health Innovations (GHI) under the AfyaMkononi.app platform name. Research and Management Consultants Ltd. (RMCL) provides agreed technology and operational services under its partnership with GHI.

We take the protection of personal data and confidential health information with paramount seriousness. This Privacy Policy outlines what personal data we collect, why we collect it, the legal grounds upon which it is processed, who may receive or access it, how it is safeguarded, the retention schedules applied across different classes of information, and how users may exercise their legal rights under the Data Protection Act, 2019 of the Republic of Kenya, the Health Act, 2017, the Digital Health Act, 2023, and applicable Google Play Store developer requirements.

1. Who We Are & Regulatory Identity

The authoritative operating, publishing, and technology partnership structure of our service comprises:

1. Kenyan Telehealth Operator: Global Health Innovations (GHI) (Kenyan operator of AfyaMkononi and the clinical telehealth service)
2. Technology & Platform Partner: Research and Management Consultants Ltd. (RMCL) (Agreed technology, platform architecture, data, and operational partner under the RMCL–GHI partnership)
3. Digital Health Platform Brand: AfyaMkononi.app (Platform and commercial brand name; not an incorporated company or independent owner)
4. Mobile Application Brand: AfyaMkononi (Kenyan patient and doctor mobile application brand; not a separate company)
Standard Identity Statement: “AfyaMkononi is the Kenyan patient and doctor mobile application operated by Global Health Innovations (GHI) under the AfyaMkononi.app platform name. Research and Management Consultants Ltd. (RMCL) provides agreed technology and operational services under its partnership with GHI.”
Registered Kenyan Address: Nairobi, Kenya
Primary Regulatory Jurisdiction: Republic of Kenya
Contact: info@rm-consultants.asia

Data Controller & Processor Allocation: Global Health Innovations (GHI) acts as the primary Data Controller under the Kenya Data Protection Act, 2019 for the telehealth operations, clinical service delivery, healthcare compliance, and regulatory governance to the Office of the Data Protection Commissioner (ODPC). Research and Management Consultants Ltd. (RMCL) acts as the Data Processor and technology partner providing cloud infrastructure, database hosting, application maintenance, and technical security controls under its partnership agreement with GHI. Independent licensed physicians registered with the Kenya Medical Practitioners and Dentists Council (KMPDC) act as independent data controllers for clinical decisions, diagnoses, and medical advice issued during consultations.

2. Scope of This Privacy Policy

This Privacy Policy governs the processing of personal and health data across all touchpoints of the AfyaMkononi ecosystem:

- The AfyaMkononi Patient Android Application;
- The AfyaMkononi Care Android Application;
- The AfyaMkononi.app Doctor Web Portal;
- The AfyaMkononi.app Administrative Operations Portal;
- The AfyaMkononi.app Public Website (https://afyamkononi.app);
- All patient and clinician onboarding, identity verification, telemedicine consultations, support correspondence, and grievance resolution workflows in Kenya.

Note: External third-party services linked from or integrated into our platform (such as external telecom networks) operate under their respective privacy policies.

How we handle Peer Navigators’ own data is set out in the Peer Navigator Privacy Notice.

3. Personal Data We Collect

To deliver secure, reliable digital health and telemedicine services, AfyaMkononi collects distinct categories of personal data. We adhere strictly to the principle of data minimisation, collecting only information necessary for authorized healthcare and platform purposes.

3.1 Account and Identity Information

When registering an account as a Patient, Doctor or Peer Navigator, we collect: full name, email address (verified with a one-time code), mobile telephone number, unique account identifier, role designation (Patient, Doctor, Peer Navigator, Guardian, Administrator), date of birth (where required for clinical safety or legal capacity), biological sex/gender (only where clinically or operationally necessary), and optional profile photograph.

3.2 Patient Health and Clinical Data

In the course of booking consultations and interacting with healthcare professionals, we process sensitive health information voluntarily provided by the patient or generated by the treating clinician:

- Medical complaint, primary symptoms, and reason for consultation;
- Medical history, allergies, existing chronic conditions, and current medications voluntarily shared;
- Uploaded clinical documents, lab reports, diagnostic images, and referral letters;
- Clinical consultation messages exchanged between patient and treating doctor;
- Electronic prescriptions (Rx), clinical consultation summaries, and medical instructions generated by the clinician;
- Appointment scheduling information, follow-up recommendations, and consultation status.

AfyaMkononi does not collect universal or unsolicited medical dossiers; clinical data processing is strictly tethered to the consultation relationship established by the user.

3.3 Doctor Professional and Licensing Information

For healthcare practitioners applying to practice on the platform, we collect: full professional name, professional registration and license number, licensing authority information (such as Kenya Medical Practitioners and Dentists Council - KMPDC), medical specialty, clinical qualifications, years of experience, submitted practicing certificates, hospital/clinic affiliations, and account verification status.

Verification Notice: Professional credential verification is conducted through a structured internal verification process by AfyaMkononi administrative and medical compliance personnel against official documentation and published statutory registers prior to practitioner activation. AfyaMkononi does not claim automated real-time statutory database integration.

3.4 Consultation Metadata and Clinical Communication

During telemedicine sessions, the system records operational consultation metadata: appointment timestamps, consultation modality (chat or video when operational), session duration, message delivery timestamps, attachment access logs, prescription download timestamps, and read/acknowledgement indicators.

Technical acknowledgement timestamps confirm solely that a message or document was transmitted and displayed on the recipient device; they do not infer clinical comprehension.

3.5 Temporary Consultation Trace Data (5-Day Rule)

To monitor real-time system performance, prevent communication failures, and resolve connection errors, AfyaMkononi creates a temporary structured consultation trace containing ephemeral operational events: consultation opened, chat room joined, message delivery accepted/rejected, notification dispatch event, document access attempt, prescription view event, and session closure.

Important Distinction Regarding the 5-Day Temporary Trace

1. Default Lifetime: The temporary operational trace is automatically purged after five (5) calendar days, unless preserved under a documented grievance investigation, security incident review, or statutory legal hold.

2. No Raw Chat Duplication: Raw clinical chat bodies, medical attachments, and prescription texts are never duplicated into this temporary operational trace.

3. Scope Limitation: The 5-day expiration applies strictly to the ephemeral operational telemetry trace. It does not mean or cause the underlying clinical record, consultation summary, chat history, or prescription to be deleted after 5 days.

3.6 Technical, Device & Security Telemetry

When accessing AfyaMkononi services, our infrastructure logs technical telemetry necessary for platform security, fraud prevention, and rate-limiting: client IP address, session identifiers (never the session tokens themselves), device operating system and version, application build version, request timestamps, and security audit records (such as failed authentication attempts). We do not collect continuous background GPS coordinates.

3.7 Support Correspondence & Grievance Records

If you contact our support desk or file a clinical grievance, we retain: complaint descriptions, submitted screenshots, support correspondence, ticket status, administrative findings, and resolution records to ensure quality of care and compliance with statutory recordkeeping obligations.

4. How We Collect Your Information

Personal and clinical data are collected through legitimate, transparent channels:

- Directly from you: When you register an account, complete your medical profile, book a doctor, send messages, or upload documents;
- From healthcare professionals: When a treating doctor creates consultation summaries, issues prescriptions, or updates clinical notes;
- Automatically via service operations: System telemetry, session management, and rate-limiting records created as you use the apps;
- From communication partners: Delivery status receipts from email and notification services.

5. Purposes & Lawful Bases of Processing

Under the Kenya Data Protection Act, 2019 (Section 30), AfyaMkononi processes personal data strictly under valid lawful bases:

Processing Purpose | Categories of Data | Lawful Basis (KDPA 2019)
Account creation, authentication, role access | Account and identity data, phone number | Performance of Contract
Conducting telemedicine consultations & clinical chat | Health data, messages, attachments, prescriptions | Explicit Consent & Provision of Healthcare
Doctor professional credential verification | Doctor license, qualifications, KMPDC data | Legal Obligation & Legitimate Interest
Platform security, rate limiting, abuse prevention | IP address, session logs, audit traces | Legitimate Interest & Security Compliance
Investigating patient grievances & clinical complaints | Consultation history, trace, complaint records | Legal Obligation & Protection of Vital Interests

Zero Commercial Sale: AfyaMkononi never sells, rents, monetizes, or trades patient data or health information to third-party advertisers, data brokers, or commercial sponsors under any circumstances.

6. Special Category Health Data & Patient Consent

Health data is classified as Sensitive Personal Data under Section 44 of the Kenya Data Protection Act and is subject to stringent confidentiality obligations under the Kenya Health Act, 2017 and Digital Health Act, 2023.

AfyaMkononi processes patient health data exclusively for authorized medical consultation and platform-continuity purposes based on your explicit, informed consent obtained prior to receiving care. Patients execute our dedicated Patient Telemedicine and Data Consent during onboarding.

Note: While consent is the primary basis for telemedicine care, other lawful grounds (such as statutory legal holds, public health mandates, or medical defense against malpractice complaints) may apply to specific retention requirements as authorized by law.

7. Who Can See Your Information

Access to personal and clinical data is governed by role-based access controls and the principle of least privilege. This is who can see what about a patient:

Who | What they can see | When
You (the patient) | Your profile, appointments, consultation messages, uploaded documents, prescriptions and consultation history, and the dependent profiles you manage. | While your account is active.
The doctor you book | Your name, the reason for consultation you give, the documents you upload for that consultation, and your messages and video call with them. | From booking. The consultation then stays in that doctor’s own consultation history.
That doctor, for continuity of care | A summary of your earlier AfyaMkononi consultations, including those with other doctors: date, doctor and specialty, presenting problem, clinical notes, prescription and uploaded documents. Not the messages of those consultations. | From 15 minutes before your consultation starts until 24 hours after it ends. Every view is recorded in an audit log.
Other doctors | Nothing about you. | Unless you book a consultation with them.
Peer Navigators you ask for support | Your first name and initial, an age range, and what you write to them. Never your contact details, consultations or medical records. | During the support sessions you request.
Doctors answering anonymous health questions | The question and its category. Never your name or account. | When they answer.
Authorized AfyaMkononi administrators | Only what a specific task needs: doctor or Peer Navigator verification, grievance investigation, security, account deletion or legal compliance (see section 8). | Each access is individually attributed and recorded in audit logs.
Service providers | Hosting, email, notification and video providers process data only on our instructions, under data processing agreements, never for their own purposes. | While providing the service.
Authorities | Only what valid, enforceable legal process requires. | When compelled by a court order or statutory regulatory inquiry.

What patients see about doctors

Patients see a doctor’s name, profile photo, KMPDC licence number and licensing authority, specialty, years of experience, current hospital, qualifications, verification status and whether they are on duty. Doctors’ email addresses and phone numbers are never shown to patients, and AfyaMkononi does not publish ratings or reviews of doctors.

What patients see about Peer Navigators

Patients see a Peer Navigator’s name, county, organisation, profile text and available times, never their email address or phone number. How we handle Peer Navigators’ own data is set out in the Peer Navigator Privacy Notice.

8. Administrative Access & Audit Controls

AfyaMkononi administrative personnel do not have unrestricted or unmonitored access to patient records. Administrative access to consultation data is limited to authorized compliance, clinical governance, and security personnel, and is permitted only under predefined operational circumstances:

- Investigating a formal patient or doctor grievance;
- Investigating suspected security compromise or fraud;
- Manual verification of doctor credentials and medical council registrations;
- Executing verified account-deletion requests;
- Complying with binding statutory or regulatory orders.

Every administrative access event is attributable to an individually authenticated administrator account and recorded in immutable, timestamped security audit logs.

9. Third-Party Service Providers & Sub-Processors

We partner with enterprise technology vendors to deliver platform infrastructure. Each vendor is subject to data processing agreements enforcing confidentiality and security safeguards:

DigitalOcean (Cloud Hosting): Virtual servers that run the AfyaMkononi platform, its database and its encrypted file storage.
Cloudflare (Network Security): Encrypted (HTTPS) connections to our websites and services pass through Cloudflare, which delivers them and protects them against attacks and abuse.
Communication Services (Resend, Google Firebase Cloud Messaging): Transactional email (Resend) and push notifications (Firebase Cloud Messaging) for sign-in codes, password resets and service notifications.
Real-Time Media Providers (e.g. Agora - Conditional): Where live video consultations are enabled in the mobile application, encrypted real-time audio/video communication sessions are routed through licensed media infrastructure. (Note: Audio/video calls are not recorded by AfyaMkononi).

10. International Data Transfers & Safeguards

Certain cloud infrastructure, database servers, and communication processors may operate in secure data centres located outside the Republic of Kenya.

In compliance with Part VI of the Kenya Data Protection Act, 2019 and the Data Protection (General) Regulations, 2021, any cross-border transfer of personal or health data is executed only under verified safeguards: processing contracts containing standard contractual clauses, proof of appropriate technical and organizational safeguards by the recipient entity, and adherence to Kenyan health data sovereignty standards.

11. Data Security Controls & Safeguards

AfyaMkononi implements comprehensive administrative, physical, and technical controls to safeguard personal and health data:

- Transport Security: All client-server communication is encrypted using modern TLS (HTTPS) with cryptographic cipher suites;
- Authentication & Session Tokens: Secure token-based session handling with short-lived access credentials;
- Granular Authorization: Application-level and database-level row access controls ensuring data isolation between practitioners and patients;
- Secure Object Storage: Clinical attachments and images encrypted (AES-256-GCM) before they are written and kept in private, access-controlled server storage, accessible only through signed, time-limited URLs;
- Encryption at Rest: Database volumes and file storage protected with industry-standard AES-256 encryption;
- Audit Logging & Anomaly Detection: Centralized security event monitoring, rate-limiting against automated abuse, and defense-in-depth perimeter filters.

While we enforce rigorous security controls, no internet-based service can warrant absolute invulnerability. Users are responsible for safeguarding their login credentials and mobile devices.

12. Communications & Transport Protection (No False E2EE Claim)

We believe in transparent, accurate technical disclosures:

AfyaMkononi protects all consultation messages, clinical uploads, and telemedicine records in transit using encrypted transport protocols (TLS/HTTPS). Stored communications are protected by strict access control mechanisms, encryption at rest, and audit logging on AfyaMkononi cloud servers.

Clarity on Encryption Architecture: AfyaMkononi does not claim full end-to-end encryption (E2EE) where only endpoint devices hold cryptographic keys. Because AfyaMkononi must lawfully preserve clinical consultation records, generate authoritative electronic prescriptions, enable patient access to medical history across devices, and permit administrative review during formal medical grievances, consultation messages are stored securely within the managed application infrastructure.

13. Data Retention Principles

Different classes of data are retained for distinct durations based on clinical necessity, contractual commitments, statutory requirements, and security governance:

- Temporary Operational Trace: 5 calendar days by default;
- Account Profile Information: Maintained for the active lifetime of the account plus statutory post-closure compliance;
- Clinical Consultation Records & Prescriptions: Retained in accordance with Kenyan medical record retention standards and legal defense periods;

For complete retention schedules and legal hold criteria, please consult our dedicated Data Retention and Deletion Policy.

14. Account & Personal Data Deletion

In full compliance with Google Play Developer Policies and Section 40 of the Kenya Data Protection Act, 2019, Global Health Innovations (GHI) and Research and Management Consultants Ltd. (RMCL) provide clear, accessible pathways for all users of the AfyaMkononi Patient and Care applications to request account deletion and erasure of their personal data:

- Email Pathway: Write to info@rm-consultants.asia from the email address registered on your account;
- Public Web Pathway: Visit our dedicated, publicly accessible Account Deletion Page to submit a verified deletion request using your registered email address and mobile number, without needing access to the app.

Certain clinical consultation records and prescription histories must be retained following account deletion where mandated by Kenyan medical recordkeeping laws (KMPDC standards) or active grievance holds. Retained records are restricted under strict administrative controls and are never used for commercial or operational marketing purposes.

15. Your Data Subject Rights Under Kenyan Law

Pursuant to Part IV of the Kenya Data Protection Act, 2019, data subjects enjoy recognized legal rights regarding their personal data:

1. Right to Be InformedTo be informed of the use to which personal data is put and the identity of processors.
2. Right of AccessTo access personal data and clinical history in custody of AfyaMkononi.
3. Right to Correction / RectificationTo request correction of false, misleading, incomplete, or outdated personal data.
4. Right to Deletion / ErasureTo request deletion of data that is no longer authorized or lawfully necessary.
5. Right to ObjectTo object to processing of all or part of your personal data on legitimate grounds.
6. Right to RestrictionTo request restriction of processing under specified statutory circumstances.
7. Right to Data PortabilityTo receive personal data in a structured, commonly used, and machine-readable format.
8. Right to Withdraw ConsentTo withdraw consent where processing is founded strictly on consent.

To exercise any of these rights, please submit a written request to info@rm-consultants.asia. Requests are verified and processed in accordance with statutory response timelines.

16. Children & Dependent Profiles

Telemedicine consultations for minors (individuals under the age of 18) may only be scheduled and conducted through authorized Dependent Profiles created and managed by a verified parent or legal guardian.

AfyaMkononi does not permit unrestricted, unverified self-registration of minor accounts without parental or guardian oversight. The guardian confirms legal authority to act on behalf of the minor and authorizes the medical consultation.

17. Cookies & Platform Session Telemetry

The AfyaMkononi.app web portals (Doctor and Admin) use essential session cookies and local storage strictly required for:

- Authentication and secure account session persistence;
- Cross-Site Request Forgery (CSRF) protection;
- User language selection preferences;
- Security defense-in-depth and rate limiting.

We do not deploy third-party commercial advertising trackers or cross-site behavioral retargeting cookies.

The public website sets no cookies; see the Cookie Policy.

18. Changes to This Privacy Policy

We may update this Privacy Policy periodically to reflect technological enhancements, operational changes, regulatory guidance from the ODPC, or evolving legal requirements.

Material revisions will be announced via in-app notifications, email announcements, or prominent website alerts prior to becoming effective. Updated versions will display an incremented version number and updated effective date. Continued use of AfyaMkononi following notice constitutes acknowledgement of the updated terms.

19. Privacy Contacts & Regulatory Recourse

For inquiries, data-subject rights requests, or concerns regarding your personal data, please contact the Data Protection Office:

Telehealth Operator: Global Health Innovations (GHI)
Technology Partner: Research and Management Consultants Ltd. (RMCL)
Contact: info@rm-consultants.asia
Physical Address: Nairobi, Kenya
Escalation to the Statutory Data Protection Authority:

If you believe your privacy rights under the Kenya Data Protection Act, 2019 have not been satisfactorily resolved through our internal Data Protection Office, you have the statutory right to lodge a formal complaint with the:

Office of the Data Protection Commissioner (ODPC) Kenya

For current complaints submission forms, statutory guidelines, and verified regulatory channels, please refer directly to the official ODPC website:

Official ODPC Portal (https://www.odpc.go.ke) →

Document ID: AM-KE-PRIVACY-v2.2
Jurisdiction: Republic of Kenya (ODPC, KMPDC) | Global Health Innovations (GHI) & Research and Management Consultants Ltd. (RMCL)
Regulatory & Legal Notice
AfyaMkononi is the Kenyan patient and doctor mobile application operated by Global Health Innovations (GHI) under the AfyaMkononi.app platform name. Research and Management Consultants Ltd. (RMCL) provides agreed technology and operational services under its partnership with GHI. This document sets out governance and operational principles for the AfyaMkononi mobile applications and AfyaMkononi.app digital platform services in Kenya. Medical practitioners operating on AfyaMkononi remain subject to professional codes of ethics and licensing obligations under the Kenya Medical Practitioners and Dentists Council (KMPDC).$doc$),
('PATIENT_DATA_SHARING_CONSENT', '2.2', 'Patient Telemedicine and Health Data Consent', false, false, $doc$Official Public Document · Version 2.2 · Updated: December 8, 2026

Patient Telemedicine and Health Data Consent

Informed medical consent agreement detailing the nature, risks, limitations, and data-processing authorizations for telemedicine consultations on the AfyaMkononi mobile applications (operated by Global Health Innovations (GHI)).

Governance & Operating Structure
AfyaMkononi | Operated by Global Health Innovations (GHI)
Platform: AfyaMkononi.app | Technology Partner: Research and Management Consultants Ltd. (RMCL)
Direct Contact & Inquiries
Contact: info@rm-consultants.asia

AfyaMkononi is the Kenyan patient and doctor mobile application operated by Global Health Innovations (GHI) under the AfyaMkononi.app platform name. Research and Management Consultants Ltd. (RMCL) provides agreed technology and operational services under its partnership with GHI.

This Patient Telemedicine and Data Consent (“Consent Agreement”) is a dedicated informed medical consent document. It ensures that patients (and parents or legal guardians acting on behalf of dependent minors) fully understand the nature, scope, clinical benefits, and technical limitations of remote telemedicine consultations, and authorizes the processing of sensitive medical information strictly necessary to deliver digital healthcare services on AfyaMkononi.

Informed Consent Requirement Under Kenyan Law

Under the Kenya Health Act, 2017, the Digital Health Act, 2023, and the Kenya Data Protection Act, 2019, informed consent must be given freely, prior to medical consultation, without bundled coercion. This document is presented clearly prior to consultation booking.

1. What Telemedicine Means on AfyaMkononi

Telemedicine on the AfyaMkononi application enables you to interact remotely with a licensed, independent healthcare professional (such as a general medical practitioner or specialist doctor) without travelling to a physical clinic. Consultations occur through secure digital tools:

- Secure, encrypted real-time clinical chat messaging;
- Encrypted exchange of clinical documents, photographs, and laboratory test results;
- Transmission of electronic prescriptions (Rx) and consultation discharge summaries;
- Real-time live video consultation sessions where enabled in the mobile application.

2. Nature & Clinical Limitations of Remote Care

You understand and acknowledge that telemedicine has distinct clinical limitations compared to an in-person physical consultation:

- No Hands-on Physical Examination: The treating clinician cannot physically auscultate your lungs or heart, palpate your abdomen, examine your inner ear with an otoscope, or measure biometric vitals directly;
- Technological Dependences: Image quality, video resolution, camera angles, lighting conditions, or internet lag may affect the clinician’s visual assessment;
- Incomplete Information Risks: Diagnoses and medical advice depend heavily on the accuracy and completeness of the history and symptoms you convey;
- Potential Need for In-Person Transition: If the doctor determines that your condition cannot be evaluated safely via telemedicine, the doctor has a professional obligation to advise immediate in-person evaluation, laboratory testing, or hospital referral.

3. Patient Responsibilities & Truthful Disclosure

To ensure patient safety, you agree to:

- Provide a complete, truthful, and accurate medical history, including existing chronic diseases, past surgeries, and allergies;
- Disclose all current prescription drugs, over-the-counter medications, and herbal supplements you are consuming;
- Ask clarifying questions if you do not fully understand medical instructions or prescription dosages;
- Seek immediate in-person emergency care if your symptoms worsen suddenly;
- Never share your AfyaMkononi account credentials or allow third parties to consult under your identity.

4. Consent to Clinical Communications

You give explicit consent to communicate with your assigned healthcare professional through authorized AfyaMkononi application channels (in-app chat, secure document transfer, and live video when activated). You agree that clinical advice delivered through these channels constitutes formal professional medical communication.

5. Consent to Health Data Processing

Pursuant to Section 44 of the Kenya Data Protection Act, 2019 and the Digital Health Act, 2023, you explicitly authorize AfyaMkononi to collect, store, and process your sensitive health data strictly for delivering telemedicine care:

- Your stated medical complaints, symptom timelines, and consultation reasons;
- Consultation messages, medical summaries, and clinical advice;
- Diagnostic laboratory reports, radiology images, and medical photographs you provide;
- Electronic prescriptions and medication plans authored by your doctor;
- Supporting operational timestamps necessary to ensure clinical continuity.

6. Consultation History & Care Continuity

You understand and agree that your consultation records, chat history, clinical summaries, and prescriptions are retained within your patient account profile. This ensures clinical care continuity, enables you to access prescriptions across consultations, and maintains an authoritative medical record required by Kenyan medical standards.

7. Temporary Consultation Trace (5-Day Rule)

AfyaMkononi records an ephemeral technical trace of operational events during each consultation (e.g., room entry, message delivery acknowledgement, document opening).

This temporary trace is automatically deleted after five (5) days, unless preserved under an active grievance, security investigation, or statutory legal hold. This 5-day rule applies exclusively to the technical trace; your underlying clinical consultation records and prescriptions remain preserved in your medical profile.

8. Who Can See Your Information

You understand who can see your information:

- The doctor you book: your name, the reason for consultation you give, the documents you upload for that consultation, and your messages and video call with them;
- That doctor, for continuity of care: from 15 minutes before your consultation until 24 hours after it ends, a summary of your earlier AfyaMkononi consultations, including those with other doctors (date, doctor and specialty, presenting problem, clinical notes, prescription and documents, but not their messages). Every view is recorded in an audit log;
- Other doctors: nothing, unless you book a consultation with them;
- Peer Navigators you ask for support: only your first name and initial, an age range and what you write to them;
- Doctors answering anonymous health questions: the question only, never your name or account.

The full list, including administrators and service providers, is in the Privacy Policy.

9. Administrative Access & Quality Oversight

Authorized AfyaMkononi administrative personnel may access consultation records only under defined governance protocols: investigating formal clinical complaints, investigating fraud or security incidents, and complying with statutory court orders. All access events are strictly logged and audited.

10. Uploaded Documents & Prescriptions

You acknowledge that files and images you upload become an integral component of your permanent consultation record. Treating doctors evaluate these files under clinical discretion. Prescriptions issued are digital medical orders authored solely by the treating doctor.

11. Video Consultations & Recording Policy

Where live video consultations are active, encrypted real-time audio/video streams are established through licensed communications infrastructure (such as Agora).

AfyaMkononi does NOT record, archive, or listen to audio or video consultation sessions. If any future clinical recording feature is introduced, it will require separate, explicit, mandatory affirmative consent.

12. Email & App Notifications

You consent to receive email and in-app notifications regarding sign-in codes, consultation booking confirmations and reminders, and doctor arrival alerts. AfyaMkononi does not transmit sensitive clinical summaries or confidential diagnoses via unencrypted plain email.

13. Technology Risks & Network Interruptions

You acknowledge that telemedicine inherently relies on telecommunications networks, mobile operating systems, and electrical infrastructure. Risks include temporary connection loss, delayed messages, and video pixelation. If a technical disconnection occurs during a consultation, the platform provides automated reconnection paths.

14. Emergency Care Limitations

Emergency Acknowledgement

You explicitly acknowledge that AfyaMkononi is NOT equipped, staffed, or authorized as an emergency medical response service. For acute, urgent, or life-threatening symptoms, you agree to immediately present to the nearest hospital casualty department or contact local emergency medical services.

15. Withdrawal of Consent & Consequences

You have the legal right under the Kenya Data Protection Act to withdraw this consent at any time by contacting info@rm-consultants.asia or requesting account deletion. You acknowledge that:

- Withdrawal prevents AfyaMkononi from providing future telemedicine consultations;
- Withdrawal does not invalidate lawful processing and care delivered prior to withdrawal;
- Withdrawal does not require the immediate destruction of historical medical records that clinicians and healthcare facilities are legally mandated to retain under Kenyan healthcare laws.

16. Dependents, Minors & Guardianship

Where this consent is accepted by a parent or legal guardian on behalf of a minor or dependent, the guardian solemnly confirms their lawful legal authority to authorize medical care and data processing for the minor under the laws of Kenya.

17. Patient Confirmation & Acceptance Record

When you create your account, you will be asked to provide an affirmative, un-coerced confirmation by ticking the dedicated consent checkbox in the mobile application. Your account is not created without it.

Exact Patient Attestation Declaration

“I confirm that I have read, understood, and agreed to this Patient Telemedicine and Data Consent. I understand the nature, risks, and limitations of remote healthcare consultations. I hereby consent to receive telemedicine services through AfyaMkononi, operated by Global Health Innovations (GHI) under the AfyaMkononi.app platform, and authorize the collection and processing of health information necessary to provide those services, subject to applicable Kenyan law.”

Technical Acceptance Audit Record:
When accepted in the application, the backend securely records:

- User ID
- Document Identifier: AM-KE-PATIENT-CONSENT-v2.2
- Document Cryptographic SHA-256 Hash
- UTC Server Timestamp

Document ID: AM-KE-PATIENT-CONSENT-v2.2
Jurisdiction: Republic of Kenya (ODPC, KMPDC) | Global Health Innovations (GHI) & Research and Management Consultants Ltd. (RMCL)
Regulatory & Legal Notice
AfyaMkononi is the Kenyan patient and doctor mobile application operated by Global Health Innovations (GHI) under the AfyaMkononi.app platform name. Research and Management Consultants Ltd. (RMCL) provides agreed technology and operational services under its partnership with GHI. This document sets out governance and operational principles for the AfyaMkononi mobile applications and AfyaMkononi.app digital platform services in Kenya. Medical practitioners operating on AfyaMkononi remain subject to professional codes of ethics and licensing obligations under the Kenya Medical Practitioners and Dentists Council (KMPDC).$doc$)
-- A version kept by a rollback because someone accepted it is the same
-- text; it is made current again below.
ON CONFLICT (document_type, version) DO NOTHING;

UPDATE legal_documents
   SET is_current = false
 WHERE is_current
   AND document_type IN ('PATIENT_TERMS', 'PATIENT_PRIVACY_NOTICE',
                         'PATIENT_DATA_SHARING_CONSENT', 'PATIENT_DATA_RIGHTS');

UPDATE legal_documents d
   SET is_current = true
  FROM (VALUES ('PATIENT_TERMS', '2.1'),
               ('PATIENT_PRIVACY_NOTICE', '2.2'),
               ('PATIENT_DATA_SHARING_CONSENT', '2.2')) AS website(document_type, version)
 WHERE d.document_type::text = website.document_type
   AND d.version = website.version;
