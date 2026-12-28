-- The Admin's patient directory counts each patient's visits and finds the
-- newest one. With this index it reads only these three columns.
CREATE INDEX idx_appointments_patient_visits ON appointments (patient_id) INCLUDE (modality, created_at);
