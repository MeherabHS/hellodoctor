-- Open questions for Peer Navigators (product owner, 2026-12-24). A patient
-- asks either the doctors or the Peer Navigators; each kind answers only the
-- questions sent to it, under the same rules (one answer, reviewed by Admins,
-- the asker never shown).

-- 1. Who a question was sent to. Every earlier question was for the doctors.
ALTER TABLE health_questions
    ADD COLUMN channel TEXT NOT NULL DEFAULT 'DOCTOR' CHECK (channel IN ('DOCTOR', 'PEER')),
    ADD CONSTRAINT health_questions_id_channel_key UNIQUE (id, channel);
-- SELECT on this table is granted column by column
-- (20261026000001_canonical_user_isolation): the asker stays unreadable.
GRANT SELECT (channel) ON health_questions TO hellodoctor_api;

-- 2. An answer has exactly one author, a doctor or a Peer Navigator. The key
--    on (question_id, channel) ties it to a question sent to that kind of
--    author, and fixes the channel of an answered question.
ALTER TABLE health_answers
    ALTER COLUMN doctor_id DROP NOT NULL,
    ADD COLUMN peer_id UUID REFERENCES peer_profiles(id) ON DELETE RESTRICT,
    ADD CONSTRAINT health_answers_one_author CHECK (num_nonnulls(doctor_id, peer_id) = 1);
ALTER TABLE health_answers
    ADD COLUMN channel TEXT NOT NULL
        GENERATED ALWAYS AS (CASE WHEN peer_id IS NULL THEN 'DOCTOR' ELSE 'PEER' END) STORED,
    ADD CONSTRAINT health_answers_question_channel_fkey
        FOREIGN KEY (question_id, channel) REFERENCES health_questions (id, channel);

-- 3. Only an approved Peer Navigator answers, as themself, and only the one
--    who answered closes the question. The doctors' policies are unchanged.
CREATE POLICY health_answers_peer_write ON health_answers FOR INSERT TO hellodoctor_api
    WITH CHECK (current_setting('app.current_role', true) = 'PEER'
        AND peer_id = fn_current_peer_profile_id()
        AND EXISTS (SELECT 1 FROM peer_profiles p
            WHERE p.id = health_answers.peer_id AND p.approval_status = 'APPROVED'));
CREATE POLICY health_questions_peer_status_update ON health_questions FOR UPDATE TO hellodoctor_api
    USING (EXISTS (SELECT 1 FROM health_answers a
        WHERE a.question_id = health_questions.id AND a.peer_id = fn_current_peer_profile_id()))
    WITH CHECK (status IN ('OPEN', 'ANSWERED', 'CLOSED'));

-- 4. An Admin's review may not change who answered, for peers either.
CREATE OR REPLACE FUNCTION guard_health_answer_audit() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF current_setting('app.current_role', true) = 'ADMIN'
     AND (NEW.answer_text IS DISTINCT FROM OLD.answer_text
          OR NEW.doctor_id IS DISTINCT FROM OLD.doctor_id
          OR NEW.peer_id IS DISTINCT FROM OLD.peer_id
          OR NEW.question_id IS DISTINCT FROM OLD.question_id
          OR NEW.created_at IS DISTINCT FROM OLD.created_at
          OR NEW.updated_at IS DISTINCT FROM OLD.updated_at) THEN
    RAISE EXCEPTION 'An Admin review may change only the audit status of an answer'
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END $$;
