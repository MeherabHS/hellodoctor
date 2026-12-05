-- Schema-only reversal of 20261222000024_remove_payments: recreates the
-- payment types, columns, tables, triggers, policies and functions exactly as
-- they were, empty. Dropped payment data is not restored.

CREATE TYPE public.gateway_enum AS ENUM ('BKASH', 'NAGAD', 'CARD', 'MPESA', 'BANK_TRANSFER');
CREATE TYPE public.payment_policy_enum AS ENUM ('REQUIRED', 'NOT_REQUIRED');
CREATE TYPE public.payment_status_enum AS ENUM ('INITIATED', 'PAYMENT_HELD', 'SETTLED_TO_DOCTOR',
    'DISBURSED', 'REFUNDED_TO_PATIENT', 'FAILED', 'REFUND_PENDING');
CREATE TYPE public.payout_method_type_enum AS ENUM ('MPESA', 'BKASH', 'BANK_CARD', 'BANK_TRANSFER');

ALTER TABLE appointments
    ADD COLUMN consultation_fee numeric(10,2) NOT NULL DEFAULT 0
        CONSTRAINT appointments_consultation_fee_check CHECK (consultation_fee >= 0),
    ADD COLUMN hold_expires_at timestamp with time zone,
    ADD COLUMN payment_policy public.payment_policy_enum NOT NULL DEFAULT 'NOT_REQUIRED';
ALTER TABLE appointments ALTER COLUMN consultation_fee DROP DEFAULT,
    ALTER COLUMN payment_policy SET DEFAULT 'REQUIRED';
COMMENT ON COLUMN public.appointments.hold_expires_at IS 'Deadline of a PENDING_PAYMENT hold, set at booking from the configured reservation window. NULL on legacy rows: the sweep then falls back to created_at + the configured window.';
CREATE INDEX idx_appointments_pending_hold_expiry ON public.appointments USING btree (hold_expires_at, created_at) WHERE (status = 'PENDING_PAYMENT'::public.appointment_status_enum);
ALTER TABLE doctor_profiles
    ADD COLUMN consultation_fee_video numeric(10,2) NOT NULL DEFAULT 0
        CONSTRAINT doctor_profiles_consultation_fee_video_check CHECK (consultation_fee_video >= 0),
    ADD COLUMN consultation_fee_chat numeric(10,2) NOT NULL DEFAULT 0
        CONSTRAINT doctor_profiles_consultation_fee_chat_check CHECK (consultation_fee_chat >= 0);
ALTER TABLE doctor_profiles ALTER COLUMN consultation_fee_video DROP DEFAULT,
    ALTER COLUMN consultation_fee_chat DROP DEFAULT;

CREATE OR REPLACE FUNCTION public.protect_closed_adjustment_period()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
BEGIN
    PERFORM pg_advisory_xact_lock(61012, NEW.period_year * 100 + NEW.period_month);
    IF EXISTS (SELECT 1 FROM financial_periods WHERE currency=NEW.currency
        AND period_year=NEW.period_year AND period_month=NEW.period_month AND status='FINALIZED') THEN
        RAISE EXCEPTION 'Adjustments require an open financial period' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END $function$
;
CREATE OR REPLACE FUNCTION public.protect_disbursement_snapshot()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
BEGIN
    IF ROW(OLD.doctor_id, OLD.statement_id, OLD.currency, OLD.gross_amount, OLD.platform_fee,
        OLD.net_amount, OLD.adjustments, OLD.payout_destination_id, OLD.provider_code,
        OLD.provider_reference_snapshot, OLD.masked_destination_snapshot)
       IS DISTINCT FROM ROW(NEW.doctor_id, NEW.statement_id, NEW.currency, NEW.gross_amount,
        NEW.platform_fee, NEW.net_amount, NEW.adjustments, NEW.payout_destination_id,
        NEW.provider_code, NEW.provider_reference_snapshot, NEW.masked_destination_snapshot) THEN
        RAISE EXCEPTION 'Prepared disbursement snapshot is immutable' USING ERRCODE='23514';
    END IF;
    IF NEW.status IN ('PAID','CONFIRMED','DISBURSED') AND
       (NEW.gateway_reference IS NULL OR NEW.paid_at IS NULL OR NEW.provider_code='DEV_SIMULATED') THEN
        RAISE EXCEPTION 'Authoritative provider confirmation is required' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END $function$
;
CREATE OR REPLACE FUNCTION public.protect_finalized_period()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
BEGIN
    IF OLD.status='FINALIZED' THEN
        RAISE EXCEPTION 'A finalized accounting period cannot be silently changed' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END $function$
;
CREATE OR REPLACE FUNCTION public.protect_finalized_statement()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
BEGIN
    IF OLD.status='FINALIZED' THEN
        RAISE EXCEPTION 'Finalized statement is immutable' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END $function$
;
CREATE OR REPLACE FUNCTION public.protect_payment_hold_deadline()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
BEGIN
    IF NEW.hold_expires_at IS DISTINCT FROM OLD.hold_expires_at THEN
        RAISE EXCEPTION 'A booking hold deadline is immutable' USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
END $function$
;
CREATE OR REPLACE FUNCTION public.record_disbursement_economic_effect()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
BEGIN
    IF OLD.status='PAID' AND ROW(NEW.status,NEW.gateway_reference,NEW.paid_at)
        IS DISTINCT FROM ROW(OLD.status,OLD.gateway_reference,OLD.paid_at) THEN
        RAISE EXCEPTION 'Paid disbursement is final' USING ERRCODE='23514';
    END IF;
    IF NEW.status='PAID' AND OLD.status<>'PAID' THEN
        INSERT INTO public.financial_economic_effects(effect_type,business_id,disbursement_item_id,
            currency,gross_amount,platform_fee_amount,net_amount,actor_id)
        VALUES('PAYOUT_PAID',NEW.id,NEW.id,NEW.currency,NEW.gross_amount,NEW.platform_fee,NEW.net_amount,
            NULLIF(current_setting('app.current_user_id',true),'')::uuid);
    END IF;
    RETURN NEW;
END $function$
;
CREATE OR REPLACE FUNCTION public.record_transaction_economic_effect()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE economic_kind TEXT;
BEGIN
    IF OLD.appointment_id IS DISTINCT FROM NEW.appointment_id
       OR (OLD.gateway_reference IS NOT NULL AND OLD.gateway_reference IS DISTINCT FROM NEW.gateway_reference)
       OR OLD.gateway IS DISTINCT FROM NEW.gateway
       OR OLD.payment_session_id IS DISTINCT FROM NEW.payment_session_id
       OR ROW(OLD.currency,OLD.gross_amount,OLD.platform_fee_amount,OLD.net_amount)
          IS DISTINCT FROM ROW(NEW.currency,NEW.gross_amount,NEW.platform_fee_amount,NEW.net_amount) THEN
        RAISE EXCEPTION 'Payment business/provider identity is immutable' USING ERRCODE='23514';
    END IF;
    IF OLD.payment_status=NEW.payment_status THEN RETURN NEW; END IF;
    IF OLD.payment_status NOT IN ('INITIATED','FAILED') AND NEW.payment_status IN ('INITIATED','FAILED','PAYMENT_HELD') THEN
        RAISE EXCEPTION 'Confirmed payment cannot return to a payable state' USING ERRCODE='23514';
    END IF;
    economic_kind := CASE NEW.payment_status
        WHEN 'PAYMENT_HELD' THEN 'PAYMENT_CONFIRMED'
        WHEN 'SETTLED_TO_DOCTOR' THEN 'CONSULTATION_SETTLED'
        WHEN 'REFUND_PENDING' THEN 'REFUND_APPROVED'
        ELSE NULL END;
    IF economic_kind IS NOT NULL THEN
        INSERT INTO public.financial_economic_effects(effect_type,business_id,transaction_id,currency,
            gross_amount,platform_fee_amount,net_amount,actor_id)
        VALUES(economic_kind,NEW.appointment_id,NEW.id,NEW.currency,NEW.gross_amount,
            NEW.platform_fee_amount,NEW.net_amount,NULLIF(current_setting('app.current_user_id',true),'')::uuid);
    END IF;
    RETURN NEW;
END $function$
;
REVOKE ALL ON FUNCTION public.record_disbursement_economic_effect() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.record_transaction_economic_effect() FROM PUBLIC;

CREATE TRIGGER appointments_hold_deadline_immutable BEFORE UPDATE OF hold_expires_at ON public.appointments FOR EACH ROW EXECUTE FUNCTION public.protect_payment_hold_deadline();

--
-- PostgreSQL database dump
--

-- Dumped from database version 16.16 (Debian 16.16-1.pgdg13+1)
-- Dumped by pg_dump version 16.16 (Debian 16.16-1.pgdg13+1)

--
-- Name: disbursement_batches; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.disbursement_batches (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    batch_number character varying(50) NOT NULL,
    initiated_by uuid NOT NULL,
    period_start date NOT NULL,
    period_end date NOT NULL,
    total_doctors integer DEFAULT 0 NOT NULL,
    total_gross numeric(12,2) DEFAULT 0.00 NOT NULL,
    total_platform_fee numeric(12,2) DEFAULT 0.00 NOT NULL,
    total_net_disbursed numeric(12,2) DEFAULT 0.00 NOT NULL,
    status character varying(20) DEFAULT 'PENDING'::character varying NOT NULL,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    completed_at timestamp with time zone
);

ALTER TABLE ONLY public.disbursement_batches FORCE ROW LEVEL SECURITY;

--
-- Name: disbursement_items; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.disbursement_items (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    batch_id uuid NOT NULL,
    doctor_id uuid NOT NULL,
    gross_amount numeric(10,2) NOT NULL,
    platform_fee numeric(10,2) NOT NULL,
    net_amount numeric(10,2) NOT NULL,
    gateway public.gateway_enum NOT NULL,
    gateway_reference character varying(100),
    status character varying(40) DEFAULT 'PENDING'::character varying NOT NULL,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    confirmed_at timestamp with time zone,
    payout_destination_id uuid,
    currency character(3) DEFAULT 'KES'::bpchar NOT NULL,
    provider_reference_snapshot character varying(180),
    masked_destination_snapshot character varying(80),
    approved_by uuid,
    approved_at timestamp with time zone,
    paid_at timestamp with time zone,
    reconciliation_state character varying(40) DEFAULT 'NOT_REQUIRED'::character varying NOT NULL,
    statement_id uuid,
    adjustments numeric(12,2) DEFAULT 0 NOT NULL,
    provider_code character varying(40),
    CONSTRAINT disbursement_kenya_currency CHECK ((currency = 'KES'::bpchar)),
    CONSTRAINT disbursement_paid_evidence CHECK ((((status)::text <> ALL ((ARRAY['PAID'::character varying, 'CONFIRMED'::character varying, 'DISBURSED'::character varying])::text[])) OR ((paid_at IS NOT NULL) AND (gateway_reference IS NOT NULL) AND (provider_code IS NOT NULL) AND ((provider_code)::text <> 'DEV_SIMULATED'::text)))),
    CONSTRAINT statement_destination_ownership CHECK (((statement_id IS NULL) OR ((currency = 'KES'::bpchar) AND (net_amount >= (0)::numeric))))
);

ALTER TABLE ONLY public.disbursement_items FORCE ROW LEVEL SECURITY;

--
-- Name: doctor_payout_destinations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.doctor_payout_destinations (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    doctor_id uuid NOT NULL,
    provider_code character varying(40) NOT NULL,
    method_type character varying(30) NOT NULL,
    currency character(3) DEFAULT 'KES'::bpchar NOT NULL,
    provider_reference character varying(180) NOT NULL,
    masked_destination character varying(80) NOT NULL,
    binding_status character varying(30) NOT NULL,
    verification_status character varying(30) NOT NULL,
    payout_capable boolean DEFAULT false NOT NULL,
    is_primary boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    updated_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    platform_payment_method_id uuid,
    CONSTRAINT doctor_payout_destinations_currency_check CHECK ((currency = 'KES'::bpchar))
);

ALTER TABLE ONLY public.doctor_payout_destinations FORCE ROW LEVEL SECURITY;

--
-- Name: doctor_payout_methods; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.doctor_payout_methods (
    doctor_id uuid NOT NULL,
    method_type public.payout_method_type_enum NOT NULL,
    display_label character varying(120) NOT NULL,
    account_identifier_encrypted bytea NOT NULL,
    account_identifier_last4 character varying(4) NOT NULL,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    updated_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL
);

ALTER TABLE ONLY public.doctor_payout_methods FORCE ROW LEVEL SECURITY;

--
-- Name: doctor_wallets; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.doctor_wallets (
    doctor_id uuid NOT NULL,
    lifetime_gross numeric(12,2) DEFAULT 0.00 NOT NULL,
    lifetime_fee_withheld numeric(12,2) DEFAULT 0.00 NOT NULL,
    lifetime_net numeric(12,2) DEFAULT 0.00 NOT NULL,
    pending_disbursement numeric(12,2) DEFAULT 0.00 NOT NULL,
    last_disbursement_at timestamp with time zone,
    last_disbursement_amount numeric(12,2) DEFAULT 0.00 NOT NULL,
    updated_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    CONSTRAINT doctor_wallets_pending_disbursement_check CHECK ((pending_disbursement >= (0)::numeric))
);

ALTER TABLE ONLY public.doctor_wallets FORCE ROW LEVEL SECURITY;

--
-- Name: financial_adjustments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.financial_adjustments (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    doctor_id uuid NOT NULL,
    currency character(3) NOT NULL,
    period_year smallint NOT NULL,
    period_month smallint NOT NULL,
    amount numeric(12,2) NOT NULL,
    category character varying(40) NOT NULL,
    reason text NOT NULL,
    created_by uuid NOT NULL,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    CONSTRAINT financial_adjustments_currency_check CHECK ((currency = 'KES'::bpchar)),
    CONSTRAINT financial_adjustments_period_month_check CHECK (((period_month >= 1) AND (period_month <= 12)))
);

ALTER TABLE ONLY public.financial_adjustments FORCE ROW LEVEL SECURITY;

--
-- Name: financial_economic_effects; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.financial_economic_effects (
    effect_type text NOT NULL,
    business_id uuid NOT NULL,
    transaction_id uuid,
    disbursement_item_id uuid,
    currency character(3) NOT NULL,
    gross_amount numeric(12,2) NOT NULL,
    platform_fee_amount numeric(12,2) NOT NULL,
    net_amount numeric(12,2) NOT NULL,
    actor_id uuid,
    recorded_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT financial_economic_effects_check CHECK (((transaction_id IS NOT NULL) <> (disbursement_item_id IS NOT NULL))),
    CONSTRAINT financial_economic_effects_effect_type_check CHECK ((effect_type = ANY (ARRAY['PAYMENT_CONFIRMED'::text, 'CONSULTATION_SETTLED'::text, 'REFUND_APPROVED'::text, 'PAYOUT_PAID'::text])))
);

ALTER TABLE ONLY public.financial_economic_effects FORCE ROW LEVEL SECURITY;

--
-- Name: financial_periods; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.financial_periods (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    currency character(3) NOT NULL,
    period_year smallint NOT NULL,
    period_month smallint NOT NULL,
    status character varying(20) DEFAULT 'OPEN'::character varying NOT NULL,
    opened_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    finalized_at timestamp with time zone,
    finalized_by uuid,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    updated_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    CONSTRAINT finalized_period_evidence CHECK ((((status)::text <> 'FINALIZED'::text) OR ((finalized_at IS NOT NULL) AND (finalized_by IS NOT NULL)))),
    CONSTRAINT financial_period_valid_status CHECK (((status)::text = ANY ((ARRAY['OPEN'::character varying, 'FINALIZING'::character varying, 'FINALIZED'::character varying])::text[]))),
    CONSTRAINT financial_periods_currency_check CHECK ((currency = 'KES'::bpchar)),
    CONSTRAINT financial_periods_period_month_check CHECK (((period_month >= 1) AND (period_month <= 12)))
);

ALTER TABLE ONLY public.financial_periods FORCE ROW LEVEL SECURITY;

--
-- Name: financial_refund_requests; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.financial_refund_requests (
    id uuid NOT NULL,
    grievance_id uuid NOT NULL,
    transaction_id uuid NOT NULL,
    approved_by uuid NOT NULL,
    approved_at timestamp with time zone DEFAULT now() NOT NULL,
    currency character(3) NOT NULL,
    amount numeric(12,2) NOT NULL,
    previous_payment_status text NOT NULL,
    status text DEFAULT 'APPROVED'::text NOT NULL,
    provider_reference text,
    refunded_at timestamp with time zone,
    CONSTRAINT financial_refund_requests_amount_check CHECK ((amount > (0)::numeric)),
    CONSTRAINT financial_refund_requests_check CHECK (((status <> 'REFUNDED'::text) OR ((provider_reference IS NOT NULL) AND (refunded_at IS NOT NULL)))),
    CONSTRAINT financial_refund_requests_currency_check CHECK ((currency = 'KES'::bpchar)),
    CONSTRAINT financial_refund_requests_status_check CHECK ((status = ANY (ARRAY['APPROVED'::text, 'PROCESSING'::text, 'REFUNDED'::text, 'FAILED'::text, 'RECONCILIATION_REQUIRED'::text])))
);

ALTER TABLE ONLY public.financial_refund_requests FORCE ROW LEVEL SECURITY;

--
-- Name: monthly_payout_statements; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.monthly_payout_statements (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    doctor_id uuid NOT NULL,
    financial_period_id uuid NOT NULL,
    currency character(3) NOT NULL,
    gross_eligible numeric(12,2) DEFAULT 0 NOT NULL,
    platform_charge numeric(12,2) DEFAULT 0 NOT NULL,
    adjustments numeric(12,2) DEFAULT 0 NOT NULL,
    final_payable numeric(12,2) DEFAULT 0 NOT NULL,
    status character varying(30) DEFAULT 'ESTIMATED'::character varying NOT NULL,
    snapshot_created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    payout_destination_id uuid,
    provider_code character varying(40),
    provider_reference_snapshot character varying(180),
    masked_destination_snapshot character varying(80),
    CONSTRAINT monthly_payout_statements_currency_check CHECK ((currency = 'KES'::bpchar)),
    CONSTRAINT monthly_payout_statements_final_payable_check CHECK ((final_payable >= (0)::numeric)),
    CONSTRAINT monthly_payout_statements_gross_eligible_check CHECK ((gross_eligible >= (0)::numeric)),
    CONSTRAINT monthly_payout_statements_platform_charge_check CHECK ((platform_charge >= (0)::numeric)),
    CONSTRAINT statement_balanced_totals CHECK ((final_payable = ((gross_eligible - platform_charge) + adjustments)))
);

ALTER TABLE ONLY public.monthly_payout_statements FORCE ROW LEVEL SECURITY;

--
-- Name: monthly_statement_transactions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.monthly_statement_transactions (
    statement_id uuid NOT NULL,
    transaction_id uuid NOT NULL,
    gross_amount numeric(12,2) NOT NULL,
    platform_charge numeric(12,2) NOT NULL,
    doctor_earning numeric(12,2) NOT NULL,
    CONSTRAINT monthly_statement_transactions_check CHECK ((gross_amount = (platform_charge + doctor_earning))),
    CONSTRAINT monthly_statement_transactions_doctor_earning_check CHECK ((doctor_earning >= (0)::numeric)),
    CONSTRAINT monthly_statement_transactions_gross_amount_check CHECK ((gross_amount >= (0)::numeric)),
    CONSTRAINT monthly_statement_transactions_platform_charge_check CHECK ((platform_charge >= (0)::numeric))
);

ALTER TABLE ONLY public.monthly_statement_transactions FORCE ROW LEVEL SECURITY;

--
-- Name: patient_payment_methods; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.patient_payment_methods (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    patient_id uuid NOT NULL,
    gateway public.gateway_enum NOT NULL,
    provider_code character varying(40) NOT NULL,
    provider_reference character varying(180) NOT NULL,
    masked_destination character varying(80) NOT NULL,
    binding_status character varying(30) NOT NULL,
    verification_status character varying(30) NOT NULL,
    is_primary boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    updated_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    platform_payment_method_id uuid
);

ALTER TABLE ONLY public.patient_payment_methods FORCE ROW LEVEL SECURITY;

--
-- Name: payment_events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.payment_events (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    transaction_id uuid NOT NULL,
    gateway public.gateway_enum NOT NULL,
    provider_event_id character varying(150) NOT NULL,
    provider_event_type character varying(50) NOT NULL,
    event_type character varying(50) NOT NULL,
    gateway_reference character varying(100),
    gateway_response_code character varying(20),
    amount numeric(10,2),
    metadata jsonb DEFAULT '{}'::jsonb,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL
);

ALTER TABLE ONLY public.payment_events FORCE ROW LEVEL SECURITY;

--
-- Name: platform_payment_methods; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.platform_payment_methods (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    provider_code character varying(40) NOT NULL,
    label character varying(80) NOT NULL,
    currency character(3) DEFAULT 'KES'::bpchar NOT NULL,
    masked_display character varying(80) NOT NULL,
    credentials_encrypted text NOT NULL,
    is_primary boolean DEFAULT false NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    created_by uuid NOT NULL,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    updated_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    CONSTRAINT platform_payment_methods_currency_check CHECK ((currency = 'KES'::bpchar))
);

ALTER TABLE ONLY public.platform_payment_methods FORCE ROW LEVEL SECURITY;

--
-- Name: transactions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.transactions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    transaction_number character varying(50) NOT NULL,
    appointment_id uuid NOT NULL,
    payment_session_id uuid DEFAULT gen_random_uuid() NOT NULL,
    gateway public.gateway_enum NOT NULL,
    gateway_reference character varying(100),
    gross_amount numeric(10,2) NOT NULL,
    platform_fee_amount numeric(10,2) NOT NULL,
    net_amount numeric(10,2) NOT NULL,
    payment_status public.payment_status_enum DEFAULT 'INITIATED'::public.payment_status_enum NOT NULL,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    settled_at timestamp with time zone,
    currency character(3) DEFAULT 'KES'::bpchar NOT NULL,
    disbursement_item_id uuid,
    payment_method_id uuid,
    provider_request_state text DEFAULT 'UNKNOWN'::text NOT NULL,
    reconciliation_required boolean DEFAULT false NOT NULL,
    CONSTRAINT chk_fee_math CHECK ((gross_amount = (platform_fee_amount + net_amount))),
    CONSTRAINT transactions_currency_kenya CHECK ((currency = 'KES'::bpchar)),
    CONSTRAINT transactions_gross_amount_check CHECK ((gross_amount >= (0)::numeric)),
    CONSTRAINT transactions_net_amount_check CHECK ((net_amount >= (0)::numeric)),
    CONSTRAINT transactions_platform_fee_amount_check CHECK ((platform_fee_amount >= (0)::numeric)),
    CONSTRAINT transactions_provider_request_state_check CHECK ((provider_request_state = ANY (ARRAY['UNKNOWN'::text, 'NOT_STARTED'::text, 'STARTED'::text])))
);

ALTER TABLE ONLY public.transactions FORCE ROW LEVEL SECURITY;

--
-- Name: COLUMN transactions.provider_request_state; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.transactions.provider_request_state IS 'New checkouts explicitly record NOT_STARTED. A provider adapter must set STARTED durably BEFORE sending a request. UNKNOWN historical rows require reviewed reconciliation.';

--
-- Name: disbursement_batches disbursement_batches_batch_number_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.disbursement_batches
    ADD CONSTRAINT disbursement_batches_batch_number_key UNIQUE (batch_number);

--
-- Name: disbursement_batches disbursement_batches_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.disbursement_batches
    ADD CONSTRAINT disbursement_batches_pkey PRIMARY KEY (id);

--
-- Name: disbursement_items disbursement_items_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.disbursement_items
    ADD CONSTRAINT disbursement_items_pkey PRIMARY KEY (id);

--
-- Name: doctor_payout_destinations doctor_payout_destinations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.doctor_payout_destinations
    ADD CONSTRAINT doctor_payout_destinations_pkey PRIMARY KEY (id);

--
-- Name: doctor_payout_methods doctor_payout_methods_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.doctor_payout_methods
    ADD CONSTRAINT doctor_payout_methods_pkey PRIMARY KEY (doctor_id);

--
-- Name: doctor_wallets doctor_wallets_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.doctor_wallets
    ADD CONSTRAINT doctor_wallets_pkey PRIMARY KEY (doctor_id);

--
-- Name: financial_adjustments financial_adjustments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.financial_adjustments
    ADD CONSTRAINT financial_adjustments_pkey PRIMARY KEY (id);

--
-- Name: financial_economic_effects financial_economic_effects_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.financial_economic_effects
    ADD CONSTRAINT financial_economic_effects_pkey PRIMARY KEY (effect_type, business_id);

--
-- Name: financial_periods financial_periods_currency_period_year_period_month_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.financial_periods
    ADD CONSTRAINT financial_periods_currency_period_year_period_month_key UNIQUE (currency, period_year, period_month);

--
-- Name: financial_periods financial_periods_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.financial_periods
    ADD CONSTRAINT financial_periods_pkey PRIMARY KEY (id);

--
-- Name: financial_refund_requests financial_refund_requests_grievance_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.financial_refund_requests
    ADD CONSTRAINT financial_refund_requests_grievance_id_key UNIQUE (grievance_id);

--
-- Name: financial_refund_requests financial_refund_requests_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.financial_refund_requests
    ADD CONSTRAINT financial_refund_requests_pkey PRIMARY KEY (id);

--
-- Name: financial_refund_requests financial_refund_requests_transaction_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.financial_refund_requests
    ADD CONSTRAINT financial_refund_requests_transaction_id_key UNIQUE (transaction_id);

--
-- Name: monthly_payout_statements monthly_payout_statements_doctor_id_financial_period_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.monthly_payout_statements
    ADD CONSTRAINT monthly_payout_statements_doctor_id_financial_period_id_key UNIQUE (doctor_id, financial_period_id);

--
-- Name: monthly_payout_statements monthly_payout_statements_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.monthly_payout_statements
    ADD CONSTRAINT monthly_payout_statements_pkey PRIMARY KEY (id);

--
-- Name: monthly_statement_transactions monthly_statement_transactions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.monthly_statement_transactions
    ADD CONSTRAINT monthly_statement_transactions_pkey PRIMARY KEY (statement_id, transaction_id);

--
-- Name: monthly_statement_transactions monthly_statement_transactions_transaction_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.monthly_statement_transactions
    ADD CONSTRAINT monthly_statement_transactions_transaction_id_key UNIQUE (transaction_id);

--
-- Name: patient_payment_methods patient_payment_methods_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.patient_payment_methods
    ADD CONSTRAINT patient_payment_methods_pkey PRIMARY KEY (id);

--
-- Name: payment_events payment_events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payment_events
    ADD CONSTRAINT payment_events_pkey PRIMARY KEY (id);

--
-- Name: doctor_payout_destinations payout_destination_owner_identity; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.doctor_payout_destinations
    ADD CONSTRAINT payout_destination_owner_identity UNIQUE (id, doctor_id, currency);

--
-- Name: platform_payment_methods platform_payment_methods_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.platform_payment_methods
    ADD CONSTRAINT platform_payment_methods_pkey PRIMARY KEY (id);

--
-- Name: monthly_payout_statements statement_owner_identity; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.monthly_payout_statements
    ADD CONSTRAINT statement_owner_identity UNIQUE (id, doctor_id, currency);

--
-- Name: transactions transactions_payment_session_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.transactions
    ADD CONSTRAINT transactions_payment_session_id_key UNIQUE (payment_session_id);

--
-- Name: transactions transactions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.transactions
    ADD CONSTRAINT transactions_pkey PRIMARY KEY (id);

--
-- Name: transactions transactions_transaction_number_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.transactions
    ADD CONSTRAINT transactions_transaction_number_key UNIQUE (transaction_number);

--
-- Name: idx_disbursement_items_batch; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_disbursement_items_batch ON public.disbursement_items USING btree (batch_id);

--
-- Name: idx_disbursement_items_doctor; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_disbursement_items_doctor ON public.disbursement_items USING btree (doctor_id);

--
-- Name: idx_doctor_payout_destinations_doctor; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_doctor_payout_destinations_doctor ON public.doctor_payout_destinations USING btree (doctor_id);

--
-- Name: idx_monthly_payout_statements_destination; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_monthly_payout_statements_destination ON public.monthly_payout_statements USING btree (payout_destination_id);

--
-- Name: idx_patient_payment_methods_patient; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_patient_payment_methods_patient ON public.patient_payment_methods USING btree (patient_id);

--
-- Name: idx_payment_events_txn; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_payment_events_txn ON public.payment_events USING btree (transaction_id, created_at);

--
-- Name: idx_transaction_disbursement_item; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_transaction_disbursement_item ON public.transactions USING btree (disbursement_item_id) WHERE (disbursement_item_id IS NOT NULL);

--
-- Name: idx_transactions_appointment_history; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_transactions_appointment_history ON public.transactions USING btree (appointment_id, ((payment_status <> 'FAILED'::public.payment_status_enum)) DESC, created_at DESC, id DESC);

--
-- Name: transactions_reconciliation_required; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX transactions_reconciliation_required ON public.transactions USING btree (created_at, id) WHERE reconciliation_required;

--
-- Name: unique_bound_provider_reference; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX unique_bound_provider_reference ON public.doctor_payout_destinations USING btree (provider_code, provider_reference);

--
-- Name: uq_active_statement_disbursement; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_active_statement_disbursement ON public.disbursement_items USING btree (statement_id) WHERE ((statement_id IS NOT NULL) AND ((status)::text <> 'CANCELLED'::text));

--
-- Name: uq_appointment_payable_obligation; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_appointment_payable_obligation ON public.transactions USING btree (appointment_id) WHERE (payment_status <> 'FAILED'::public.payment_status_enum);

--
-- Name: uq_disbursement_provider_payment; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_disbursement_provider_payment ON public.disbursement_items USING btree (provider_code, gateway_reference) WHERE (gateway_reference IS NOT NULL);

--
-- Name: uq_doctor_primary_kenya_payout; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_doctor_primary_kenya_payout ON public.doctor_payout_destinations USING btree (doctor_id, currency) WHERE ((is_primary = true) AND ((binding_status)::text = 'ACTIVE'::text) AND (payout_capable = true));

--
-- Name: uq_patient_primary_payment_method; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_patient_primary_payment_method ON public.patient_payment_methods USING btree (patient_id) WHERE ((is_primary = true) AND ((binding_status)::text = 'ACTIVE'::text));

--
-- Name: uq_payment_events_provider_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_payment_events_provider_id ON public.payment_events USING btree (gateway, provider_event_id);

--
-- Name: uq_platform_primary_payment_method_per_provider; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_platform_primary_payment_method_per_provider ON public.platform_payment_methods USING btree (provider_code) WHERE ((is_primary = true) AND (is_active = true));

--
-- Name: uq_transactions_gateway_reference; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_transactions_gateway_reference ON public.transactions USING btree (gateway, gateway_reference) WHERE (gateway_reference IS NOT NULL);

--
-- Name: financial_adjustments adjustment_open_period; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER adjustment_open_period BEFORE INSERT ON public.financial_adjustments FOR EACH ROW EXECUTE FUNCTION public.protect_closed_adjustment_period();

--
-- Name: disbursement_items disbursement_economic_identity; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER disbursement_economic_identity BEFORE UPDATE ON public.disbursement_items FOR EACH ROW EXECUTE FUNCTION public.record_disbursement_economic_effect();

--
-- Name: financial_periods finalized_period_immutable; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER finalized_period_immutable BEFORE DELETE OR UPDATE ON public.financial_periods FOR EACH ROW EXECUTE FUNCTION public.protect_finalized_period();

--
-- Name: disbursement_items immutable_disbursement_snapshot; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER immutable_disbursement_snapshot BEFORE UPDATE ON public.disbursement_items FOR EACH ROW EXECUTE FUNCTION public.protect_disbursement_snapshot();

--
-- Name: monthly_payout_statements immutable_finalized_statement; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER immutable_finalized_statement BEFORE DELETE OR UPDATE ON public.monthly_payout_statements FOR EACH ROW EXECUTE FUNCTION public.protect_finalized_statement();

--
-- Name: transactions transaction_economic_identity; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER transaction_economic_identity BEFORE UPDATE ON public.transactions FOR EACH ROW EXECUTE FUNCTION public.record_transaction_economic_effect();

--
-- Name: disbursement_batches disbursement_batches_initiated_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.disbursement_batches
    ADD CONSTRAINT disbursement_batches_initiated_by_fkey FOREIGN KEY (initiated_by) REFERENCES public.users(id) ON DELETE RESTRICT;

--
-- Name: disbursement_items disbursement_destination_owner; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.disbursement_items
    ADD CONSTRAINT disbursement_destination_owner FOREIGN KEY (payout_destination_id, doctor_id, currency) REFERENCES public.doctor_payout_destinations(id, doctor_id, currency);

--
-- Name: disbursement_items disbursement_items_approved_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.disbursement_items
    ADD CONSTRAINT disbursement_items_approved_by_fkey FOREIGN KEY (approved_by) REFERENCES public.users(id);

--
-- Name: disbursement_items disbursement_items_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.disbursement_items
    ADD CONSTRAINT disbursement_items_batch_id_fkey FOREIGN KEY (batch_id) REFERENCES public.disbursement_batches(id) ON DELETE RESTRICT;

--
-- Name: disbursement_items disbursement_items_doctor_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.disbursement_items
    ADD CONSTRAINT disbursement_items_doctor_id_fkey FOREIGN KEY (doctor_id) REFERENCES public.doctor_profiles(id) ON DELETE RESTRICT;

--
-- Name: disbursement_items disbursement_items_payout_destination_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.disbursement_items
    ADD CONSTRAINT disbursement_items_payout_destination_id_fkey FOREIGN KEY (payout_destination_id) REFERENCES public.doctor_payout_destinations(id);

--
-- Name: disbursement_items disbursement_items_statement_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.disbursement_items
    ADD CONSTRAINT disbursement_items_statement_id_fkey FOREIGN KEY (statement_id) REFERENCES public.monthly_payout_statements(id);

--
-- Name: disbursement_items disbursement_statement_owner; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.disbursement_items
    ADD CONSTRAINT disbursement_statement_owner FOREIGN KEY (statement_id, doctor_id, currency) REFERENCES public.monthly_payout_statements(id, doctor_id, currency);

--
-- Name: doctor_payout_destinations doctor_payout_destinations_doctor_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.doctor_payout_destinations
    ADD CONSTRAINT doctor_payout_destinations_doctor_id_fkey FOREIGN KEY (doctor_id) REFERENCES public.doctor_profiles(id) ON DELETE CASCADE;

--
-- Name: doctor_payout_destinations doctor_payout_destinations_platform_payment_method_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.doctor_payout_destinations
    ADD CONSTRAINT doctor_payout_destinations_platform_payment_method_id_fkey FOREIGN KEY (platform_payment_method_id) REFERENCES public.platform_payment_methods(id);

--
-- Name: doctor_payout_methods doctor_payout_methods_doctor_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.doctor_payout_methods
    ADD CONSTRAINT doctor_payout_methods_doctor_id_fkey FOREIGN KEY (doctor_id) REFERENCES public.doctor_profiles(id) ON DELETE CASCADE;

--
-- Name: doctor_wallets doctor_wallets_doctor_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.doctor_wallets
    ADD CONSTRAINT doctor_wallets_doctor_id_fkey FOREIGN KEY (doctor_id) REFERENCES public.doctor_profiles(id) ON DELETE RESTRICT;

--
-- Name: financial_adjustments financial_adjustments_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.financial_adjustments
    ADD CONSTRAINT financial_adjustments_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id);

--
-- Name: financial_adjustments financial_adjustments_doctor_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.financial_adjustments
    ADD CONSTRAINT financial_adjustments_doctor_id_fkey FOREIGN KEY (doctor_id) REFERENCES public.doctor_profiles(id) ON DELETE RESTRICT;

--
-- Name: financial_economic_effects financial_economic_effects_disbursement_item_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.financial_economic_effects
    ADD CONSTRAINT financial_economic_effects_disbursement_item_id_fkey FOREIGN KEY (disbursement_item_id) REFERENCES public.disbursement_items(id);

--
-- Name: financial_economic_effects financial_economic_effects_transaction_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.financial_economic_effects
    ADD CONSTRAINT financial_economic_effects_transaction_id_fkey FOREIGN KEY (transaction_id) REFERENCES public.transactions(id);

--
-- Name: financial_periods financial_periods_finalized_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.financial_periods
    ADD CONSTRAINT financial_periods_finalized_by_fkey FOREIGN KEY (finalized_by) REFERENCES public.users(id);

--
-- Name: financial_refund_requests financial_refund_requests_approved_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.financial_refund_requests
    ADD CONSTRAINT financial_refund_requests_approved_by_fkey FOREIGN KEY (approved_by) REFERENCES public.users(id);

--
-- Name: financial_refund_requests financial_refund_requests_grievance_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.financial_refund_requests
    ADD CONSTRAINT financial_refund_requests_grievance_id_fkey FOREIGN KEY (grievance_id) REFERENCES public.grievance_reports(id);

--
-- Name: financial_refund_requests financial_refund_requests_transaction_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.financial_refund_requests
    ADD CONSTRAINT financial_refund_requests_transaction_id_fkey FOREIGN KEY (transaction_id) REFERENCES public.transactions(id);

--
-- Name: monthly_payout_statements monthly_payout_statements_doctor_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.monthly_payout_statements
    ADD CONSTRAINT monthly_payout_statements_doctor_id_fkey FOREIGN KEY (doctor_id) REFERENCES public.doctor_profiles(id) ON DELETE RESTRICT;

--
-- Name: monthly_payout_statements monthly_payout_statements_financial_period_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.monthly_payout_statements
    ADD CONSTRAINT monthly_payout_statements_financial_period_id_fkey FOREIGN KEY (financial_period_id) REFERENCES public.financial_periods(id) ON DELETE RESTRICT;

--
-- Name: monthly_payout_statements monthly_payout_statements_payout_destination_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.monthly_payout_statements
    ADD CONSTRAINT monthly_payout_statements_payout_destination_id_fkey FOREIGN KEY (payout_destination_id) REFERENCES public.doctor_payout_destinations(id);

--
-- Name: monthly_statement_transactions monthly_statement_transactions_statement_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.monthly_statement_transactions
    ADD CONSTRAINT monthly_statement_transactions_statement_id_fkey FOREIGN KEY (statement_id) REFERENCES public.monthly_payout_statements(id) ON DELETE RESTRICT;

--
-- Name: monthly_statement_transactions monthly_statement_transactions_transaction_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.monthly_statement_transactions
    ADD CONSTRAINT monthly_statement_transactions_transaction_id_fkey FOREIGN KEY (transaction_id) REFERENCES public.transactions(id) ON DELETE RESTRICT;

--
-- Name: patient_payment_methods patient_payment_methods_patient_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.patient_payment_methods
    ADD CONSTRAINT patient_payment_methods_patient_id_fkey FOREIGN KEY (patient_id) REFERENCES public.patient_profiles(id) ON DELETE CASCADE;

--
-- Name: patient_payment_methods patient_payment_methods_platform_payment_method_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.patient_payment_methods
    ADD CONSTRAINT patient_payment_methods_platform_payment_method_id_fkey FOREIGN KEY (platform_payment_method_id) REFERENCES public.platform_payment_methods(id);

--
-- Name: payment_events payment_events_transaction_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payment_events
    ADD CONSTRAINT payment_events_transaction_id_fkey FOREIGN KEY (transaction_id) REFERENCES public.transactions(id) ON DELETE RESTRICT;

--
-- Name: platform_payment_methods platform_payment_methods_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.platform_payment_methods
    ADD CONSTRAINT platform_payment_methods_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id);

--
-- Name: transactions transactions_appointment_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.transactions
    ADD CONSTRAINT transactions_appointment_id_fkey FOREIGN KEY (appointment_id) REFERENCES public.appointments(id) ON DELETE RESTRICT;

--
-- Name: transactions transactions_disbursement_item_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.transactions
    ADD CONSTRAINT transactions_disbursement_item_id_fkey FOREIGN KEY (disbursement_item_id) REFERENCES public.disbursement_items(id) DEFERRABLE INITIALLY DEFERRED;

--
-- Name: transactions transactions_payment_method_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.transactions
    ADD CONSTRAINT transactions_payment_method_id_fkey FOREIGN KEY (payment_method_id) REFERENCES public.patient_payment_methods(id);

--
-- Name: financial_adjustments adjustments_doctor_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY adjustments_doctor_read ON public.financial_adjustments FOR SELECT TO hellodoctor_api USING ((doctor_id IN ( SELECT doctor_profiles.id
   FROM public.doctor_profiles
  WHERE (doctor_profiles.user_id = (NULLIF(current_setting('app.current_user_id'::text, true), ''::text))::uuid))));

--
-- Name: financial_adjustments adjustments_finance_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY adjustments_finance_insert ON public.financial_adjustments FOR INSERT TO hellodoctor_finance_worker WITH CHECK (((current_setting('app.current_role'::text, true) = ANY (ARRAY['ADMIN'::text, 'ADMIN'::text])) AND (created_by = (NULLIF(current_setting('app.current_user_id'::text, true), ''::text))::uuid)));

--
-- Name: financial_adjustments adjustments_finance_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY adjustments_finance_read ON public.financial_adjustments FOR SELECT USING ((current_setting('app.current_role'::text, true) = ANY (ARRAY['ADMIN'::text, 'ADMIN'::text, 'ADMIN'::text])));

--
-- Name: disbursement_batches; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.disbursement_batches ENABLE ROW LEVEL SECURITY;

--
-- Name: disbursement_batches disbursement_batches_access; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY disbursement_batches_access ON public.disbursement_batches USING ((current_setting('app.current_role'::text, true) = ANY (ARRAY['ADMIN'::text, 'ADMIN'::text])));

--
-- Name: disbursement_batches disbursement_batches_finance_worker_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY disbursement_batches_finance_worker_all ON public.disbursement_batches TO hellodoctor_finance_worker USING (true) WITH CHECK (true);

--
-- Name: disbursement_items; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.disbursement_items ENABLE ROW LEVEL SECURITY;

--
-- Name: disbursement_items disbursement_items_access; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY disbursement_items_access ON public.disbursement_items USING (((current_setting('app.current_role'::text, true) = ANY (ARRAY['ADMIN'::text, 'ADMIN'::text])) OR (EXISTS ( SELECT 1
   FROM public.doctor_profiles d
  WHERE ((d.id = disbursement_items.doctor_id) AND (d.user_id = (NULLIF(current_setting('app.current_user_id'::text, true), ''::text))::uuid))))));

--
-- Name: disbursement_items disbursement_items_finance_worker_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY disbursement_items_finance_worker_all ON public.disbursement_items TO hellodoctor_finance_worker USING (true) WITH CHECK (true);

--
-- Name: doctor_payout_destinations doctor_payout_destination_owner; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY doctor_payout_destination_owner ON public.doctor_payout_destinations USING (((current_setting('app.current_role'::text, true) = ANY (ARRAY['ADMIN'::text, 'ADMIN'::text])) OR (doctor_id IN ( SELECT doctor_profiles.id
   FROM public.doctor_profiles
  WHERE (doctor_profiles.user_id = (NULLIF(current_setting('app.current_user_id'::text, true), ''::text))::uuid))))) WITH CHECK ((doctor_id IN ( SELECT doctor_profiles.id
   FROM public.doctor_profiles
  WHERE (doctor_profiles.user_id = (NULLIF(current_setting('app.current_user_id'::text, true), ''::text))::uuid))));

--
-- Name: doctor_payout_destinations; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.doctor_payout_destinations ENABLE ROW LEVEL SECURITY;

--
-- Name: doctor_payout_methods; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.doctor_payout_methods ENABLE ROW LEVEL SECURITY;

--
-- Name: doctor_payout_methods doctor_payout_methods_finance_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY doctor_payout_methods_finance_read ON public.doctor_payout_methods FOR SELECT USING ((current_setting('app.current_role'::text, true) = ANY (ARRAY['ADMIN'::text, 'ADMIN'::text])));

--
-- Name: doctor_payout_methods doctor_payout_methods_self; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY doctor_payout_methods_self ON public.doctor_payout_methods USING ((EXISTS ( SELECT 1
   FROM public.doctor_profiles d
  WHERE ((d.id = doctor_payout_methods.doctor_id) AND (d.user_id = (NULLIF(current_setting('app.current_user_id'::text, true), ''::text))::uuid)))));

--
-- Name: doctor_wallets; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.doctor_wallets ENABLE ROW LEVEL SECURITY;

--
-- Name: doctor_wallets doctor_wallets_access; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY doctor_wallets_access ON public.doctor_wallets USING (((current_setting('app.current_role'::text, true) = ANY (ARRAY['ADMIN'::text, 'ADMIN'::text])) OR (EXISTS ( SELECT 1
   FROM public.doctor_profiles d
  WHERE ((d.id = doctor_wallets.doctor_id) AND (d.user_id = (NULLIF(current_setting('app.current_user_id'::text, true), ''::text))::uuid))))));

--
-- Name: doctor_wallets doctor_wallets_api_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY doctor_wallets_api_insert ON public.doctor_wallets FOR INSERT TO hellodoctor_api WITH CHECK (true);

--
-- Name: doctor_wallets doctor_wallets_auth_bootstrap; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY doctor_wallets_auth_bootstrap ON public.doctor_wallets FOR INSERT TO hellodoctor_auth_worker WITH CHECK (((lifetime_gross = (0)::numeric) AND (lifetime_fee_withheld = (0)::numeric) AND (lifetime_net = (0)::numeric) AND (pending_disbursement = (0)::numeric) AND ((current_setting('app.current_role'::text, true) = ANY (ARRAY['ADMIN'::text, 'ADMIN'::text])) OR (doctor_id IN ( SELECT doctor_profiles.id
   FROM public.doctor_profiles
  WHERE (doctor_profiles.user_id = (NULLIF(current_setting('app.current_user_id'::text, true), ''::text))::uuid))))));

--
-- Name: doctor_wallets doctor_wallets_finance_worker_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY doctor_wallets_finance_worker_all ON public.doctor_wallets TO hellodoctor_finance_worker USING (true) WITH CHECK (true);

--
-- Name: financial_economic_effects economic_effects_finance_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY economic_effects_finance_read ON public.financial_economic_effects FOR SELECT USING ((current_setting('app.current_role'::text, true) = 'ADMIN'::text));

--
-- Name: financial_economic_effects economic_effects_internal_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY economic_effects_internal_insert ON public.financial_economic_effects FOR INSERT TO hellodoctor WITH CHECK (true);

--
-- Name: financial_adjustments; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.financial_adjustments ENABLE ROW LEVEL SECURITY;

--
-- Name: financial_economic_effects; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.financial_economic_effects ENABLE ROW LEVEL SECURITY;

--
-- Name: financial_periods; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.financial_periods ENABLE ROW LEVEL SECURITY;

--
-- Name: financial_periods financial_periods_finance_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY financial_periods_finance_read ON public.financial_periods FOR SELECT USING ((current_setting('app.current_role'::text, true) = ANY (ARRAY['ADMIN'::text, 'ADMIN'::text, 'ADMIN'::text])));

--
-- Name: financial_refund_requests financial_refund_finance; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY financial_refund_finance ON public.financial_refund_requests TO hellodoctor_finance_worker USING ((current_setting('app.current_role'::text, true) = ANY (ARRAY['ADMIN'::text, 'ADMIN'::text, 'ADMIN'::text]))) WITH CHECK ((current_setting('app.current_role'::text, true) = ANY (ARRAY['ADMIN'::text, 'ADMIN'::text, 'ADMIN'::text])));

--
-- Name: financial_refund_requests; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.financial_refund_requests ENABLE ROW LEVEL SECURITY;

--
-- Name: financial_refund_requests financial_refund_requests_system_worker_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY financial_refund_requests_system_worker_read ON public.financial_refund_requests FOR SELECT TO hellodoctor_system_worker USING (true);

--
-- Name: monthly_payout_statements; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.monthly_payout_statements ENABLE ROW LEVEL SECURITY;

--
-- Name: monthly_statement_transactions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.monthly_statement_transactions ENABLE ROW LEVEL SECURITY;

--
-- Name: patient_payment_methods patient_payment_method_owner; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY patient_payment_method_owner ON public.patient_payment_methods USING (((current_setting('app.current_role'::text, true) = 'ADMIN'::text) OR public.fn_patient_profile_owned_by_caller(patient_id, (NULLIF(current_setting('app.current_user_id'::text, true), ''::text))::uuid))) WITH CHECK (public.fn_patient_profile_owned_by_caller(patient_id, (NULLIF(current_setting('app.current_user_id'::text, true), ''::text))::uuid));

--
-- Name: patient_payment_methods; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.patient_payment_methods ENABLE ROW LEVEL SECURITY;

--
-- Name: payment_events; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.payment_events ENABLE ROW LEVEL SECURITY;

--
-- Name: payment_events payment_events_access; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY payment_events_access ON public.payment_events USING (((current_setting('app.current_role'::text, true) = ANY (ARRAY['ADMIN'::text, 'ADMIN'::text, 'ADMIN'::text])) OR (EXISTS ( SELECT 1
   FROM ((public.transactions t
     JOIN public.appointments a ON ((a.id = t.appointment_id)))
     LEFT JOIN public.doctor_profiles d ON ((d.id = a.doctor_id)))
  WHERE ((t.id = payment_events.transaction_id) AND (public.fn_patient_profile_owned_by_caller(a.patient_id, (NULLIF(current_setting('app.current_user_id'::text, true), ''::text))::uuid) OR (d.user_id = (NULLIF(current_setting('app.current_user_id'::text, true), ''::text))::uuid)))))));

--
-- Name: payment_events payment_events_finance_worker_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY payment_events_finance_worker_all ON public.payment_events TO hellodoctor_finance_worker USING (true) WITH CHECK (true);

--
-- Name: payment_events payment_events_payment_worker_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY payment_events_payment_worker_all ON public.payment_events TO hellodoctor_payment_worker USING (true) WITH CHECK (true);

--
-- Name: financial_periods periods_doctor_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY periods_doctor_read ON public.financial_periods FOR SELECT TO hellodoctor_api USING ((current_setting('app.current_role'::text, true) = 'DOCTOR'::text));

--
-- Name: financial_periods periods_finance_write; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY periods_finance_write ON public.financial_periods TO hellodoctor_finance_worker USING ((current_setting('app.current_role'::text, true) = ANY (ARRAY['ADMIN'::text, 'ADMIN'::text]))) WITH CHECK ((current_setting('app.current_role'::text, true) = ANY (ARRAY['ADMIN'::text, 'ADMIN'::text])));

--
-- Name: platform_payment_methods platform_payment_method_admin_write; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY platform_payment_method_admin_write ON public.platform_payment_methods USING ((current_setting('app.current_role'::text, true) = 'ADMIN'::text)) WITH CHECK ((current_setting('app.current_role'::text, true) = 'ADMIN'::text));

--
-- Name: platform_payment_methods platform_payment_method_verification_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY platform_payment_method_verification_read ON public.platform_payment_methods FOR SELECT USING (((current_setting('app.current_role'::text, true) = ANY (ARRAY['PATIENT'::text, 'DOCTOR'::text])) AND (is_active = true)));

--
-- Name: platform_payment_methods; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.platform_payment_methods ENABLE ROW LEVEL SECURITY;

--
-- Name: monthly_statement_transactions statement_transactions_finance_worker_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY statement_transactions_finance_worker_select ON public.monthly_statement_transactions FOR SELECT TO hellodoctor_finance_worker USING (true);

--
-- Name: monthly_statement_transactions statement_transactions_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY statement_transactions_insert ON public.monthly_statement_transactions FOR INSERT TO hellodoctor_finance_worker WITH CHECK ((current_setting('app.current_role'::text, true) = ANY (ARRAY['ADMIN'::text, 'ADMIN'::text])));

--
-- Name: monthly_statement_transactions statement_transactions_owner_or_admin_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY statement_transactions_owner_or_admin_read ON public.monthly_statement_transactions FOR SELECT TO hellodoctor_api USING (((current_setting('app.current_role'::text, true) = ANY (ARRAY['ADMIN'::text, 'ADMIN'::text, 'ADMIN'::text])) OR (EXISTS ( SELECT 1
   FROM (public.monthly_payout_statements s
     JOIN public.doctor_profiles d ON ((d.id = s.doctor_id)))
  WHERE ((s.id = monthly_statement_transactions.statement_id) AND (d.user_id = (NULLIF(current_setting('app.current_user_id'::text, true), ''::text))::uuid))))));

--
-- Name: monthly_payout_statements statements_finance_write; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY statements_finance_write ON public.monthly_payout_statements TO hellodoctor_finance_worker USING ((current_setting('app.current_role'::text, true) = ANY (ARRAY['ADMIN'::text, 'ADMIN'::text]))) WITH CHECK ((current_setting('app.current_role'::text, true) = ANY (ARRAY['ADMIN'::text, 'ADMIN'::text])));

--
-- Name: monthly_payout_statements statements_owner_or_finance; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY statements_owner_or_finance ON public.monthly_payout_statements FOR SELECT USING (((current_setting('app.current_role'::text, true) = ANY (ARRAY['ADMIN'::text, 'ADMIN'::text, 'ADMIN'::text])) OR (doctor_id IN ( SELECT doctor_profiles.id
   FROM public.doctor_profiles
  WHERE (doctor_profiles.user_id = (NULLIF(current_setting('app.current_user_id'::text, true), ''::text))::uuid)))));

--
-- Name: transactions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.transactions ENABLE ROW LEVEL SECURITY;

--
-- Name: transactions transactions_access; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY transactions_access ON public.transactions USING (((current_setting('app.current_role'::text, true) = ANY (ARRAY['ADMIN'::text, 'ADMIN'::text, 'ADMIN'::text])) OR (EXISTS ( SELECT 1
   FROM (public.appointments a
     LEFT JOIN public.doctor_profiles d ON ((d.id = a.doctor_id)))
  WHERE ((a.id = transactions.appointment_id) AND (public.fn_patient_profile_owned_by_caller(a.patient_id, (NULLIF(current_setting('app.current_user_id'::text, true), ''::text))::uuid) OR (d.user_id = (NULLIF(current_setting('app.current_user_id'::text, true), ''::text))::uuid)))))));

--
-- Name: transactions transactions_finance_worker_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY transactions_finance_worker_all ON public.transactions TO hellodoctor_finance_worker USING (true) WITH CHECK (true);

--
-- Name: transactions transactions_payment_worker_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY transactions_payment_worker_all ON public.transactions TO hellodoctor_payment_worker USING (true) WITH CHECK (true);

--
-- Name: transactions transactions_system_worker_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY transactions_system_worker_read ON public.transactions FOR SELECT TO hellodoctor_system_worker USING (true);

--
-- Name: doctor_wallets wallet_owner_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY wallet_owner_insert ON public.doctor_wallets AS RESTRICTIVE FOR INSERT TO hellodoctor_api WITH CHECK (((current_setting('app.current_role'::text, true) = ANY (ARRAY['ADMIN'::text, 'ADMIN'::text, 'ADMIN'::text])) OR (doctor_id IN ( SELECT doctor_profiles.id
   FROM public.doctor_profiles
  WHERE (doctor_profiles.user_id = (NULLIF(current_setting('app.current_user_id'::text, true), ''::text))::uuid)))));

--
-- Name: TABLE disbursement_batches; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.disbursement_batches TO hellodoctor_api;
GRANT SELECT,INSERT,UPDATE ON TABLE public.disbursement_batches TO hellodoctor_finance_worker;

--
-- Name: TABLE disbursement_items; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.disbursement_items TO hellodoctor_api;
GRANT SELECT,INSERT,UPDATE ON TABLE public.disbursement_items TO hellodoctor_finance_worker;

--
-- Name: TABLE doctor_payout_destinations; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,UPDATE ON TABLE public.doctor_payout_destinations TO hellodoctor_api;
GRANT SELECT ON TABLE public.doctor_payout_destinations TO hellodoctor_finance_worker;

--
-- Name: TABLE doctor_payout_methods; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,UPDATE ON TABLE public.doctor_payout_methods TO hellodoctor_api;
GRANT SELECT ON TABLE public.doctor_payout_methods TO hellodoctor_finance_worker;

--
-- Name: TABLE doctor_wallets; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT ON TABLE public.doctor_wallets TO hellodoctor_api;
GRANT SELECT,INSERT,UPDATE ON TABLE public.doctor_wallets TO hellodoctor_finance_worker;
GRANT SELECT,INSERT ON TABLE public.doctor_wallets TO hellodoctor_auth_worker;

--
-- Name: TABLE financial_adjustments; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT ON TABLE public.financial_adjustments TO hellodoctor_finance_worker;
GRANT SELECT ON TABLE public.financial_adjustments TO hellodoctor_api;

--
-- Name: TABLE financial_economic_effects; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.financial_economic_effects TO hellodoctor_api;
GRANT SELECT ON TABLE public.financial_economic_effects TO hellodoctor_finance_worker;

--
-- Name: TABLE financial_periods; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.financial_periods TO hellodoctor_api;
GRANT SELECT,INSERT,UPDATE ON TABLE public.financial_periods TO hellodoctor_finance_worker;

--
-- Name: TABLE financial_refund_requests; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT ON TABLE public.financial_refund_requests TO hellodoctor_finance_worker;
GRANT SELECT ON TABLE public.financial_refund_requests TO hellodoctor_system_worker;

--
-- Name: COLUMN financial_refund_requests.status; Type: ACL; Schema: public; Owner: -
--

GRANT UPDATE(status) ON TABLE public.financial_refund_requests TO hellodoctor_finance_worker;

--
-- Name: COLUMN financial_refund_requests.provider_reference; Type: ACL; Schema: public; Owner: -
--

GRANT UPDATE(provider_reference) ON TABLE public.financial_refund_requests TO hellodoctor_finance_worker;

--
-- Name: COLUMN financial_refund_requests.refunded_at; Type: ACL; Schema: public; Owner: -
--

GRANT UPDATE(refunded_at) ON TABLE public.financial_refund_requests TO hellodoctor_finance_worker;

--
-- Name: TABLE monthly_payout_statements; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.monthly_payout_statements TO hellodoctor_api;
GRANT SELECT,INSERT,UPDATE ON TABLE public.monthly_payout_statements TO hellodoctor_finance_worker;

--
-- Name: TABLE monthly_statement_transactions; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.monthly_statement_transactions TO hellodoctor_api;
GRANT SELECT,INSERT ON TABLE public.monthly_statement_transactions TO hellodoctor_finance_worker;

--
-- Name: TABLE patient_payment_methods; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.patient_payment_methods TO hellodoctor_api;
GRANT SELECT ON TABLE public.patient_payment_methods TO hellodoctor_finance_worker;
GRANT SELECT ON TABLE public.patient_payment_methods TO hellodoctor_payment_worker;

--
-- Name: TABLE payment_events; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.payment_events TO hellodoctor_api;
GRANT SELECT,INSERT ON TABLE public.payment_events TO hellodoctor_payment_worker;
GRANT SELECT,INSERT ON TABLE public.payment_events TO hellodoctor_finance_worker;

--
-- Name: TABLE platform_payment_methods; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.platform_payment_methods TO hellodoctor_api;

--
-- Name: TABLE transactions; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.transactions TO hellodoctor_api;
GRANT SELECT,INSERT,UPDATE ON TABLE public.transactions TO hellodoctor_payment_worker;
GRANT SELECT,UPDATE ON TABLE public.transactions TO hellodoctor_finance_worker;
GRANT SELECT ON TABLE public.transactions TO hellodoctor_system_worker;

--
-- PostgreSQL database dump complete
--

CREATE OR REPLACE FUNCTION doctor_complete_consultation(p_appointment UUID,p_outcome TEXT)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE appointment_row appointments%ROWTYPE;
        payment_row transactions%ROWTYPE;
        session_row consultation_sessions%ROWTYPE;
        actor UUID := NULLIF(current_setting('app.current_user_id',true),'')::uuid;
        completed_time TIMESTAMPTZ;
        v_payment_required BOOLEAN;
        v_already_settled BOOLEAN;
BEGIN
    IF current_setting('app.current_role',true) <> 'DOCTOR' OR actor IS NULL THEN RETURN 'FORBIDDEN'; END IF;
    IF p_outcome NOT IN ('COMPLETED_WITH_RX','COMPLETED_NO_RX','REFERRED','ESCALATED') THEN RETURN 'INVALID_OUTCOME'; END IF;
    SELECT a.* INTO appointment_row FROM appointments a JOIN doctor_profiles d ON d.id=a.doctor_id WHERE a.id=p_appointment AND d.user_id=actor;
    IF NOT FOUND THEN RETURN 'NOT_FOUND'; END IF;
    IF NOT EXISTS(SELECT 1 FROM doctor_profiles d JOIN users u ON u.id=d.user_id
        WHERE d.id=appointment_row.doctor_id AND d.is_verified AND u.is_active AND u.deleted_at IS NULL) THEN RETURN 'FORBIDDEN'; END IF;

    v_payment_required := appointment_row.payment_policy = 'REQUIRED';

    IF v_payment_required THEN
        SELECT * INTO payment_row FROM transactions WHERE appointment_id=p_appointment AND payment_status <> 'FAILED';
        IF NOT FOUND THEN RETURN 'PAYMENT_NOT_CONFIRMED'; END IF;
        PERFORM pg_advisory_xact_lock(61012,EXTRACT(YEAR FROM payment_row.created_at)::integer*100+EXTRACT(MONTH FROM payment_row.created_at)::integer);
    END IF;

    -- Lock the authoritative rows before checking eligibility. The B4 expiry
    -- worker locks this session row before moving it to NEEDS_REVIEW, so one
    -- of the two operations wins deterministically and the loser observes the
    -- committed state instead of settling an interrupted consultation.
    SELECT * INTO appointment_row FROM appointments WHERE id=p_appointment FOR UPDATE;
    IF v_payment_required THEN
        SELECT * INTO payment_row FROM transactions WHERE appointment_id=p_appointment AND payment_status <> 'FAILED' FOR UPDATE;
    END IF;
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

    IF v_payment_required THEN
        IF payment_row.payment_status NOT IN ('PAYMENT_HELD','SETTLED_TO_DOCTOR','DISBURSED','REFUND_PENDING','REFUNDED_TO_PATIENT') THEN RETURN 'PAYMENT_NOT_CONFIRMED'; END IF;
        IF payment_row.payment_status='PAYMENT_HELD' AND EXISTS(SELECT 1 FROM financial_periods WHERE currency=payment_row.currency
            AND period_year=EXTRACT(YEAR FROM payment_row.created_at) AND period_month=EXTRACT(MONTH FROM payment_row.created_at) AND status='FINALIZED') THEN RETURN 'PERIOD_CLOSED'; END IF;
        v_already_settled := payment_row.payment_status<>'PAYMENT_HELD';
    ELSE
        -- No transaction ever exists for a NOT_REQUIRED appointment, so
        -- there is no separate "pending settlement" state to distinguish --
        -- reaching COMPLETED at all is the final, idempotent end state.
        v_already_settled := true;
    END IF;
    IF appointment_row.status='COMPLETED' AND v_already_settled THEN RETURN 'ALREADY_COMPLETED'; END IF;

    completed_time := COALESCE(appointment_row.completed_at,NOW());
    UPDATE appointments SET status='COMPLETED',clinical_outcome=p_outcome,completed_at=completed_time,updated_at=NOW() WHERE id=p_appointment;
    UPDATE consultation_sessions SET status='COMPLETED',ended_at=COALESCE(ended_at,completed_time) WHERE appointment_id=p_appointment;
    IF v_payment_required AND payment_row.payment_status='PAYMENT_HELD' THEN
        UPDATE transactions SET payment_status='SETTLED_TO_DOCTOR',settled_at=NOW() WHERE id=payment_row.id;
        INSERT INTO doctor_wallets (doctor_id,lifetime_gross,lifetime_fee_withheld,lifetime_net,pending_disbursement,updated_at)
          VALUES (appointment_row.doctor_id,payment_row.gross_amount,payment_row.platform_fee_amount,payment_row.net_amount,payment_row.net_amount,NOW())
          ON CONFLICT (doctor_id) DO UPDATE SET lifetime_gross=doctor_wallets.lifetime_gross+EXCLUDED.lifetime_gross,
              lifetime_fee_withheld=doctor_wallets.lifetime_fee_withheld+EXCLUDED.lifetime_fee_withheld,
              lifetime_net=doctor_wallets.lifetime_net+EXCLUDED.lifetime_net,
              pending_disbursement=doctor_wallets.pending_disbursement+EXCLUDED.pending_disbursement,updated_at=NOW();
    END IF;
    RETURN 'COMPLETED';
END $$;
REVOKE ALL ON FUNCTION doctor_complete_consultation(UUID,TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION doctor_complete_consultation(UUID,TEXT) TO hellodoctor_api;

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
 UNION ALL SELECT 'TRANSACTION',id FROM public.transactions WHERE appointment_id IN(SELECT id FROM a)
 UNION ALL SELECT 'GRIEVANCE',id FROM public.grievance_reports WHERE consultation_id IN(SELECT id FROM public.consultation_sessions WHERE appointment_id IN(SELECT id FROM a))
 UNION ALL SELECT 'DISBURSEMENT',disbursement_item_id FROM public.transactions WHERE appointment_id IN(SELECT id FROM a) AND disbursement_item_id IS NOT NULL
 UNION SELECT 'DISBURSEMENT',id FROM public.disbursement_items WHERE doctor_id IN(SELECT id FROM profiles WHERE kind='DOCTOR') AND p_kind NOT IN('APPOINTMENT','CONSULTATION')
 UNION SELECT 'WALLET',doctor_id FROM public.doctor_wallets WHERE doctor_id IN(SELECT id FROM profiles WHERE kind='DOCTOR') AND p_kind NOT IN('APPOINTMENT','CONSULTATION')
 UNION SELECT 'PAYOUT_METHOD',doctor_id FROM public.doctor_payout_methods WHERE doctor_id IN(SELECT id FROM profiles WHERE kind='DOCTOR') AND p_kind NOT IN('APPOINTMENT','CONSULTATION')
 UNION SELECT 'PAYOUT_DESTINATION',id FROM public.doctor_payout_destinations WHERE doctor_id IN(SELECT id FROM profiles WHERE kind='DOCTOR') AND p_kind NOT IN('APPOINTMENT','CONSULTATION')
 UNION SELECT 'STATEMENT',id FROM public.monthly_payout_statements WHERE doctor_id IN(SELECT id FROM profiles WHERE kind='DOCTOR') AND p_kind NOT IN('APPOINTMENT','CONSULTATION')
 UNION SELECT 'NOTIFICATION',id FROM public.notifications WHERE user_id=target AND p_kind NOT IN('APPOINTMENT','CONSULTATION')
 UNION SELECT 'DEVICE',device_id FROM public.notification_device_tokens WHERE user_id=target AND p_kind NOT IN('APPOINTMENT','CONSULTATION')
 UNION SELECT 'HEALTH_QUESTION',id FROM public.health_questions WHERE author_patient_id IN(SELECT id FROM profiles WHERE kind='PATIENT') AND p_kind NOT IN('APPOINTMENT','CONSULTATION')
 UNION SELECT 'HEALTH_ANSWER',id FROM public.health_answers WHERE doctor_id IN(SELECT id FROM profiles WHERE kind='DOCTOR') AND p_kind NOT IN('APPOINTMENT','CONSULTATION')
 UNION SELECT 'FINANCIAL_ADJUSTMENT',id FROM public.financial_adjustments WHERE doctor_id IN(SELECT id FROM profiles WHERE kind='DOCTOR') AND p_kind NOT IN('APPOINTMENT','CONSULTATION')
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
END $function$
;

DROP POLICY doctor_articles_published_read ON doctor_articles;
DROP POLICY peer_referrals_insert ON peer_referrals;
DROP VIEW doctor_public_directory;
CREATE VIEW doctor_public_directory WITH (security_barrier=true) AS
 SELECT d.id,d.full_name,d.license_number,d.license_authority,d.license_country,
 d.primary_specialty,d.experience_years,d.current_hospital,d.qualifications,
 d.consultation_fee_video,d.consultation_fee_chat,d.is_on_duty,d.is_verified,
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

DROP POLICY intake_document_patient_remove ON prescription_intake_documents;
CREATE POLICY intake_document_patient_remove ON prescription_intake_documents
    AS RESTRICTIVE FOR DELETE TO hellodoctor_api USING (
    current_setting('app.current_role', true) = 'PATIENT'
    AND fn_patient_profile_owned_by_caller(patient_id, NULLIF(current_setting('app.current_user_id', true), '')::uuid)
    AND EXISTS (
        SELECT 1 FROM appointments a
        WHERE a.id = prescription_intake_documents.appointment_id
          AND (a.status IN ('CONFIRMED', 'WAITING', 'IN_CONSULTATION')
               OR (a.status = 'PENDING_PAYMENT' AND a.hold_expires_at > clock_timestamp()))
    )
);
CREATE POLICY appointment_clinical_intake_payment_expiry_select ON appointment_clinical_intake
    FOR SELECT TO hellodoctor_payment_worker USING (EXISTS (SELECT 1 FROM appointments a
        WHERE a.id = appointment_clinical_intake.appointment_id AND a.status = 'PENDING_PAYMENT'));
CREATE POLICY appointment_clinical_intake_payment_expiry_cleanup ON appointment_clinical_intake
    FOR DELETE TO hellodoctor_payment_worker USING (EXISTS (SELECT 1 FROM appointments a
        WHERE a.id = appointment_clinical_intake.appointment_id AND a.status = 'PENDING_PAYMENT'));
CREATE POLICY prescription_intake_documents_payment_expiry_select ON prescription_intake_documents
    FOR SELECT TO hellodoctor_payment_worker USING (EXISTS (SELECT 1 FROM appointments a
        WHERE a.id = prescription_intake_documents.appointment_id AND a.status = 'PENDING_PAYMENT'));
CREATE POLICY prescription_intake_documents_payment_expiry_cleanup ON prescription_intake_documents
    FOR DELETE TO hellodoctor_payment_worker USING (EXISTS (SELECT 1 FROM appointments a
        WHERE a.id = prescription_intake_documents.appointment_id AND a.status = 'PENDING_PAYMENT'));

UPDATE notification_templates
   SET body_template = 'Admin review of your interrupted consultation is complete. No further financial action is required.'
 WHERE template_key = 'consultation_recovery_resolved_no_settlement' AND locale = 'en';
UPDATE notification_templates
   SET body_template = 'Ukaguzi wa Msimamizi kuhusu ushauri wako uliokatizwa umekamilika. Hakuna hatua zaidi za kifedha zinazohitajika.'
 WHERE template_key = 'consultation_recovery_resolved_no_settlement' AND locale = 'sw';
