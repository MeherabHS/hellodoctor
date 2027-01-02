-- The county a patient lives in (product owner, 2027-01-02): the programme
-- works in Kisumu and Nairobi and compares them. Chosen at sign-up, or once
-- in the app by those who signed up before. Empty until then, and emptied
-- again when the account is erased.
ALTER TABLE patient_profiles ADD COLUMN county TEXT
    CONSTRAINT patient_county CHECK (county IN ('Kisumu', 'Nairobi'));
