// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

use crate::error::AppError;
use chrono::{DateTime, NaiveDate, Utc};

/// Active deployment accepts Kenyan phone numbers only — validated
/// STRUCTURALLY (country code `+254` plus exactly 9 national digits), never
/// by inferring a carrier from the leading national digit. A prior version
/// of this function required the national number to start with `7` or `1`
/// (an attempt to recognize "mobile" prefixes); that was a product mistake,
/// not a security control — Kenya's numbering plan isn't a fixed allowlist
/// this codebase should hard-code, and real reachability is proven by OTP
/// delivery/verification, not by a prefix guess. See
/// docs/KENYAN_PHONE_NORMALIZATION_VERIFICATION.md.
pub fn validate_phone_number(phone: &str) -> Result<(), AppError> {
    normalize_kenya_phone_number(phone).map(|_| ())
}

pub fn validate_kenya_phone_number(phone: &str) -> Result<(), AppError> {
    normalize_kenya_phone_number(phone).map(|_| ())
}

/// Accepts local (`0` + 9 digits), international (`+254` + 9 digits), or
/// bare international (`254` + 9 digits) forms, tolerating spaces/hyphens/
/// parentheses as presentation formatting. Rejects purely on country code
/// and national-number length (exactly 9 digits) — never on which digit the
/// national number starts with. Always returns the canonical `+254XXXXXXXXX`
/// form (13 characters) on success.
pub fn normalize_kenya_phone_number(phone: &str) -> Result<String, AppError> {
    let clean = phone.trim().replace([' ', '-', '(', ')'], "");
    let invalid = || {
        AppError::FieldValidation {
        field: "phone_number",
        code: "INVALID_KENYAN_PHONE",
        message: "Enter a Kenyan phone number with 9 digits after +254, e.g. +254 712 345 678 or 0712 345 678."
            .into(),
    }
    };
    let national = clean
        .strip_prefix("+254")
        .or_else(|| clean.strip_prefix("254"))
        .or_else(|| clean.strip_prefix('0'))
        .ok_or_else(invalid)?;
    if national.len() != 9 || !national.chars().all(|c| c.is_ascii_digit()) {
        return Err(invalid());
    }
    Ok(format!("+254{national}"))
}

/// The number of a new account (product owner, 2027-01-02): Kenyan mobile
/// numbers start with 07 or 01; staff, whom an Admin approves one by one, may
/// also give a landline (02, 04, 05, 06). This refuses many foreign and
/// invented numbers written with a 0 in front. Accounts that exist keep the
/// number they have: this is checked at sign-up only.
pub fn normalize_new_account_phone(phone: &str, staff: bool) -> Result<String, AppError> {
    let phone = normalize_kenya_phone_number(phone)?;
    let message = if staff {
        "Enter a Kenyan phone number, e.g. 0712 345 678 or 020 123 4567."
    } else {
        "Enter a Kenyan mobile number, e.g. 0712 345 678 or 0112 345 678."
    };
    match phone.as_bytes()[4] {
        b'1' | b'7' => Ok(phone),
        b'2' | b'4'..=b'6' if staff => Ok(phone),
        _ => Err(AppError::FieldValidation {
            field: "phone_number",
            code: "INVALID_KENYAN_PHONE",
            message: message.into(),
        }),
    }
}

/// A person's name (product owner, 2027-01-02): it starts with a letter and has
/// no digits and none of the signs only user names have. "coolboy76", "7amina"
/// and "cool_boy" are refused; "Ng'ang'a", "Anne-Marie", "José" and "Dr. Otieno
/// (Jr)" are names. The length is checked where a name is saved, and a name
/// from before the rule stays until it is changed. Mirrored by `isPersonName`
/// in both apps and in Doctor Web.
pub fn validate_person_name(name: &str) -> Result<(), AppError> {
    let odd = |c: char| c.is_numeric() || (c.is_ascii_punctuation() && !"'(),-.`".contains(c));
    if name.trim().starts_with(char::is_alphabetic) && !name.contains(odd) {
        return Ok(());
    }
    Err(AppError::FieldValidation {
        field: "full_name",
        code: "INVALID_NAME",
        message: "Use letters for the name, without numbers or signs like @ or _.".into(),
    })
}

/// Canonical form used for every email lookup and for storage: trimmed and
/// ASCII-lowercased. Non-ASCII input is returned trimmed but otherwise
/// unchanged, so it can never equal a stored (always ASCII) address. Unicode
/// lowercasing is deliberately not used: it maps lookalikes onto plain ASCII
/// (e.g. the Kelvin sign U+212A becomes "k"), the "Unicode = SPOTIFY" class
/// of account confusion.
/// A patient's residential address: required at self-registration, 3-300
/// characters after trimming, no control characters. Returns the trimmed value.
pub fn validate_residential_address(address: &str) -> Result<String, AppError> {
    let clean = address.trim();
    let count = clean.chars().count();
    if !(3..=300).contains(&count) || clean.chars().any(char::is_control) {
        return Err(AppError::Validation(
            "Enter your residential address (3 to 300 characters).".into(),
        ));
    }
    Ok(clean.to_owned())
}

/// The counties the programme works in (product owner, 2027-01-02): where
/// patients live, and where new Peer Navigators work.
pub const PROGRAMME_COUNTIES: [&str; 2] = ["Kisumu", "Nairobi"];

/// One of [`PROGRAMME_COUNTIES`], whatever the case and the spaces around it.
pub fn programme_county(raw: &str) -> Result<&'static str, AppError> {
    crate::domain::facilities::canonical_county(raw)
        .filter(|county| PROGRAMME_COUNTIES.contains(county))
        .ok_or_else(|| AppError::Validation("Choose Kisumu or Nairobi.".into()))
}

/// The date of birth of whoever signs up as a Doctor or a Peer Navigator, by
/// the same rule as for patients: 18 to 120 years old, by Kenya's date.
/// Versions of the apps from before 2026-12-26 send none.
pub fn validate_staff_date_of_birth(
    date_of_birth: Option<NaiveDate>,
    now: DateTime<Utc>,
) -> Result<Option<NaiveDate>, AppError> {
    let Some(date) = date_of_birth else {
        return Ok(None);
    };
    let age = super::kenya_time::age_on(date, super::kenya_time::kenya_today(now));
    if (18..=120).contains(&age) {
        return Ok(Some(date));
    }
    Err(AppError::FieldValidation {
        field: "date_of_birth",
        code: "INVALID_DATE_OF_BIRTH",
        message: "You must be at least 18 years old to register. Check your date of birth.".into(),
    })
}

pub fn normalize_email(email: &str) -> String {
    let trimmed = email.trim();
    if trimmed.is_ascii() {
        trimmed.to_ascii_lowercase()
    } else {
        trimmed.to_string()
    }
}

pub fn validate_email(email: &str) -> Result<(), AppError> {
    let clean = email.trim();
    let invalid = || AppError::Validation("Enter a valid email address.".into());
    if clean.is_empty() || clean.chars().count() > 255 {
        return Err(invalid());
    }
    // Printable ASCII only: no lookalike letters (Cyrillic "е", Kelvin sign),
    // no invisible characters and no Unicode case-folding surprises.
    if !clean.bytes().all(|b| (0x21..=0x7e).contains(&b)) {
        return Err(AppError::Validation(
            "Use an email address with standard letters (A-Z), digits and symbols only.".into(),
        ));
    }
    let mut parts = clean.split('@');
    let (local, domain) = match (parts.next(), parts.next(), parts.next()) {
        (Some(local), Some(domain), None) => (local, domain),
        _ => return Err(invalid()),
    };
    if local.is_empty() || domain.len() < 3 {
        return Err(invalid());
    }
    if !domain.contains('.') || domain.starts_with('.') || domain.ends_with('.') {
        return Err(invalid());
    }
    // Require a genuine TLD shape: the label after the last `.` must be
    // alphabetic-only and at least 2 characters. Without this, a degenerate
    // domain like "a@b.c" (a single-character, non-alphabetic-checked "TLD")
    // previously passed — "proper domain names" per the user's own request.
    let tld = domain.rsplit('.').next().unwrap_or("");
    if tld.chars().count() < 2 || !tld.chars().all(|c| c.is_ascii_alphabetic()) {
        return Err(invalid());
    }
    Ok(())
}

/// Minimum length for any doctor-set password. `auth_handlers::doctor_register`
/// previously had its own separate, stricter, hardcoded 12-128 character
/// check that ran *before* this function — meaning the 12-char minimum
/// silently won over this 8-char policy (12 > 8 always binds first),
/// directly contradicting the explicitly requested "8 characters with a
/// proper combination" policy. That redundant check was removed; this
/// function is now the single source of truth for Doctor password strength.
const MIN_PASSWORD_LENGTH: usize = 8;

/// Broad punctuation/symbol class for the password-strength special-character
/// requirement below — deliberately wide (not a narrow whitelist) so it
/// doesn't arbitrarily reject a password someone naturally chose.
const SPECIAL_CHARS: &str = "!@#$%^&*()_+-=[]{};:,.<>/?\\|~`'\"";

/// Doctor registration/password-setting strength check: at least
/// `MIN_PASSWORD_LENGTH` characters, with at least one uppercase letter, one
/// lowercase letter, one digit, and one special character. Deliberately has
/// no maximum-length cap — capping a password's maximum length is a known
/// anti-pattern (it limits, not strengthens, passphrase-style passwords),
/// and nothing else in this codebase does it either. Scoped to Doctor
/// self-service registration only — patient login is OTP-based (no password
/// at all) and admin accounts are seeded/managed, not self-service.
pub fn validate_password_strength(password: &str) -> Result<(), AppError> {
    let mut missing = Vec::new();
    if password.chars().count() < MIN_PASSWORD_LENGTH {
        missing.push(format!("at least {MIN_PASSWORD_LENGTH} characters"));
    }
    if !password.chars().any(|c| c.is_ascii_uppercase()) {
        missing.push("an uppercase letter".to_string());
    }
    if !password.chars().any(|c| c.is_ascii_lowercase()) {
        missing.push("a lowercase letter".to_string());
    }
    if !password.chars().any(|c| c.is_ascii_digit()) {
        missing.push("a digit".to_string());
    }
    if !password.chars().any(|c| SPECIAL_CHARS.contains(c)) {
        missing.push("a special character".to_string());
    }
    if !missing.is_empty() {
        return Err(AppError::Validation(format!(
            "Password must contain {}.",
            missing.join(", ")
        )));
    }
    if super::common_passwords::is_common(password) {
        return Err(AppError::Validation(
            "This password is too easy to guess. Please choose a different one.".into(),
        ));
    }
    Ok(())
}

/// Shared free-text validator: trims, strips control characters other than
/// `\n`/`\r`/`\t` (defense against garbage/binary paste — not an XSS
/// concern; neither the Flutter app nor the admin-web/React UI renders raw
/// HTML anywhere, confirmed before this was written, so there is no
/// stored-XSS rendering vector here), and rejects anything over `max_len`
/// *characters* (not bytes, so multi-byte UTF-8 content isn't penalized).
/// Returns the cleaned value so callers can store the trimmed/sanitized
/// version rather than the raw input.
pub fn validate_text_field(
    value: &str,
    field_name: &str,
    max_len: usize,
) -> Result<String, AppError> {
    let cleaned: String = value
        .trim()
        .chars()
        .filter(|c| !c.is_control() || matches!(c, '\n' | '\r' | '\t'))
        // Bidirectional embedding/override/isolate controls (2026-11-14 security
        // review): they make displayed text differ from what was sent ("Trojan
        // source" spoofing) and have no legitimate use in English or Kiswahili.
        .filter(|c| !matches!(c, '\u{202A}'..='\u{202E}' | '\u{2066}'..='\u{2069}'))
        .collect();
    if cleaned.chars().count() > max_len {
        return Err(AppError::Validation(format!(
            "{field_name} must not exceed {max_len} characters."
        )));
    }
    Ok(cleaned)
}

#[cfg(test)]
mod bidi_tests {
    use super::validate_text_field;
    #[test]
    fn text_fields_strip_bidirectional_overrides_but_keep_emoji_joiners() {
        let cleaned = validate_text_field(
            "pay\u{202E}gpj.exe \u{2066}x\u{2069} \u{1F469}\u{200D}\u{2695}",
            "Message",
            2000,
        )
        .unwrap();
        assert_eq!(cleaned, "paygpj.exe x \u{1F469}\u{200D}\u{2695}");
    }
}

/// `validate_text_field` for text an Admin writes (notes, reasons): also
/// refuses HTML tags, script links and invisible formatting characters
/// (`sanitize::content_issue`). Private patient and doctor text keeps
/// `validate_text_field`, which stores what they typed; text they publish
/// uses [`validate_published_text`].
pub fn validate_admin_text_field(
    value: &str,
    field_name: &str,
    max_len: usize,
) -> Result<String, AppError> {
    let cleaned = validate_text_field(value, field_name, max_len)?;
    crate::sanitize::check_content(field_name, &cleaned, crate::sanitize::TextKind::Paragraphs)?;
    Ok(cleaned)
}

/// Text that patients, doctors and Peer Navigators publish to other people:
/// open questions and their answers. Invisible formatting characters are
/// dropped (copied text often carries some), then it must hold 1 to `max_len`
/// characters without HTML tags or script links, so every reader, present or
/// future, gets plain text.
pub fn validate_published_text(
    value: &str,
    field_name: &str,
    max_len: usize,
) -> Result<String, AppError> {
    let visible = value
        .replace(['\u{2028}', '\u{2029}'], "\n")
        .replace(['\u{200B}', '\u{FEFF}'], "");
    let cleaned = validate_text_field(&visible, field_name, max_len)?;
    let text = cleaned.trim();
    if text.is_empty() {
        return Err(AppError::Validation(format!(
            "{field_name} must contain 1-{max_len} characters."
        )));
    }
    if crate::sanitize::content_issue(text, crate::sanitize::TextKind::Paragraphs).is_some() {
        return Err(AppError::Validation(format!(
            "{field_name} must be plain text, without HTML tags or script links."
        )));
    }
    Ok(text.to_owned())
}

#[cfg(test)]
mod published_text_tests {
    use super::validate_published_text;

    #[test]
    fn hidden_characters_are_dropped_and_ordinary_text_is_kept() {
        for (typed, stored) in [
            ("  Is\0 it\u{202E} safe?\u{200B} ", "Is it safe?"),
            ("One\u{2028}Two\nThree", "One\nTwo\nThree"),
            ("CD4 < 200, <3 & 'thanks'", "CD4 < 200, <3 & 'thanks'"),
            ("Dozi ya PrEP — kila siku 💊", "Dozi ya PrEP — kila siku 💊"),
        ] {
            assert_eq!(validate_published_text(typed, "Text", 40).unwrap(), stored);
        }
        assert!(validate_published_text(&"é".repeat(40), "Text", 40).is_ok());
    }

    #[test]
    fn empty_too_long_and_active_text_is_refused() {
        let long = "x".repeat(41);
        for refused in [
            "",
            " \0\u{202E}\u{FEFF} ",
            long.as_str(),
            "<script>alert(1)</script>",
            "<img src=x onerror=alert(1)>",
            // Split by a character that is dropped before the check.
            "<\0script>",
            "<\u{200B}script>",
            "[x](java\nscript:alert(1))",
        ] {
            assert!(
                validate_published_text(refused, "Text", 40).is_err(),
                "{refused:?}"
            );
        }
    }
}

pub fn validate_license_number(license: &str) -> Result<(), AppError> {
    let clean = license.trim();
    if clean.is_empty() || clean.len() < 3 {
        Err(AppError::Validation(
            "KMPDC registration number is required and must be at least 3 characters.".into(),
        ))
    } else {
        Ok(())
    }
}

/// Pure syntax checks on the `accepted_documents` array a Doctor submits at
/// registration: known type strings, no duplicate type, non-empty version.
/// Whether the submitted set actually matches what's *currently* required is
/// a DB-backed question and stays inline in `auth_handlers::doctor_register`,
/// matching how that handler already checks duplicate license/phone/email
/// directly rather than inside this file.
pub fn validate_accepted_documents(submitted: &[(String, String)]) -> Result<(), AppError> {
    const KNOWN_TYPES: [&str; 5] = [
        "DOCTOR_TERMS",
        "PRIVACY_NOTICE",
        "PROFESSIONAL_VERIFICATION_DECLARATION",
        "TELEMEDICINE_PRACTITIONER_POLICY",
        "MARKETING_COMMUNICATIONS",
    ];
    let invalid = || {
        AppError::Validation(
            "Each accepted document requires a known document type and a non-empty version.".into(),
        )
    };
    if submitted.is_empty() {
        return Err(invalid());
    }
    for (doc_type, version) in submitted {
        if !KNOWN_TYPES.contains(&doc_type.as_str()) {
            return Err(invalid());
        }
        if version.trim().is_empty() || version.chars().count() > 20 {
            return Err(invalid());
        }
    }
    let mut seen = std::collections::HashSet::new();
    if !submitted.iter().all(|(doc_type, _)| seen.insert(doc_type)) {
        return Err(AppError::Validation(
            "Each document type may only be accepted once.".into(),
        ));
    }
    Ok(())
}

pub fn validate_slot_times(start: DateTime<Utc>, end: DateTime<Utc>) -> Result<(), AppError> {
    if end <= start {
        return Err(AppError::Validation(
            "Slot end time must be strictly after slot start time.".into(),
        ));
    }
    if start < Utc::now() {
        return Err(AppError::Validation(
            "Slot start time cannot be in the past.".into(),
        ));
    }
    Ok(())
}

#[cfg(test)]
mod kenya_phone_tests {
    use super::*;
    #[test]
    fn kenya_numbers_are_normalized_and_reject_non_digits_or_wrong_country() {
        assert_eq!(
            normalize_kenya_phone_number("0711 884-920").unwrap(),
            "+254711884920"
        );
        assert_eq!(
            normalize_kenya_phone_number("+254111884920").unwrap(),
            "+254111884920"
        );
        // "+254211884920": national number "211884920" is a structurally
        // valid 9-digit Kenyan number starting with "2" — the prefix-agnostic
        // rule accepts it. This used to be in the rejection list under the
        // old (removed) 7/1-prefix restriction; that was the bug.
        assert_eq!(
            normalize_kenya_phone_number("+254211884920").unwrap(),
            "+254211884920"
        );
        for invalid in [
            "+8801711884920", // wrong country code
            "+25471188492",   // only 8 national digits
            "+25471188492a",  // non-digit in national number
            "07abcdefgh",     // non-digit local number
            "é254711884920",  // no recognized country/trunk prefix at all
        ] {
            assert!(normalize_kenya_phone_number(invalid).is_err(), "{invalid}");
        }
    }
}

#[cfg(test)]
mod person_name_tests {
    use super::*;

    #[test]
    fn a_name_has_letters_and_no_digits() {
        for name in [
            "Amina Wanjiru",
            " Ng'ang'a ",
            "Ng’ang’a",
            "Anne-Marie",
            "José Óscar",
            "Dr. Otieno, M. (Jr)",
            "محمد",
        ] {
            assert!(validate_person_name(name).is_ok(), "{name}");
        }
        for other in [
            "coolboy76",
            "76coolboy",
            "Cool 7 Boy",
            "Amina ٣",
            "Amina²",
            "cool_boy",
            "@amina",
            "amina@example.test",
            "<b>Amina</b>",
            "-Amina",
            "...",
            "",
        ] {
            assert!(validate_person_name(other).is_err(), "{other}");
        }
    }
}

#[cfg(test)]
mod new_account_phone_tests {
    use super::*;

    #[test]
    fn a_new_account_needs_a_kenyan_number() {
        let taken = |phone: &str, staff| normalize_new_account_phone(phone, staff).is_ok();
        // New mobile blocks (014, 018 in 2026) need no change here.
        for mobile in ["0712 345 678", "+254140123456", "254182000111"] {
            assert!(taken(mobile, false), "{mobile}");
            assert!(taken(mobile, true), "{mobile}");
        }
        for landline in ["020 341 3710", "+254412345678", "0572345678"] {
            assert!(!taken(landline, false), "{landline}");
            assert!(taken(landline, true), "{landline}");
        }
        for other in [
            "0999999999",
            "0000000000",
            "0312345678",
            "0812345678",
            "+8801712345678",
            "01712345678",
            "+256772123456",
            "+255712345678",
            "+1 202 555 0143",
        ] {
            assert!(!taken(other, false), "{other}");
            assert!(!taken(other, true), "{other}");
        }
    }
}

#[cfg(test)]
mod phone_digit_tests {
    use super::*;

    #[test]
    fn rejects_right_shape_wrong_content_phone_numbers() {
        // Right prefix and length, but not actually all-digit — previously
        // slipped through since only the shape (prefix + length) was checked.
        assert!(validate_phone_number("+8801abcdefgh").is_err());
        assert!(validate_phone_number("0170000000a").is_err());
        assert!(validate_phone_number("+25471234567a").is_err());
    }

    #[test]
    fn accepts_kenya_numbers_and_rejects_legacy_country_numbers() {
        // Foreign-country inputs must not become Kenya accounts.
        assert!(validate_phone_number("+8801712345678").is_err());
        // "01712345678": stripping the leading local "0" leaves 10 national
        // digits, not 9 — rejected on length, not because "1" isn't 7/1-ish.
        assert!(validate_phone_number("01712345678").is_err());
        assert!(validate_phone_number("+254712345678").is_ok());
        assert!(validate_phone_number("0712345678").is_ok());
    }

    #[test]
    fn strips_parentheses_as_well_as_spaces_and_hyphens() {
        assert_eq!(
            normalize_kenya_phone_number("+254 (712) 345 678").unwrap(),
            "+254712345678"
        );
        assert_eq!(
            normalize_kenya_phone_number("0712-(345)-678").unwrap(),
            "+254712345678"
        );
    }

    #[test]
    fn rejects_by_length_not_by_leading_digit() {
        // +25420341371: the real bug report. National part "20341371" is
        // only 8 digits — rejected for LENGTH, never because it starts "20"
        // rather than "7"/"1". The prefix restriction that used to also
        // reject this is gone; length is the only remaining reason.
        assert!(normalize_kenya_phone_number("+25420341371").is_err());
        // The structurally-complete 9-digit version of the same leading
        // digits must now PASS — this is the prefix-agnostic proof.
        assert_eq!(
            normalize_kenya_phone_number("+254203413710").unwrap(),
            "+254203413710"
        );
        assert_eq!(
            normalize_kenya_phone_number("0203413710").unwrap(),
            "+254203413710"
        );
        // Bare "254" + 9 digits (no leading "+") is explicitly supported —
        // see docs/KENYAN_PHONE_NORMALIZATION_VERIFICATION.md.
        assert_eq!(
            normalize_kenya_phone_number("254712345678").unwrap(),
            "+254712345678"
        );
        // Other wrong-length shapes.
        assert!(normalize_kenya_phone_number("+2542034137100").is_err()); // 10 digits
        assert!(normalize_kenya_phone_number("071234567").is_err()); // 8 digits
        assert!(normalize_kenya_phone_number("07123456789").is_err()); // 10 digits
        assert!(normalize_kenya_phone_number("+254").is_err());
        assert!(normalize_kenya_phone_number("").is_err());
    }

    #[test]
    fn invalid_number_returns_field_validation_with_stable_code() {
        match normalize_kenya_phone_number("+25420341371") {
            Err(AppError::FieldValidation { field, code, .. }) => {
                assert_eq!(field, "phone_number");
                assert_eq!(code, "INVALID_KENYAN_PHONE");
            }
            other => panic!("expected AppError::FieldValidation, got {other:?}"),
        }
    }
}

#[cfg(test)]
mod email_tld_tests {
    use super::*;

    #[test]
    fn rejects_degenerate_domains() {
        assert!(validate_email("a@b.c").is_err(), "single-char TLD");
        assert!(validate_email("a@b.c1").is_err(), "non-alphabetic TLD");
        assert!(validate_email("a@b.").is_err(), "empty TLD");
    }

    #[test]
    fn accepts_realistic_addresses() {
        for addr in [
            "admin@hellodoctor.health",
            "sabrina.akter@hellodoctor.health",
            "doctor@example.co.ke",
            "patient@example.com",
        ] {
            assert!(validate_email(addr).is_ok(), "{addr}");
        }
    }
}

#[cfg(test)]
mod password_strength_tests {
    use super::*;

    #[test]
    fn rejects_too_short() {
        assert!(validate_password_strength("Ab1!def").is_err()); // 7 chars
    }

    #[test]
    fn rejects_missing_uppercase() {
        assert!(validate_password_strength("abcdefg1!").is_err());
    }

    #[test]
    fn rejects_missing_lowercase() {
        assert!(validate_password_strength("ABCDEFG1!").is_err());
    }

    #[test]
    fn rejects_missing_digit() {
        assert!(validate_password_strength("Abcdefgh!").is_err());
    }

    #[test]
    fn rejects_missing_special_character() {
        assert!(validate_password_strength("Abcdefg1").is_err());
    }

    #[test]
    fn accepts_valid_password() {
        assert!(validate_password_strength("Mango&Lantern7").is_ok());
    }

    #[test]
    fn rejects_a_common_password_that_follows_every_rule() {
        for password in ["Password1!", "Abcdefg1!"] {
            let refused = validate_password_strength(password).unwrap_err();
            assert!(refused.to_string().contains("too easy to guess"));
        }
    }

    #[test]
    fn does_not_cap_maximum_length() {
        let long_but_valid = format!("Ab1!{}", "x".repeat(200));
        assert!(validate_password_strength(&long_but_valid).is_ok());
    }
}

#[cfg(test)]
mod text_field_tests {
    use super::*;

    #[test]
    fn trims_and_accepts_within_limit() {
        assert_eq!(
            validate_text_field("  hello  ", "field", 10).unwrap(),
            "hello"
        );
    }

    #[test]
    fn rejects_over_limit_by_character_count_not_bytes() {
        // "é" is 2 bytes in UTF-8 but 1 character — the limit must be
        // character-based so multi-byte content isn't unfairly penalized.
        let value = "é".repeat(10);
        assert!(validate_text_field(&value, "field", 10).is_ok());
        assert!(validate_text_field(&value, "field", 9).is_err());
    }

    #[test]
    fn strips_control_characters_but_keeps_newlines_tabs() {
        let value = "line one\nline two\ttabbed\u{0007}bell";
        let cleaned = validate_text_field(value, "field", 100).unwrap();
        assert!(cleaned.contains('\n'));
        assert!(cleaned.contains('\t'));
        assert!(!cleaned.contains('\u{0007}'));
    }
}

#[cfg(test)]
mod email_canonical_tests {
    use super::{normalize_email, programme_county, validate_email};

    #[test]
    fn lookalikes_never_collapse_onto_ascii_accounts() {
        assert_eq!(
            normalize_email("  Admin@HelloDoctor.Health "),
            "admin@hellodoctor.health"
        );
        // Kelvin sign: Unicode lowercasing would turn it into "k".
        assert_ne!(
            normalize_email("\u{212A}evin@example.org"),
            "kevin@example.org"
        );
        assert_ne!(
            normalize_email("admin@h\u{0435}llodoctor.health"),
            "admin@hellodoctor.health"
        );
        for bad in [
            "\u{212A}evin@example.org",
            "admin@h\u{0435}llodoctor.health",
            "a\u{200B}b@example.org",
            "\u{FF46}ull@example.org",
        ] {
            assert!(validate_email(bad).is_err(), "{bad:?}");
        }
        assert!(validate_email("first.last+ops@example.co.ke").is_ok());
    }

    #[test]
    fn the_programme_works_in_kisumu_and_nairobi() {
        assert_eq!(programme_county("  nairobi ").unwrap(), "Nairobi");
        assert_eq!(programme_county("KISUMU").unwrap(), "Kisumu");
        for refused in ["Siaya", "Mombasa", "", "  ", "Kisumu City", "Atlantis"] {
            assert!(programme_county(refused).is_err(), "{refused:?}");
        }
    }
}
