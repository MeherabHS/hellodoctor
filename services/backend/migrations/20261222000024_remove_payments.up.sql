-- Removes the payment integration (product owner, 2026-12-04: "remove
-- payment integration from the full source code", database included).
-- Consultations are free and every booking is CONFIRMED at once, as
-- production already ran with FINANCIAL_MODULE_MODE=deferred.
--
-- Historical reconciliation is not automated here (AGENTS.md): if any
-- record still carries money or an unfinished payment state, this migration
-- refuses to run so the operator can review it first. A deferred-mode
-- database has none of these.
DO $$
DECLARE
    v_problems TEXT := '';
    v_count BIGINT;
BEGIN
    SELECT count(*) INTO v_count FROM transactions;
    IF v_count > 0 THEN v_problems := v_problems || format(' transactions=%s', v_count); END IF;
    SELECT count(*) INTO v_count FROM doctor_wallets
     WHERE lifetime_gross <> 0 OR lifetime_fee_withheld <> 0 OR lifetime_net <> 0 OR pending_disbursement <> 0;
    IF v_count > 0 THEN v_problems := v_problems || format(' non_zero_wallets=%s', v_count); END IF;
    SELECT count(*) INTO v_count FROM disbursement_items;
    IF v_count > 0 THEN v_problems := v_problems || format(' disbursement_items=%s', v_count); END IF;
    SELECT count(*) INTO v_count FROM financial_refund_requests;
    IF v_count > 0 THEN v_problems := v_problems || format(' refund_requests=%s', v_count); END IF;
    SELECT count(*) INTO v_count FROM financial_adjustments;
    IF v_count > 0 THEN v_problems := v_problems || format(' financial_adjustments=%s', v_count); END IF;
    SELECT count(*) INTO v_count FROM monthly_payout_statements;
    IF v_count > 0 THEN v_problems := v_problems || format(' payout_statements=%s', v_count); END IF;
    SELECT count(*) INTO v_count FROM appointments WHERE status IN ('PENDING_PAYMENT', 'REFUNDED');
    IF v_count > 0 THEN v_problems := v_problems || format(' payment_state_appointments=%s', v_count); END IF;
    SELECT count(*) INTO v_count FROM doctor_schedule_slots WHERE status = 'LOCKED_IN_PAYMENT';
    IF v_count > 0 THEN v_problems := v_problems || format(' payment_locked_slots=%s', v_count); END IF;
    SELECT count(*) INTO v_count FROM grievance_reports WHERE status IN ('REFUND_APPROVED', 'REFUNDED');
    IF v_count > 0 THEN v_problems := v_problems || format(' refund_grievances=%s', v_count); END IF;
    IF v_problems <> '' THEN
        RAISE EXCEPTION 'Payment removal needs a reviewed reconciliation first:%', v_problems
            USING ERRCODE = 'object_not_in_prerequisite_state';
    END IF;
END $$;

-- 1. Policies that read the dropped columns or the dropped payment states.
DROP POLICY appointment_clinical_intake_payment_expiry_cleanup ON appointment_clinical_intake;
DROP POLICY appointment_clinical_intake_payment_expiry_select ON appointment_clinical_intake;
DROP POLICY prescription_intake_documents_payment_expiry_cleanup ON prescription_intake_documents;
DROP POLICY prescription_intake_documents_payment_expiry_select ON prescription_intake_documents;
DROP POLICY intake_document_patient_remove ON prescription_intake_documents;
CREATE POLICY intake_document_patient_remove ON prescription_intake_documents
    AS RESTRICTIVE FOR DELETE TO hellodoctor_api USING (
    current_setting('app.current_role', true) = 'PATIENT'
    AND fn_patient_profile_owned_by_caller(patient_id, NULLIF(current_setting('app.current_user_id', true), '')::uuid)
    AND EXISTS (
        SELECT 1 FROM appointments a
        WHERE a.id = prescription_intake_documents.appointment_id
          AND a.status IN ('CONFIRMED', 'WAITING', 'IN_CONSULTATION')
    )
);

-- 2. The public directory without fees. Two policies read the view, so they
--    are recreated unchanged around it.
DROP POLICY doctor_articles_published_read ON doctor_articles;
DROP POLICY peer_referrals_insert ON peer_referrals;
DROP VIEW doctor_public_directory;
CREATE VIEW doctor_public_directory WITH (security_barrier=true) AS
 SELECT d.id,d.full_name,d.license_number,d.license_authority,d.license_country,
 d.primary_specialty,d.experience_years,d.current_hospital,d.qualifications,
 d.is_on_duty,d.is_verified,
 d.professional_verification_status,d.created_at,d.updated_at,u.is_active AS account_active,
 d.profile_picture_size_bytes,d.profile_picture_updated_at
 FROM doctor_profiles d JOIN users u ON u.id=d.user_id
 WHERE d.deleted_at IS NULL AND u.deleted_at IS NULL AND (u.is_active OR current_setting('app.current_role',true)='ADMIN')
 ;
GRANT SELECT ON doctor_public_directory TO hellodoctor_api;
CREATE POLICY doctor_articles_published_read ON doctor_articles FOR SELECT USING (
    status='PUBLISHED' AND current_setting('app.current_role',true) IN ('PATIENT','DOCTOR','ADMIN')
    AND EXISTS (SELECT 1 FROM doctor_public_directory d WHERE d.id=author_id
      AND d.professional_verification_status='VERIFIED' AND d.account_active)
);
CREATE POLICY peer_referrals_insert ON peer_referrals FOR INSERT TO hellodoctor_api WITH CHECK (
    current_setting('app.current_role', true) = 'PEER'
    AND peer_user_id = NULLIF(current_setting('app.current_user_id', true), '')::uuid
    AND EXISTS (SELECT 1 FROM peer_requests r
                 WHERE r.id = peer_referrals.request_id
                   AND r.peer_user_id = peer_referrals.peer_user_id
                   AND r.peer_id = peer_referrals.peer_id
                   AND r.patient_id = peer_referrals.patient_id
                   AND r.patient_user_id = peer_referrals.patient_user_id
                   AND r.status IN ('ACCEPTED', 'COMPLETED'))
    AND EXISTS (SELECT 1 FROM doctor_public_directory d
                 WHERE d.id = peer_referrals.doctor_id
                   AND d.professional_verification_status = 'VERIFIED'
                   AND d.account_active));

-- 3. Completion without settlement: the same eligibility checks and locks,
--    minus the transaction lookup and the wallet credit.
CREATE OR REPLACE FUNCTION doctor_complete_consultation(p_appointment UUID,p_outcome TEXT)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE appointment_row appointments%ROWTYPE;
        session_row consultation_sessions%ROWTYPE;
        actor UUID := NULLIF(current_setting('app.current_user_id',true),'')::uuid;
        completed_time TIMESTAMPTZ;
BEGIN
    IF current_setting('app.current_role',true) <> 'DOCTOR' OR actor IS NULL THEN RETURN 'FORBIDDEN'; END IF;
    IF p_outcome NOT IN ('COMPLETED_WITH_RX','COMPLETED_NO_RX','REFERRED','ESCALATED') THEN RETURN 'INVALID_OUTCOME'; END IF;
    SELECT a.* INTO appointment_row FROM appointments a JOIN doctor_profiles d ON d.id=a.doctor_id WHERE a.id=p_appointment AND d.user_id=actor;
    IF NOT FOUND THEN RETURN 'NOT_FOUND'; END IF;
    IF NOT EXISTS(SELECT 1 FROM doctor_profiles d JOIN users u ON u.id=d.user_id
        WHERE d.id=appointment_row.doctor_id AND d.is_verified AND u.is_active AND u.deleted_at IS NULL) THEN RETURN 'FORBIDDEN'; END IF;

    -- Lock the authoritative rows before checking eligibility. The B4 expiry
    -- worker locks this session row before moving it to NEEDS_REVIEW, so one
    -- of the two operations wins deterministically and the loser observes the
    -- committed state.
    SELECT * INTO appointment_row FROM appointments WHERE id=p_appointment FOR UPDATE;
    SELECT * INTO session_row FROM consultation_sessions WHERE appointment_id=p_appointment FOR UPDATE;
    IF NOT FOUND THEN RETURN 'SESSION_NOT_FOUND'; END IF;

    -- Repeated completion of a genuinely completed session remains idempotent.
    IF appointment_row.status='COMPLETED' THEN
        IF session_row.status <> 'COMPLETED'::session_status_enum OR session_row.recovery_state <> 'NONE' THEN
            RETURN 'INVALID_SESSION_STATE';
        END IF;
    ELSIF session_row.status NOT IN ('INITIALIZED'::session_status_enum,'ACTIVE'::session_status_enum)
          OR session_row.recovery_state <> 'NONE' THEN
        RETURN 'INVALID_SESSION_STATE';
    END IF;

    IF appointment_row.status NOT IN ('CONFIRMED','IN_CONSULTATION','COMPLETED') THEN RETURN 'INVALID_STATE'; END IF;
    IF appointment_row.status='COMPLETED' AND appointment_row.clinical_outcome IS DISTINCT FROM p_outcome THEN RETURN 'INVALID_STATE'; END IF;
    IF appointment_row.status='COMPLETED' THEN RETURN 'ALREADY_COMPLETED'; END IF;

    completed_time := COALESCE(appointment_row.completed_at,NOW());
    UPDATE appointments SET status='COMPLETED',clinical_outcome=p_outcome,completed_at=completed_time,updated_at=NOW() WHERE id=p_appointment;
    UPDATE consultation_sessions SET status='COMPLETED',ended_at=COALESCE(ended_at,completed_time) WHERE appointment_id=p_appointment;
    RETURN 'COMPLETED';
END $$;
REVOKE ALL ON FUNCTION doctor_complete_consultation(UUID,TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION doctor_complete_consultation(UUID,TEXT) TO hellodoctor_api;

-- 4. The compliance trace no longer lists financial resources.
CREATE OR REPLACE FUNCTION public.compliance_trace(p_kind text, p_id uuid, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE actor uuid; actor_role text; target uuid; answer jsonb; event_id uuid:=gen_random_uuid();
BEGIN
 actor:=NULLIF(current_setting('app.current_user_id',true),'')::uuid;
 actor_role:=current_setting('app.current_role',true);
 IF actor_role NOT IN ('ADMIN','ADMIN') OR actor IS NULL OR NOT EXISTS(
 SELECT 1 FROM public.users WHERE id=actor AND role::text=actor_role AND is_active AND deleted_at IS NULL) THEN
  RAISE EXCEPTION 'Compliance trace not authorized' USING ERRCODE='42501';
 END IF;
 IF p_reason IS NULL OR p_kind IS NULL OR p_id IS NULL OR length(trim(p_reason)) NOT BETWEEN 8 AND 300 OR p_kind NOT IN ('USER','PATIENT','DOCTOR','APPOINTMENT','CONSULTATION') THEN
  RAISE EXCEPTION 'Stable target and investigation reason required' USING ERRCODE='22023';
 END IF;
 SELECT CASE p_kind WHEN 'USER' THEN (SELECT id FROM public.users WHERE id=p_id)
 WHEN 'PATIENT' THEN (SELECT user_id FROM public.patient_profiles WHERE id=p_id)
 WHEN 'DOCTOR' THEN (SELECT user_id FROM public.doctor_profiles WHERE id=p_id)
 WHEN 'APPOINTMENT' THEN (SELECT p.user_id FROM public.appointments a JOIN public.patient_profiles p ON p.id=a.patient_id WHERE a.id=p_id)
 WHEN 'CONSULTATION' THEN (SELECT p.user_id FROM public.consultation_sessions cs JOIN public.appointments a ON a.id=cs.appointment_id JOIN public.patient_profiles p ON p.id=a.patient_id WHERE cs.id=p_id) END INTO target;
 WITH profiles AS (SELECT id,'PATIENT' AS kind FROM public.patient_profiles WHERE user_id=target UNION ALL SELECT id,'DOCTOR' FROM public.doctor_profiles WHERE user_id=target),
 a AS (SELECT ap.* FROM public.appointments ap WHERE (p_kind IN('APPOINTMENT','CONSULTATION') AND ap.id=CASE p_kind WHEN 'APPOINTMENT' THEN p_id ELSE (SELECT appointment_id FROM public.consultation_sessions WHERE id=p_id) END)
 OR (p_kind NOT IN('APPOINTMENT','CONSULTATION') AND (ap.patient_id IN(SELECT id FROM profiles WHERE kind='PATIENT') OR ap.doctor_id IN(SELECT id FROM profiles WHERE kind='DOCTOR')))),
 resources AS (
 SELECT 'APPOINTMENT'::text kind,id FROM a UNION ALL SELECT 'CONSULTATION',id FROM public.consultation_sessions WHERE appointment_id IN(SELECT id FROM a)
 UNION SELECT kind||'_PROFILE',id FROM profiles WHERE p_kind NOT IN('APPOINTMENT','CONSULTATION')
 UNION SELECT 'USER',target WHERE target IS NOT NULL AND p_kind NOT IN('APPOINTMENT','CONSULTATION')
 UNION ALL SELECT 'PRESCRIPTION',id FROM public.prescriptions WHERE appointment_id IN(SELECT id FROM a)
 UNION ALL SELECT 'DOCUMENT',id FROM public.prescription_intake_documents WHERE appointment_id IN(SELECT id FROM a)
 UNION ALL SELECT 'CHAT',id FROM public.chat_conversations WHERE appointment_id IN(SELECT id FROM a)
 UNION ALL SELECT 'GRIEVANCE',id FROM public.grievance_reports WHERE consultation_id IN(SELECT id FROM public.consultation_sessions WHERE appointment_id IN(SELECT id FROM a))
 UNION SELECT 'NOTIFICATION',id FROM public.notifications WHERE user_id=target AND p_kind NOT IN('APPOINTMENT','CONSULTATION')
 UNION SELECT 'DEVICE',device_id FROM public.notification_device_tokens WHERE user_id=target AND p_kind NOT IN('APPOINTMENT','CONSULTATION')
 UNION SELECT 'HEALTH_QUESTION',id FROM public.health_questions WHERE author_patient_id IN(SELECT id FROM profiles WHERE kind='PATIENT') AND p_kind NOT IN('APPOINTMENT','CONSULTATION')
 UNION SELECT 'HEALTH_ANSWER',id FROM public.health_answers WHERE doctor_id IN(SELECT id FROM profiles WHERE kind='DOCTOR') AND p_kind NOT IN('APPOINTMENT','CONSULTATION')
 UNION SELECT 'AUTH_SESSION',id FROM public.auth_sessions WHERE user_id=target AND p_kind NOT IN('APPOINTMENT','CONSULTATION')
 UNION SELECT 'SYSTEM_ERROR',id FROM public.system_error_logs WHERE impacted_user_id=target AND p_kind NOT IN('APPOINTMENT','CONSULTATION')
 UNION ALL SELECT 'ARTICLE',id FROM public.doctor_articles WHERE author_id IN(SELECT id FROM profiles WHERE kind='DOCTOR') AND p_kind NOT IN('APPOINTMENT','CONSULTATION'))
 SELECT jsonb_build_object('target_user_id',target,'profiles',COALESCE((SELECT jsonb_agg(to_jsonb(p)) FROM profiles p),'[]'),
 'participants',COALESCE((SELECT jsonb_agg(jsonb_build_object('appointment_id',a.id,'patient_profile_id',a.patient_id,'patient_user_id',p.user_id,'doctor_profile_id',a.doctor_id,'doctor_user_id',d.user_id)) FROM a JOIN public.patient_profiles p ON p.id=a.patient_id JOIN public.doctor_profiles d ON d.id=a.doctor_id),'[]'),
 'resources',COALESCE((SELECT jsonb_agg(to_jsonb(r)) FROM resources r),'[]'),
 'audit_event_ids',COALESCE((SELECT jsonb_agg(e.id) FROM public.audit_events e WHERE (p_kind NOT IN('APPOINTMENT','CONSULTATION') AND e.actor_id=target) OR e.resource_id IN(SELECT id FROM resources)),'[]'),
 'result',CASE WHEN target IS NULL THEN 'NOT_FOUND' ELSE 'FOUND' END,'access_audit_id',event_id) INTO answer;
 INSERT INTO public.audit_events(id,actor_id,actor_role,action,resource_type,resource_id,result,reason,created_at)
 VALUES(event_id,actor,actor_role::public.user_role_enum,'COMPLIANCE_TRACE','TRACE_'||p_kind,p_id,CASE WHEN target IS NULL THEN 'NOT_FOUND' ELSE 'SUCCESS' END,trim(p_reason),now());
 RETURN answer;
END $function$;

-- 5. The payment tables, their trigger functions and the payment columns.
DROP TABLE monthly_statement_transactions, monthly_payout_statements,
    financial_economic_effects, financial_adjustments, financial_refund_requests,
    financial_periods, payment_events, disbursement_items, disbursement_batches,
    transactions, doctor_wallets, doctor_payout_destinations, doctor_payout_methods,
    patient_payment_methods, platform_payment_methods;
DROP FUNCTION protect_closed_adjustment_period();
DROP FUNCTION protect_disbursement_snapshot();
DROP FUNCTION protect_finalized_statement();
DROP FUNCTION protect_finalized_period();
DROP FUNCTION record_transaction_economic_effect();
DROP FUNCTION record_disbursement_economic_effect();
DROP TRIGGER appointments_hold_deadline_immutable ON appointments;
DROP FUNCTION protect_payment_hold_deadline();
ALTER TABLE appointments DROP COLUMN consultation_fee, DROP COLUMN payment_policy,
    DROP COLUMN hold_expires_at;
ALTER TABLE doctor_profiles DROP COLUMN consultation_fee_video, DROP COLUMN consultation_fee_chat;
DROP TYPE payment_policy_enum;
DROP TYPE payment_status_enum;
DROP TYPE gateway_enum;
DROP TYPE payout_method_type_enum;
-- The PENDING_PAYMENT / REFUNDED / LOCKED_IN_PAYMENT / REFUND_APPROVED enum
-- labels stay: PostgreSQL cannot remove an enum label, and the guard above
-- proves no row uses them.

-- 6. Recovery notifications no longer mention a financial step.
UPDATE notification_templates
   SET body_template = 'Admin review of your interrupted consultation is complete. No further action is required.'
 WHERE template_key = 'consultation_recovery_resolved_no_settlement' AND locale = 'en';
UPDATE notification_templates
   SET body_template = 'Ukaguzi wa Msimamizi kuhusu ushauri wako uliokatizwa umekamilika. Hakuna hatua zaidi zinazohitajika.'
 WHERE template_key = 'consultation_recovery_resolved_no_settlement' AND locale = 'sw';
