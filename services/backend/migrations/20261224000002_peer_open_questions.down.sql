-- Refuses to run while the Peer Navigator channel is in use: going back would
-- lose questions and answers.
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM health_questions WHERE channel = 'PEER') THEN
    RAISE EXCEPTION 'Peer Navigator questions exist; removing the channel would lose them';
  END IF;
END $$;

REVOKE UPDATE (status, updated_at) ON health_questions FROM hellodoctor_api;
GRANT UPDATE ON health_questions TO hellodoctor_api;
DROP POLICY health_questions_author_closes ON health_questions;
CREATE POLICY health_questions_status_update ON health_questions
    FOR UPDATE TO hellodoctor_api
    USING (EXISTS (SELECT 1 FROM health_answers a WHERE a.question_id = health_questions.id AND a.doctor_id IN (SELECT id FROM doctor_profiles WHERE user_id = NULLIF(current_setting('app.current_user_id', true), '')::uuid)))
    WITH CHECK (status IN ('OPEN','ANSWERED','CLOSED'));
DROP POLICY health_answers_channel_read ON health_answers;
DROP POLICY health_questions_channel_read ON health_questions;
DROP POLICY health_answers_peer_write ON health_answers;
CREATE OR REPLACE FUNCTION guard_health_answer_audit() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF current_setting('app.current_role', true) = 'ADMIN'
     AND (NEW.answer_text IS DISTINCT FROM OLD.answer_text
          OR NEW.doctor_id IS DISTINCT FROM OLD.doctor_id
          OR NEW.question_id IS DISTINCT FROM OLD.question_id
          OR NEW.created_at IS DISTINCT FROM OLD.created_at
          OR NEW.updated_at IS DISTINCT FROM OLD.updated_at) THEN
    RAISE EXCEPTION 'An Admin review may change only the audit status of an answer'
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END $$;
ALTER TABLE health_answers
    DROP CONSTRAINT health_answers_question_channel_fkey,
    DROP COLUMN channel,
    DROP CONSTRAINT health_answers_one_author,
    DROP COLUMN peer_id,
    ALTER COLUMN doctor_id SET NOT NULL;
ALTER TABLE health_questions
    DROP CONSTRAINT health_questions_id_channel_key,
    DROP COLUMN channel;
