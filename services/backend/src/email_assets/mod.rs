//! The pictures in transactional emails: the logo, the bead divider and one
//! header picture per template. Served by the API (product owner,
//! 2026-12-23) so every email shows them wherever the website is hosted;
//! production points `EMAIL_ASSET_BASE_URL` at
//! `https://<API_HOST>/api/v1/email-assets`. Built into the binary from a
//! fixed list of names: nothing is read from disk, any other name is a 404.

use axum::extract::Path;
use axum::http::header;
use axum::response::{IntoResponse, Response};

use crate::error::AppError;

/// One picture's bytes, by its exact file name.
pub fn asset(name: &str) -> Option<&'static [u8]> {
    let bytes: &'static [u8] = match name {
        "email-logo.png" => include_bytes!("email-logo.png"),
        "email-beads.png" => include_bytes!("email-beads.png"),
        "hero-consultation.png" => include_bytes!("hero-consultation.png"),
        "hero-doctor-application.png" => include_bytes!("hero-doctor-application.png"),
        "hero-doctor-approved.png" => include_bytes!("hero-doctor-approved.png"),
        "hero-doctor-rejected.png" => include_bytes!("hero-doctor-rejected.png"),
        "hero-peer.png" => include_bytes!("hero-peer.png"),
        "hero-security.png" => include_bytes!("hero-security.png"),
        "hero-welcome.png" => include_bytes!("hero-welcome.png"),
        _ => return None,
    };
    Some(bytes)
}

/// `GET /api/v1/email-assets/:name`: one picture, cacheable for a week. No
/// sign-in: mail clients and their image proxies fetch it anonymously.
pub async fn serve(Path(name): Path<String>) -> Result<Response, AppError> {
    let Some(bytes) = asset(&name) else {
        return Err(AppError::NotFound("Not found.".into()));
    };
    let headers = [
        (header::CONTENT_TYPE, "image/png"),
        (header::CACHE_CONTROL, "public, max-age=604800"),
    ];
    Ok((headers, bytes).into_response())
}

#[cfg(test)]
mod tests {
    use super::asset;

    const PNG: [u8; 8] = [0x89, b'P', b'N', b'G', 0x0d, 0x0a, 0x1a, 0x0a];

    /// Every picture a template names is served, as a PNG. A header picture
    /// is named `hero-*.svg` in the templates and served as `hero-*.png`.
    #[test]
    fn every_picture_the_templates_name_is_served() {
        let templates = include_str!("../services/email_templates.rs");
        let mut names = Vec::new();
        for part in templates.split('"') {
            let picture = part.starts_with("hero-") || part.starts_with("email-");
            if picture && (part.ends_with(".svg") || part.ends_with(".png")) {
                names.push(part.replace(".svg", ".png"));
            }
        }
        assert!(names.len() >= 3, "pictures found: {names:?}");
        for name in names {
            let png = asset(&name).is_some_and(|b| b.starts_with(&PNG));
            assert!(png, "{name}");
        }
    }

    #[test]
    fn other_names_are_not_served() {
        for name in ["", "email-logo", "../Cargo.toml", "hero-security.svg"] {
            assert!(asset(name).is_none(), "{name}");
        }
    }
}
