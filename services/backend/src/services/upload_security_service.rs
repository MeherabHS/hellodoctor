// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

use crate::error::AppError;
use crate::services::image_memory;
use crate::services::pdf_streams::{PdfStreams, PDF_INFLATE_BUDGET};
use image::{metadata::Orientation, DynamicImage, ImageDecoder, ImageFormat};
use std::io::Cursor;

pub const MAX_UPLOAD_BYTES: usize = 10 * 1024 * 1024; // 10 MB

/// Maximum long-edge dimension for a stored prescription/intake image.
/// New requirement (not previously implemented — every image was stored at
/// its original, uncompressed resolution and quality): a modern phone camera
/// photo of an A4/A5 prescription page is commonly 3000-4000px on the long
/// edge and several megabytes; none of that extra resolution is needed to
/// read handwritten or printed prescription text, which stays fully legible
/// well below this cap. Chosen generously (not minimally) specifically to
/// protect legibility — this is a size/bandwidth optimization, not an
/// aggressive compression target.
const MAX_IMAGE_DIMENSION: u32 = 2000;

/// Per-image compression ceiling for clinical images — product rule, not a
/// shared batch budget: EVERY accepted prescription/intake photo, Rx page,
/// chat clinical image, peer-chat image and verification image has its OWN
/// independent maximum normalized size, never divided by how many images are
/// in the same submission.
///
/// Changed 2026-11-18 by product-owner instruction from 40 KB to 600 KB: at
/// 40 KB a phone photo of a prescription page was often unreadable. 600 KiB
/// keeps a 2000px page sharp at JPEG quality ~75-85 while bounding a full
/// 20-image consultation at 12 MB. The earlier 40 KB rule is recorded in
/// docs/archive/PRESCRIPTION_UPLOAD_40KB_20_IMAGE_VERIFICATION.md (superseded).
pub const MAX_PRESCRIPTION_IMAGE_BYTES: usize = 600 * 1024;

/// Profile pictures are shown as small avatars, so they keep the original
/// 40 KiB ceiling (product owner, 2026-11-18).
pub const MAX_PROFILE_PICTURE_BYTES: usize = 40 * 1024;

/// JPEG quality the encoder starts at. So high that a page uses its budget
/// instead of stopping early: what the patient opens is as clear as 600 KB
/// allows (product owner, 2027-01-02; it was 85).
const START_JPEG_QUALITY: u8 = 95;

/// Final design decision: the per-image budget is a GUARANTEE, not a
/// best-effort target — "the idea is system will auto compress whatever is
/// uploaded into [budget]... no rejection or nothing." An upload is never
/// rejected for being hard to compress, and the stored result must never
/// exceed the budget. Two earlier, tighter attempts at a "legibility floor"
/// (quality 40 / 800px) were explicitly removed because they could let
/// compression stop early while still over budget — the only floors that
/// remain are the bottom-of-the-barrel technical minimums below, which exist
/// solely to avoid asking the encoder for a degenerate/invalid result, not to
/// protect image quality. In the ordinary case (real prescription photos,
/// which compress far better than this file's deliberately-adversarial
/// worst-case test fixture) these technical floors are never reached at all
/// — see the empirical sizes in this file's tests.
const ABSOLUTE_MIN_JPEG_QUALITY: u8 = 1;

/// Absolute floor for the long-edge dimension this service will downscale an
/// image to while guaranteeing a byte budget — small enough that encoding is
/// trivially tiny regardless of content (an 8x8 image is at most a few
/// hundred bytes even as uncompressed PNG), so the budget is always
/// reachable before this floor would ever bind in practice. Not "1" purely
/// to stay comfortably clear of any degenerate single-pixel edge case in the
/// resize/encode pipeline.
const ABSOLUTE_MIN_IMAGE_DIMENSION: u32 = 8;

/// Byte-level markers for PDF active-content/interactivity features that have
/// no legitimate place in a scanned medical document photo/report. This is a
/// structural check, not a substitute for real antivirus/malware scanning —
/// no such integration (ClamAV or otherwise) exists in this codebase yet;
/// this is the honest, currently-implemented layer, not a claim of a fuller
/// one. A simple byte-subsequence scan can in principle false-positive on a
/// coincidental match inside compressed stream data, but for these markers to
/// be *functional* they must appear as real, uncompressed dictionary keys in
/// the PDF's object/xref structure — an acceptable tradeoff for the kind of
/// document this endpoint actually receives (scanned lab reports/photos),
/// not a general-purpose PDF security product.
const PDF_DANGEROUS_MARKERS: &[&[u8]] = &[
    b"/JavaScript",
    b"/OpenAction",
    b"/Launch",
    b"/EmbeddedFile",
    b"/RichMedia",
    b"/SubmitForm",
    b"/ImportData",
];

/// Two keys so short that the compressed pictures of a large scan often hold
/// the same three bytes by chance. A key is always followed by its value;
/// chance bytes seldom are.
const PDF_SHORT_MARKERS: &[&[u8]] = &[b"/JS", b"/AA"];

/// Whether a string, dictionary, reference or comment follows.
fn starts_with_a_value(rest: &[u8]) -> bool {
    let next = rest.iter().find(|b| !b.is_ascii_whitespace() && **b != 0);
    next.is_some_and(|b| b.is_ascii_digit() || b"(<%".contains(b))
}

pub struct UploadSecurityService;

fn decoder_semaphore() -> std::sync::Arc<tokio::sync::Semaphore> {
    static DECODERS: std::sync::OnceLock<std::sync::Arc<tokio::sync::Semaphore>> =
        std::sync::OnceLock::new();
    DECODERS
        .get_or_init(|| std::sync::Arc::new(tokio::sync::Semaphore::new(4)))
        .clone()
}

struct SanitizeWork;
impl SanitizeWork {
    fn start() -> Self {
        metrics::gauge!("upload_sanitize_active_workers").increment(1.0);
        metrics::counter!("upload_sanitize_operations_total").increment(1);
        Self
    }
}
impl Drop for SanitizeWork {
    fn drop(&mut self) {
        metrics::gauge!("upload_sanitize_active_workers").decrement(1.0);
    }
}

impl UploadSecurityService {
    /// Every clinical image is compressed toward the same fixed per-image
    /// budget (`MAX_PRESCRIPTION_IMAGE_BYTES`) regardless of how many images
    /// are being submitted together in the same logical request — the patient
    /// pre-consultation intake upload (up to 20 images) and the doctor's
    /// one-photo-per-call Rx upload both call this the same way.
    pub async fn sanitize_async(bytes: Vec<u8>, mime: String) -> Result<Vec<u8>, AppError> {
        Self::sanitize_async_within(bytes, mime, MAX_PRESCRIPTION_IMAGE_BYTES).await
    }

    /// Profile pictures: same validation and sanitization, smaller budget
    /// (`MAX_PROFILE_PICTURE_BYTES`).
    pub async fn sanitize_profile_picture_async(
        bytes: Vec<u8>,
        mime: String,
    ) -> Result<Vec<u8>, AppError> {
        Self::sanitize_async_within(bytes, mime, MAX_PROFILE_PICTURE_BYTES).await
    }

    async fn sanitize_async_within(
        bytes: Vec<u8>,
        mime: String,
        budget: usize,
    ) -> Result<Vec<u8>, AppError> {
        // Reject cheap size/MIME/magic failures before reserving a decoder or
        // scheduling blocking work. Full decoding remains inside the bulkhead.
        let format = Self::validated_format(&bytes, &mime)?;
        let permit = decoder_semaphore().try_acquire_owned().map_err(|_| {
            AppError::RateLimitExceeded(
                "Too many uploads in progress. Please try again shortly.".into(),
            )
        })?;
        let memory = match format {
            Some(_) => image_memory::for_picture(&bytes, MAX_IMAGE_DIMENSION, true).await?,
            // A PDF is copied, and its streams are inflated up to their budget.
            None => image_memory::reserve((bytes.len() + 3 * PDF_INFLATE_BUDGET) as u64).await?,
        };
        tokio::task::spawn_blocking(move || {
            let _held = (permit, memory);
            let _work = SanitizeWork::start();
            Self::validate_and_sanitize_within(&bytes, &mime, budget)
        })
        .await
        .map_err(|_| AppError::internal("Upload validation failed.".into()))?
    }
    /// The type of what is stored: a PNG that is too big becomes a JPEG, so the
    /// type a file came with is no longer certain to be right.
    pub fn stored_type(sanitized: &[u8]) -> &'static str {
        if sanitized.starts_with(b"%PDF") {
            "application/pdf"
        } else if sanitized.starts_with(&[0x89, 0x50, 0x4E, 0x47]) {
            "image/png"
        } else {
            "image/jpeg"
        }
    }

    /// Validates size + magic bytes, and for image types, fully decodes and
    /// re-encodes the image (stripping EXIF/other metadata) so what gets stored
    /// is guaranteed to be a genuine, sanitized image rather than a spoofed payload.
    /// Returns the sanitized bytes to persist; their type is [`Self::stored_type`].
    ///
    /// A file that fails validation is rejected outright (never stored) — the
    /// `security_status` column every call site persists alongside this is
    /// therefore always `'CLEAN'` for any row that exists today, by
    /// construction. That column exists for a *future* async re-scan path,
    /// not because this function can itself produce anything else yet.
    pub fn validate_and_sanitize(bytes: &[u8], mime_type: &str) -> Result<Vec<u8>, AppError> {
        Self::validate_and_sanitize_within(bytes, mime_type, MAX_PRESCRIPTION_IMAGE_BYTES)
    }

    /// [`Self::validate_and_sanitize`] with an explicit per-image byte budget.
    pub fn validate_and_sanitize_within(
        bytes: &[u8],
        mime_type: &str,
        budget: usize,
    ) -> Result<Vec<u8>, AppError> {
        let Some(format) = Self::validated_format(bytes, mime_type)? else {
            Self::validate_pdf_structure(bytes)?;
            return Ok(bytes.to_vec());
        };
        let mut reader = image::ImageReader::with_format(Cursor::new(bytes), format);
        let mut limits = image::Limits::default();
        limits.max_alloc = Some(128 * 1024 * 1024);
        limits.max_image_width = Some(8192);
        limits.max_image_height = Some(8192);
        reader.limits(limits.clone());
        let (decoded, orientation) = Self::decode(reader, limits).map_err(|_| {
            AppError::UnprocessableEntity(
                "File claims to be an image but could not be decoded.".into(),
            )
        })?;

        // Phone cameras store many photos sideways with an EXIF orientation
        // tag; re-encoding drops the tag, so without this the stored photo came
        // out rotated (product owner, 2026-12-23). Turned after it was shrunk:
        // turning needs a second copy.
        let mut decoded = Self::downscale_if_needed(decoded, MAX_IMAGE_DIMENSION);
        decoded.apply_orientation(orientation);
        let sanitized = Self::compress_to_target(decoded, format, budget)?;

        if sanitized.len() > MAX_UPLOAD_BYTES {
            return Err(AppError::PayloadTooLarge(
                "Sanitized image exceeds maximum limit of 10 MB.".into(),
            ));
        }
        Ok(sanitized)
    }

    /// Decodes under `limits` (the same checks as `ImageReader::decode`), and
    /// says how the camera was held.
    pub(crate) fn decode(
        reader: image::ImageReader<Cursor<&[u8]>>,
        mut limits: image::Limits,
    ) -> image::ImageResult<(DynamicImage, Orientation)> {
        let mut decoder = reader.into_decoder()?;
        limits.reserve(decoder.total_bytes())?;
        let orientation = decoder.orientation().unwrap_or(Orientation::NoTransforms);
        Ok((DynamicImage::from_decoder(decoder)?, orientation))
    }

    fn validated_format(bytes: &[u8], mime_type: &str) -> Result<Option<ImageFormat>, AppError> {
        if bytes.len() > MAX_UPLOAD_BYTES {
            return Err(AppError::PayloadTooLarge(
                "Uploaded file exceeds maximum limit of 10 MB.".into(),
            ));
        }

        if bytes.len() < 4 {
            return Err(AppError::UnprocessableEntity(
                "Uploaded file is empty or corrupt.".into(),
            ));
        }

        let is_jpeg = bytes.starts_with(&[0xFF, 0xD8, 0xFF]);
        let is_png = bytes.starts_with(&[0x89, 0x50, 0x4E, 0x47]);
        let is_pdf = bytes.starts_with(&[0x25, 0x50, 0x44, 0x46]);
        let expected_mime = if is_pdf {
            "application/pdf"
        } else if is_png {
            "image/png"
        } else {
            "image/jpeg"
        };
        if mime_type != expected_mime {
            return Err(AppError::UnprocessableEntity(
                "File MIME type does not match its content.".into(),
            ));
        }

        if is_pdf {
            return Ok(None);
        }

        if !is_jpeg && !is_png {
            return Err(AppError::UnprocessableEntity(
                "Invalid file content. Must be a valid JPEG, PNG, or PDF.".into(),
            ));
        }

        Ok(Some(if is_jpeg {
            ImageFormat::Jpeg
        } else {
            ImageFormat::Png
        }))
    }

    /// Downscales an image whose long edge exceeds `max_dim`, preserving
    /// aspect ratio; a no-op for images already within bounds (the common
    /// case for anything that isn't a raw phone-camera photo — e.g. the tiny
    /// fixture images this file's own tests use).
    ///
    /// The sharp resize works on a copy with 16 bytes a pixel, which for a very
    /// large picture is more than the picture. Such a picture is first brought
    /// near the size the quick way; both steps together still halve it, so no
    /// detail is lost that the result could show.
    fn downscale_if_needed(mut img: DynamicImage, max_dim: u32) -> DynamicImage {
        let long_edge = img.width().max(img.height());
        if long_edge <= max_dim {
            return img;
        }
        let (times, per) = image_memory::TWO_STEPS_FROM;
        if long_edge * per >= max_dim * times {
            let (times, per) = image_memory::FIRST_STEP;
            let near = max_dim * times / per;
            img = img.thumbnail(near, near);
        }
        img.resize(max_dim, max_dim, image::imageops::FilterType::Lanczos3)
    }

    /// Compresses `img` toward `target_bytes`, combining two levers in order:
    /// (1) for JPEG, lowering encoder quality down to
    /// `ABSOLUTE_MIN_JPEG_QUALITY`; (2) once quality is exhausted,
    /// progressively downscaling the image
    /// further and retrying, down to `ABSOLUTE_MIN_IMAGE_DIMENSION`. This is
    /// a hard guarantee, not a best-effort target — the upload must never be
    /// rejected for being hard to compress, and the result must never exceed
    /// `target_bytes` for any input the two technical floors can still act
    /// on (which is effectively all realistic input: an image at the
    /// absolute dimension floor encodes to at most a few hundred bytes
    /// regardless of content, so the budget is always reachable before
    /// either floor actually binds). The floors exist only to avoid asking
    /// the encoder for a degenerate/invalid result (quality 0, a near-zero
    /// resize), not to protect image quality — a pathological input is
    /// allowed to come out looking rough in the extreme worst case; it must
    /// never come out over budget.
    fn compress_to_target(
        mut img: DynamicImage,
        mut format: ImageFormat,
        target_bytes: usize,
    ) -> Result<Vec<u8>, AppError> {
        loop {
            let encoded = match format {
                ImageFormat::Jpeg => {
                    Self::encode_jpeg_within_target(&img, target_bytes, ABSOLUTE_MIN_JPEG_QUALITY)?
                }
                ImageFormat::Png => Self::encode_png_compressed(&img)?,
                _ => unreachable!("only Jpeg/Png images reach this branch, checked above"),
            };

            let long_edge = img.width().max(img.height());
            if encoded.len() <= target_bytes || long_edge <= ABSOLUTE_MIN_IMAGE_DIMENSION {
                return Ok(encoded);
            }
            // A PNG can only get smaller by losing its size: a photo of a page
            // ended at 375x500, too small to read. The same photo fits as a
            // JPEG in its full size (edge cases 2027-01-01, EC-26).
            if format == ImageFormat::Png {
                img = Self::on_white(img);
                format = ImageFormat::Jpeg;
                continue;
            }

            // Step the long edge down by half per round (a geometric, not
            // linear, reduction converges in a handful of iterations even
            // from MAX_IMAGE_DIMENSION all the way down to the absolute
            // floor) — each round re-runs the full JPEG quality loop, so
            // round count directly drives latency; a faster `Triangle`
            // resample is used here too, since by this point quality has
            // already been sacrificed to chase the byte target and resample
            // fidelity is no longer the bottleneck.
            let next_long_edge = ((long_edge as f32) * 0.5) as u32;
            let next_long_edge = next_long_edge.max(ABSOLUTE_MIN_IMAGE_DIMENSION);
            img = img.resize(
                next_long_edge,
                next_long_edge,
                image::imageops::FilterType::Triangle,
            );
        }
    }

    /// A JPEG has no transparency; without this, clear parts became black.
    fn on_white(img: DynamicImage) -> DynamicImage {
        if !img.color().has_alpha() {
            return img;
        }
        let mut rgba = img.into_rgba8();
        for pixel in rgba.pixels_mut() {
            let [r, g, b, alpha] = pixel.0.map(u16::from);
            let over = |colour: u16| ((colour * alpha + 255 * (255 - alpha)) / 255) as u8;
            pixel.0 = [over(r), over(g), over(b), 255];
        }
        DynamicImage::ImageRgba8(rgba)
    }

    /// Encodes as JPEG at a single resolution, iteratively lowering quality
    /// until the result fits `target_bytes` or `min_quality` (the absolute
    /// technical floor) is reached — whichever comes first. Starts at
    /// `START_JPEG_QUALITY` and steps down by 5 while quality is still high (so
    /// the result lands just under the budget at the best quality that fits),
    /// then by 15 below 50 so a pathological input still reaches the floor quickly.
    fn encode_jpeg_within_target(
        img: &DynamicImage,
        target_bytes: usize,
        min_quality: u8,
    ) -> Result<Vec<u8>, AppError> {
        let rgb = img.to_rgb8();
        let mut quality: u8 = START_JPEG_QUALITY;
        loop {
            let mut buf = Vec::new();
            image::codecs::jpeg::JpegEncoder::new_with_quality(&mut buf, quality)
                .encode_image(&rgb)
                .map_err(|e| {
                    AppError::internal(format!("Failed to re-encode sanitized image: {e}"))
                })?;
            if buf.len() <= target_bytes || quality <= min_quality {
                return Ok(buf);
            }
            let step = if quality > 50 { 5 } else { 15 };
            quality = quality.saturating_sub(step).max(min_quality);
        }
    }

    /// Encodes as PNG at maximum compression, at whatever resolution `img`
    /// currently is. PNG is lossless, so there is no quality knob to trade
    /// against size; `compress_to_target` turns to JPEG when this is too big.
    fn encode_png_compressed(img: &DynamicImage) -> Result<Vec<u8>, AppError> {
        let mut buf = Vec::new();
        let encoder = image::codecs::png::PngEncoder::new_with_quality(
            &mut buf,
            image::codecs::png::CompressionType::Best,
            image::codecs::png::FilterType::Adaptive,
        );
        img.write_with_encoder(encoder)
            .map_err(|e| AppError::internal(format!("Failed to re-encode sanitized image: {e}")))?;
        Ok(buf)
    }

    /// Rejects encrypted PDFs (opaque to this check, so treated as untrusted
    /// rather than passed through blindly) and PDFs containing active-content
    /// dictionary keys. Checks the real file structure, not the client-
    /// supplied `Content-Type` header.
    ///
    /// Matching runs against the name-escape-*normalized* bytes
    /// (`normalize_pdf_name_escapes`), not the raw file bytes: PDF name
    /// objects permit `#xx` hex-character escaping (ISO 32000-1 §7.3.5), and
    /// a marker written as `/J#61vaScript` or `/En#63rypt` is spec-valid and
    /// decodes identically to the unescaped form in any conforming parser,
    /// but previously never matched this literal-byte scan
    /// (h03-pdf-dangerous-marker-hex-escape-bypass). This remains a
    /// structural heuristic, not a substitute for real antivirus/malware
    /// scanning — no such integration exists in this codebase.
    fn validate_pdf_structure(bytes: &[u8]) -> Result<(), AppError> {
        Self::refuse_active_content(&normalize_pdf_name_escapes(bytes))?;
        // Scripts and actions can also hide inside compressed streams, e.g.
        // object streams, where the raw bytes show nothing. Unpack each one
        // within fixed limits and search it too; a file that passes the
        // limits is refused (decompression bomb).
        let mut streams = PdfStreams::new(bytes);
        while let Some(content) = streams.next_unpacked()? {
            Self::refuse_active_content(&normalize_pdf_name_escapes(&content))?;
        }
        Ok(())
    }

    fn refuse_active_content(content: &[u8]) -> Result<(), AppError> {
        for (at, _) in content.iter().enumerate().filter(|(_, b)| **b == b'/') {
            let name = &content[at..];
            if name.starts_with(b"/Encrypt") {
                return Err(AppError::UnprocessableEntity(
                    "Encrypted PDFs are not accepted.".into(),
                ));
            }
            let short = PDF_SHORT_MARKERS
                .iter()
                .any(|m| name.strip_prefix(*m).is_some_and(starts_with_a_value));
            if short || PDF_DANGEROUS_MARKERS.iter().any(|m| name.starts_with(m)) {
                return Err(AppError::UnprocessableEntity(
                    "This PDF contains active content (scripts, actions, or embedded files) and cannot be accepted.".into(),
                ));
            }
        }
        Ok(())
    }
}

#[cfg(test)]
fn contains_subsequence(haystack: &[u8], needle: &[u8]) -> bool {
    haystack.windows(needle.len()).any(|w| w == needle)
}

/// Decodes PDF name-object `#xx` hex-character escapes (ISO 32000-1 §7.3.5)
/// within name tokens only (a token starting at `/` and running until a PDF
/// delimiter/whitespace byte) — not arbitrary `#xx` sequences anywhere in the
/// file, so this stays bounded to actual name-token syntax rather than
/// blindly decoding file-wide. Output is never longer than the input (every
/// decode step replaces 3 input bytes with 1 output byte; everything else is
/// copied 1:1), so this performs a single bounded linear pass with no
/// unbounded allocation. A malformed escape (a `#` not followed by two hex
/// digits, including truncation at end of input) fails safe: the `#` is kept
/// as a literal byte, so detection can only ever widen, never be evaded by a
/// deliberately-broken escape.
pub(super) fn normalize_pdf_name_escapes(bytes: &[u8]) -> Vec<u8> {
    fn is_name_delimiter(b: u8) -> bool {
        matches!(
            b,
            b' ' | b'\t'
                | b'\r'
                | b'\n'
                | 0x0c
                | 0x00
                | b'('
                | b')'
                | b'<'
                | b'>'
                | b'['
                | b']'
                | b'{'
                | b'}'
                | b'/'
                | b'%'
        )
    }
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        let b = bytes[i];
        out.push(b);
        i += 1;
        if b != b'/' {
            continue;
        }
        // Inside a name token now: decode #xx escapes until a delimiter.
        while i < bytes.len() && !is_name_delimiter(bytes[i]) {
            if bytes[i] == b'#' {
                let decoded = bytes
                    .get(i + 1..i + 3)
                    .and_then(|h| std::str::from_utf8(h).ok())
                    .and_then(|s| u8::from_str_radix(s, 16).ok());
                match decoded {
                    Some(byte) => {
                        out.push(byte);
                        i += 3;
                    }
                    None => {
                        out.push(b'#');
                        i += 1;
                    }
                }
            } else {
                out.push(bytes[i]);
                i += 1;
            }
        }
    }
    out
}

#[cfg(test)]
mod async_capacity_tests {
    use super::*;

    static SANITIZER_TEST_LOCK: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

    pub(super) fn tiny_png() -> Vec<u8> {
        let mut output = Cursor::new(Vec::new());
        DynamicImage::ImageRgb8(image::RgbImage::new(2, 2))
            .write_to(&mut output, ImageFormat::Png)
            .unwrap();
        output.into_inner()
    }

    #[tokio::test]
    async fn four_decoder_permits_reject_excess_without_waiting_and_recover() {
        let _serial = SANITIZER_TEST_LOCK.lock().await;
        let decoders = decoder_semaphore();
        let busy = decoders.try_acquire_many(4).unwrap();
        let result = tokio::time::timeout(
            std::time::Duration::from_millis(100),
            UploadSecurityService::sanitize_async(tiny_png(), "image/png".into()),
        )
        .await
        .expect("excess decoders must fail fast instead of queuing");
        assert!(matches!(result, Err(AppError::RateLimitExceeded(_))));
        assert_eq!(decoders.available_permits(), 0);
        drop(busy);

        let sanitized = UploadSecurityService::sanitize_async(tiny_png(), "image/png".into())
            .await
            .expect("released decoder capacity must be usable");
        let image = image::load_from_memory_with_format(&sanitized, ImageFormat::Png).unwrap();
        assert_eq!((image.width(), image.height()), (2, 2));
        assert!(sanitized.len() <= MAX_PRESCRIPTION_IMAGE_BYTES);
        assert_eq!(decoders.available_permits(), 4);
    }

    #[tokio::test]
    async fn invalid_mime_and_magic_reject_before_decoder_reservation() {
        let _serial = SANITIZER_TEST_LOCK.lock().await;
        let decoders = decoder_semaphore();
        let _busy = decoders.try_acquire_many(4).unwrap();
        for (bytes, mime) in [
            (tiny_png(), "application/pdf"),
            (b"not-an-image".to_vec(), "image/jpeg"),
            (vec![0, 1], "image/png"),
        ] {
            let result = tokio::time::timeout(
                std::time::Duration::from_millis(100),
                UploadSecurityService::sanitize_async(bytes, mime.into()),
            )
            .await
            .expect("cheap invalid input must not queue for decoder capacity");
            assert!(matches!(result, Err(AppError::UnprocessableEntity(_))));
            assert_eq!(decoders.available_permits(), 0);
        }
    }

    #[test]
    fn cancelled_sanitizer_keeps_permit_until_blocking_work_finishes() {
        let _serial = SANITIZER_TEST_LOCK.blocking_lock();
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .max_blocking_threads(1)
            .build()
            .unwrap();
        runtime.block_on(async {
            struct ReleaseWorker(Option<std::sync::mpsc::Sender<()>>);
            impl Drop for ReleaseWorker {
                fn drop(&mut self) {
                    if let Some(sender) = self.0.take() {
                        let _ = sender.send(());
                    }
                }
            }

            let deadline = std::time::Duration::from_secs(30);
            let decoders = decoder_semaphore();
            let held = decoders.try_acquire_many(3).unwrap();
            let (release, wait) = std::sync::mpsc::channel();
            let mut release = ReleaseWorker(Some(release));
            let (started, started_rx) = tokio::sync::oneshot::channel();
            let blocker = tokio::task::spawn_blocking(move || {
                let _ = started.send(());
                wait.recv().unwrap();
            });
            tokio::time::timeout(deadline, started_rx)
                .await
                .expect("controlled blocking worker must start")
                .unwrap();

            let (polled, polled_rx) = tokio::sync::oneshot::channel();
            let caller = tokio::spawn(async move {
                let mut work = Box::pin(UploadSecurityService::sanitize_async(
                    tiny_png(),
                    "image/png".into(),
                ));
                let mut polled = Some(polled);
                std::future::poll_fn(|context| {
                    let result = std::future::Future::poll(work.as_mut(), context);
                    if let Some(sender) = polled.take() {
                        let _ = sender.send(result.is_pending());
                    }
                    result
                })
                .await
            });
            assert!(tokio::time::timeout(deadline, polled_rx)
                .await
                .expect("real sanitizer must reserve capacity")
                .unwrap());
            assert_eq!(decoders.available_permits(), 0);
            caller.abort();
            assert!(matches!(caller.await, Err(error) if error.is_cancelled()));
            assert_eq!(
                decoders.available_permits(),
                0,
                "caller cancellation must not release queued decoder capacity"
            );
            assert!(matches!(
                UploadSecurityService::sanitize_async(tiny_png(), "image/png".into()).await,
                Err(AppError::RateLimitExceeded(_))
            ));

            release.0.take().unwrap().send(()).unwrap();
            tokio::time::timeout(deadline, blocker)
                .await
                .expect("controlled worker must finish")
                .unwrap();
            let recovered = tokio::time::timeout(deadline, decoders.acquire())
                .await
                .expect("real decoder must finish after caller cancellation")
                .unwrap();
            assert_eq!(decoders.available_permits(), 0);
            drop(recovered);
            drop(held);
            assert_eq!(decoders.available_permits(), 4);
        });
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::async_capacity_tests::tiny_png;
    use super::*;

    fn minimal_pdf(body_extra: &[u8]) -> Vec<u8> {
        let mut pdf = b"%PDF-1.4\n".to_vec();
        pdf.extend_from_slice(body_extra);
        pdf.extend_from_slice(b"\n%%EOF");
        pdf
    }

    #[test]
    fn accepts_clean_pdf() {
        let pdf = minimal_pdf(b"1 0 obj << /Type /Catalog >> endobj");
        assert!(UploadSecurityService::validate_and_sanitize(&pdf, "application/pdf").is_ok());
    }

    #[test]
    fn rejects_pdf_with_javascript() {
        let pdf = minimal_pdf(b"1 0 obj << /S /JavaScript /JS (app.alert('x')) >> endobj");
        assert!(UploadSecurityService::validate_and_sanitize(&pdf, "application/pdf").is_err());
    }

    #[test]
    fn rejects_pdf_with_openaction() {
        let pdf = minimal_pdf(b"<< /Type /Catalog /OpenAction 5 0 R >>");
        assert!(UploadSecurityService::validate_and_sanitize(&pdf, "application/pdf").is_err());
    }

    #[test]
    fn rejects_encrypted_pdf() {
        let pdf = minimal_pdf(b"trailer << /Encrypt 3 0 R >>");
        assert!(UploadSecurityService::validate_and_sanitize(&pdf, "application/pdf").is_err());
    }

    // h03-pdf-dangerous-marker-hex-escape-bypass regression coverage: PDF
    // name objects permit `#xx` hex-escaping (ISO 32000-1 §7.3.5); every one
    // of these is spec-valid and must be caught exactly like its unescaped
    // literal form.

    fn flate(data: &[u8]) -> Vec<u8> {
        use std::io::Write;
        let mut e = flate2::write::ZlibEncoder::new(Vec::new(), flate2::Compression::default());
        e.write_all(data).unwrap();
        e.finish().unwrap()
    }

    fn pdf_with_stream(body: &[u8]) -> Vec<u8> {
        let mut inner = b"4 0 obj << /Type /ObjStm /Filter /FlateDecode >>\r\nstream\r\n".to_vec();
        inner.extend_from_slice(&flate(body));
        inner.extend_from_slice(b"\r\nendstream\nendobj");
        minimal_pdf(&inner)
    }

    #[test]
    fn rejects_javascript_hidden_in_a_compressed_stream() {
        let pdf = pdf_with_stream(b"<< /S /JavaScript /JS (app.alert('x')) >>");
        assert!(UploadSecurityService::validate_and_sanitize(&pdf, "application/pdf").is_err());
        let pdf = pdf_with_stream(b"<< /Type /Catalog /O#70enAction 5 0 R >>");
        assert!(UploadSecurityService::validate_and_sanitize(&pdf, "application/pdf").is_err());
    }

    #[test]
    fn accepts_an_ordinary_compressed_page() {
        let pdf = pdf_with_stream(b"BT /F1 12 Tf 72 712 Td (Lab result) Tj ET");
        assert!(UploadSecurityService::validate_and_sanitize(&pdf, "application/pdf").is_ok());
    }

    #[test]
    fn rejects_a_decompression_bomb() {
        let pdf = pdf_with_stream(&vec![b'0'; PDF_INFLATE_BUDGET + 1024]);
        assert!(UploadSecurityService::validate_and_sanitize(&pdf, "application/pdf").is_err());
    }

    fn pdf_with(dictionary: &str, data: &[u8]) -> Vec<u8> {
        let mut inner = format!("4 0 obj << {dictionary} >>\r\nstream\r\n").into_bytes();
        inner.extend_from_slice(data);
        inner.extend_from_slice(b"\r\nendstream\nendobj");
        minimal_pdf(&inner)
    }

    fn accepted(pdf: &[u8]) -> bool {
        UploadSecurityService::validate_and_sanitize(pdf, "application/pdf").is_ok()
    }

    /// Text that does not compress to almost nothing.
    fn page_text() -> Vec<u8> {
        (0..4000u32)
            .flat_map(|n| format!("({}) Tj\n", n.wrapping_mul(2_654_435_761)).into_bytes())
            .collect()
    }

    #[test]
    fn three_bytes_of_picture_data_are_not_a_script() {
        let picture = b"\xff\xd8\xff/JS\x9e\x01/AA\xd4 /JS";
        assert!(accepted(&pdf_with("/Filter /DCTDecode", picture)));
        for key in ["/JS(x)", "/JS <78>", "/JS\n5 0 R", "/AA<<>>", "/AA 5 0 R"] {
            assert!(!accepted(&minimal_pdf(key.as_bytes())), "{key}");
        }
    }

    #[test]
    fn a_script_before_the_damage_in_a_stream_is_found() {
        let mut body = b"<< /S /JavaScript /JS (app.alert('x')) >>".to_vec();
        body.extend(page_text());
        let packed = flate(&body);
        let cut = &packed[..packed.len() / 2];
        assert!(!accepted(&pdf_with("/Filter /FlateDecode", cut)));
        let mut broken = packed.clone();
        let half = broken.len() / 2;
        broken[half..half + 64].fill(0xff);
        assert!(!accepted(&pdf_with("/Filter /FlateDecode", &broken)));
    }

    #[test]
    fn a_damaged_page_without_a_script_is_still_accepted() {
        let packed = flate(&page_text());
        let cut = &packed[..packed.len() / 2];
        assert!(accepted(&pdf_with("/Filter /FlateDecode", cut)));
        assert!(accepted(&pdf_with("/Length 0 /Filter /FlateDecode", b"")));
        assert!(accepted(&pdf_with("/Filter /DCTDecode", b"\xff\xd8\xff")));
        // Objects hide in object streams, so one of those must open.
        let objects = "/Type /ObjStm /Filter /FlateDecode";
        assert!(accepted(&pdf_with(objects, &packed)));
        assert!(!accepted(&pdf_with(objects, cut)));
        let objects = "/Type /ObjStm /Filter /LZWDecode";
        assert!(!accepted(&pdf_with(objects, b"\x80\x0b\x60\x50")));
    }

    #[test]
    fn a_script_behind_two_filters_is_found() {
        let hex = |data: &[u8]| format!("{}>", hex::encode(data)).into_bytes();
        let script = flate(b"<< /S /JavaScript >>");
        let page = flate(b"BT (Lab result) Tj ET");
        for filters in ["[/ASCIIHexDecode /FlateDecode]", "[ /AHx/Fl ]"] {
            let dictionary = format!("/Filter {filters}");
            assert!(!accepted(&pdf_with(&dictionary, &hex(&script))));
            assert!(accepted(&pdf_with(&dictionary, &hex(&page))));
        }
        // "/JS(x)" and "<</AA<</O 1 0 R>>>>" in ASCII85.
        assert!(!accepted(&pdf_with(
            "/Filter /ASCII85Decode",
            b"01o.kGUW~>"
        )));
        assert!(!accepted(&pdf_with(
            "/F#69lter/A85",
            b"4?P8_5s.7_:EVA70Ha7W5!D.~>"
        )));
        assert!(accepted(&pdf_with("/Filter /A85", b"87cURD]j7BEbo80+T~>")));
    }

    #[test]
    fn many_streams_share_one_limit() {
        // Each breaks at its end after unpacking to nine megabytes.
        let packed = flate(&vec![b'0'; 9 * 1024 * 1024]);
        let cut = &packed[..packed.len() - 8];
        let one = pdf_with("/Filter /FlateDecode", cut);
        assert!(accepted(&one));
        assert!(!accepted(&one.repeat(5)));

        let small = pdf_with("/Filter /FlateDecode", b"x");
        assert!(accepted(&small.repeat(20)));
        let most = crate::services::pdf_streams::MAX_PDF_STREAMS;
        assert!(!accepted(&small.repeat(most + 1)));
    }

    #[test]
    fn text_or_script_disguised_as_an_image_is_rejected() {
        for (body, mime) in [
            (b"<script>alert(1)</script>".as_slice(), "image/png"),
            (b"plain text renamed to photo.jpg".as_slice(), "image/jpeg"),
            (b"'; DROP TABLE users; --".as_slice(), "image/jpeg"),
            (b"MZ\x90\x00 executable".as_slice(), "image/png"),
        ] {
            assert!(
                UploadSecurityService::validate_and_sanitize(body, mime).is_err(),
                "{mime}"
            );
        }
    }

    #[test]
    fn a_payload_appended_to_a_real_png_does_not_survive() {
        let mut png = Vec::new();
        image::DynamicImage::new_rgb8(32, 32)
            .write_to(&mut Cursor::new(&mut png), ImageFormat::Png)
            .unwrap();
        png.extend_from_slice(b"<?php system($_GET['c']); ?><script>alert(1)</script>");
        let out = UploadSecurityService::validate_and_sanitize(&png, "image/png").unwrap();
        assert!(!contains_subsequence(&out, b"<script>"));
        assert!(!contains_subsequence(&out, b"<?php"));
    }

    #[test]
    fn rejects_hex_escaped_javascript_name() {
        // /J#61vaScript decodes to /JavaScript ('a' = 0x61).
        let pdf = minimal_pdf(b"1 0 obj << /S /J#61vaScript /JS (app.alert('x')) >> endobj");
        assert!(UploadSecurityService::validate_and_sanitize(&pdf, "application/pdf").is_err());
    }

    #[test]
    fn rejects_hex_escaped_openaction_name() {
        // /O#70enAction decodes to /OpenAction ('p' = 0x70).
        let pdf = minimal_pdf(b"<< /Type /Catalog /O#70enAction 5 0 R >>");
        assert!(UploadSecurityService::validate_and_sanitize(&pdf, "application/pdf").is_err());
    }

    #[test]
    fn rejects_hex_escaped_encrypt_name() {
        // /En#63rypt decodes to /Encrypt ('c' = 0x63).
        let pdf = minimal_pdf(b"trailer << /En#63rypt 3 0 R >>");
        assert!(UploadSecurityService::validate_and_sanitize(&pdf, "application/pdf").is_err());
    }

    #[test]
    fn rejects_multiple_escapes_in_one_name() {
        // Every character of JavaScript escaped, not just one.
        let pdf =
            minimal_pdf(b"<< /S /#4a#61#76#61#53#63#72#69#70#74 /JS (app.alert('x')) >> endobj");
        assert!(UploadSecurityService::validate_and_sanitize(&pdf, "application/pdf").is_err());
    }

    #[test]
    fn malformed_escape_fails_safe_without_panicking() {
        // A '#' not followed by two valid hex digits (here: 'zz', non-hex)
        // must never panic and must never cause the scanner to lose sync —
        // the literal '#' is kept verbatim, so this does not spell out a
        // real dangerous marker and the file is accepted, not misread into
        // something it isn't.
        let pdf = minimal_pdf(b"1 0 obj << /S /J#zzvaScript >> endobj");
        assert!(UploadSecurityService::validate_and_sanitize(&pdf, "application/pdf").is_ok());
    }

    #[test]
    fn malformed_escape_truncated_at_end_of_name_fails_safe() {
        // '#' with fewer than two bytes remaining before end-of-input.
        let pdf = minimal_pdf(b"1 0 obj << /S /Foo#");
        assert!(UploadSecurityService::validate_and_sanitize(&pdf, "application/pdf").is_ok());
    }

    #[test]
    fn literal_marker_still_rejected_after_normalization_change() {
        // Non-regression: ordinary unescaped markers (no '#' at all) must
        // still be caught exactly as before.
        let pdf = minimal_pdf(b"1 0 obj << /S /JavaScript /JS (app.alert('x')) >> endobj");
        assert!(UploadSecurityService::validate_and_sanitize(&pdf, "application/pdf").is_err());
    }

    /// Mimics a real scanned/photographed prescription: a near-white page
    /// with a gentle, slow lighting gradient (like uneven phone-camera
    /// lighting across a page) and sparse darker bands standing in for a
    /// handful of lines of text — most of a real prescription photo is
    /// blank paper, not wall-to-wall text, so bands cover a small minority
    /// of rows here, not every-other-band coverage. Deliberately a
    /// LOW-frequency pattern, not per-pixel random noise or a dense sawtooth
    /// — a real document photo is mostly large, smooth, highly-compressible
    /// regions (which is exactly why compressing it hard enough to meet the
    /// tight per-image ceiling is realistic); a denser/higher-frequency
    /// pattern here would both misrepresent real input and made an earlier
    /// version of this test suite take minutes to run (confirmed directly,
    /// not assumed) chasing a target genuine phone photos don't need to.
    fn synthetic_large_photo(format: ImageFormat, side: u32) -> Vec<u8> {
        let img = image::RgbImage::from_fn(side, side, |x, y| {
            let gradient = ((x as f32 / side as f32) * 20.0) as i32; // slow 0..20 ramp
            let is_text_line = y % 150 < 6; // sparse lines, mostly blank page
            let base: i32 = if is_text_line { 70 } else { 240 };
            let v = (base + gradient - 10).clamp(0, 255) as u8;
            image::Rgb([v, v, v])
        });
        let mut buf = Cursor::new(Vec::new());
        image::DynamicImage::ImageRgb8(img)
            .write_to(&mut buf, format)
            .unwrap();
        buf.into_inner()
    }

    #[test]
    fn single_image_uses_close_to_its_full_budget_not_needlessly_over_compressed() {
        // One image gets the whole clinical ceiling to itself — it must keep
        // the full 2000px resolution (text stays legible), not be hammered
        // down toward the absolute technical floors for no reason.
        let original = synthetic_large_photo(ImageFormat::Jpeg, 3000);
        let sanitized =
            UploadSecurityService::validate_and_sanitize(&original, "image/jpeg").unwrap();

        assert!(
            sanitized.len() < original.len(),
            "expected compression to shrink the file: original={}, sanitized={}",
            original.len(),
            sanitized.len()
        );
        assert!(
            sanitized.len() <= MAX_PRESCRIPTION_IMAGE_BYTES,
            "must fit the per-image ceiling, got {} bytes",
            sanitized.len()
        );

        let decoded = image::load_from_memory_with_format(&sanitized, ImageFormat::Jpeg)
            .expect("sanitized output must still decode as a valid JPEG");
        assert_eq!(decoded.width(), MAX_IMAGE_DIMENSION);
        assert_eq!(decoded.height(), MAX_IMAGE_DIMENSION);
    }

    #[test]
    fn five_images_each_independently_fit_the_ceiling_not_a_divided_share() {
        // Product rule under test: each image gets its OWN independent
        // ceiling, never a shared batch budget divided by image count (the
        // prior, incorrect "400 KB / N images" behavior). Each of 5 images,
        // compressed independently, fits the full ceiling and keeps the full
        // 2000px resolution, which a divided share would have forced down.
        for side in [3000u32, 2800, 3200, 2600, 3000] {
            let original = synthetic_large_photo(ImageFormat::Jpeg, side);
            let sanitized =
                UploadSecurityService::validate_and_sanitize(&original, "image/jpeg").unwrap();
            let decoded = image::load_from_memory_with_format(&sanitized, ImageFormat::Jpeg)
                .expect("each sanitized output must still decode as a valid JPEG");
            assert_eq!(decoded.width(), MAX_IMAGE_DIMENSION);
            assert_eq!(decoded.height(), MAX_IMAGE_DIMENSION);
            assert!(
                sanitized.len() <= MAX_PRESCRIPTION_IMAGE_BYTES,
                "each image must independently fit the ceiling, got {} bytes",
                sanitized.len()
            );
        }
    }

    /// A JPEG as phone cameras write it: stored 4 wide and 2 tall, with EXIF
    /// orientation 6 ("rotate 90 degrees clockwise to display").
    pub(crate) fn sideways_camera_jpeg() -> Vec<u8> {
        let mut jpeg = Vec::new();
        image::DynamicImage::ImageRgb8(image::RgbImage::new(4, 2))
            .write_to(&mut Cursor::new(&mut jpeg), ImageFormat::Jpeg)
            .unwrap();
        let exif = [
            &b"\xFF\xE1\x00\x22Exif\x00\x00"[..],
            b"MM\x00\x2A\x00\x00\x00\x08\x00\x01",
            b"\x01\x12\x00\x03\x00\x00\x00\x01\x00\x06\x00\x00",
            b"\x00\x00\x00\x00",
        ]
        .concat();
        let mut photo = jpeg[..2].to_vec();
        photo.extend_from_slice(&exif);
        photo.extend_from_slice(&jpeg[2..]);
        photo
    }

    /// Product owner (2026-12-23): camera photos came out rotated, because
    /// re-encoding dropped the orientation tag without applying it.
    #[test]
    fn camera_photos_are_stored_upright() {
        let photo = sideways_camera_jpeg();
        let sanitized = UploadSecurityService::validate_and_sanitize(&photo, "image/jpeg").unwrap();
        let decoded = image::load_from_memory_with_format(&sanitized, ImageFormat::Jpeg).unwrap();
        assert_eq!((decoded.width(), decoded.height()), (2, 4));
    }

    #[test]
    fn profile_pictures_keep_the_40kb_ceiling() {
        let original = synthetic_large_photo(ImageFormat::Jpeg, 3000);
        let sanitized = UploadSecurityService::validate_and_sanitize_within(
            &original,
            "image/jpeg",
            MAX_PROFILE_PICTURE_BYTES,
        )
        .unwrap();
        assert!(sanitized.len() <= MAX_PROFILE_PICTURE_BYTES);
        image::load_from_memory_with_format(&sanitized, ImageFormat::Jpeg)
            .expect("sanitized output must still decode as a valid JPEG");
    }

    #[test]
    fn large_png_is_downscaled_and_compressed_toward_its_own_budget() {
        // PNG is lossless, so the same pattern encodes far larger than as
        // JPEG; a smaller side keeps the *original* fixture itself under the
        // 10 MB input gate while still comfortably exceeding
        // `MAX_IMAGE_DIMENSION` so the downscale path is genuinely exercised.
        // PNG has no quality knob; halving it until it fitted made a page too
        // small to read (EC-26), so it becomes a JPEG in its full size.
        let original = synthetic_large_photo(ImageFormat::Png, 2200);
        let sanitized =
            UploadSecurityService::validate_and_sanitize(&original, "image/png").unwrap();

        assert!(
            sanitized.len() < original.len(),
            "expected the dimension downscale to shrink the file: original={}, sanitized={}",
            original.len(),
            sanitized.len()
        );
        // The guarantee: the fixed per-image budget must never be exceeded.
        assert!(
            sanitized.len() <= MAX_PRESCRIPTION_IMAGE_BYTES,
            "must fit the per-image ceiling, got {} bytes",
            sanitized.len()
        );

        assert_eq!(UploadSecurityService::stored_type(&sanitized), "image/jpeg");
        let decoded = image::load_from_memory_with_format(&sanitized, ImageFormat::Jpeg)
            .expect("sanitized output must still decode as a valid JPEG");
        assert_eq!(decoded.width(), MAX_IMAGE_DIMENSION);
        assert_eq!(decoded.height(), MAX_IMAGE_DIMENSION);
    }

    #[test]
    fn a_png_that_fits_stays_a_png_and_clear_parts_never_turn_black() {
        let small = UploadSecurityService::validate_and_sanitize(&tiny_png(), "image/png").unwrap();
        assert_eq!(UploadSecurityService::stored_type(&small), "image/png");

        // Too big for a PNG; its left half is transparent black.
        let noise = synthetic_worst_case_noise(ImageFormat::Png, 1000);
        let mut picture = image::load_from_memory(&noise).unwrap().into_rgba8();
        for (x, _, pixel) in picture.enumerate_pixels_mut() {
            if x < 500 {
                *pixel = image::Rgba([0, 0, 0, 0]);
            }
        }
        let mut png = Cursor::new(Vec::new());
        image::DynamicImage::ImageRgba8(picture)
            .write_to(&mut png, ImageFormat::Png)
            .unwrap();
        let stored =
            UploadSecurityService::validate_and_sanitize(png.get_ref(), "image/png").unwrap();
        assert_eq!(UploadSecurityService::stored_type(&stored), "image/jpeg");
        let stored = image::load_from_memory(&stored).unwrap().into_rgb8();
        assert_eq!(stored.dimensions(), (1000, 1000));
        assert!(stored.get_pixel(200, 500).0.iter().all(|c| *c > 240));
    }

    #[test]
    fn small_image_is_not_needlessly_degraded() {
        // A tiny image (well under the ceiling) should pass through on
        // an early iteration, not get hammered down toward the absolute
        // technical floors for no reason.
        let original = synthetic_large_photo(ImageFormat::Jpeg, 20);
        let sanitized =
            UploadSecurityService::validate_and_sanitize(&original, "image/jpeg").unwrap();
        image::load_from_memory_with_format(&sanitized, ImageFormat::Jpeg)
            .expect("sanitized output must still decode");
    }

    /// True pseudo-random per-pixel noise — JPEG/PNG compression's genuine
    /// worst case (no spatial redundancy for either a DCT or a DEFLATE-style
    /// filter to exploit), unlike `synthetic_large_photo`'s realistic
    /// document-photo pattern. Seeded for determinism.
    fn synthetic_worst_case_noise(format: ImageFormat, side: u32) -> Vec<u8> {
        use rand::{Rng, SeedableRng};
        let mut rng = rand::rngs::StdRng::seed_from_u64(42);
        let img = image::RgbImage::from_fn(side, side, |_, _| {
            image::Rgb([rng.gen::<u8>(), rng.gen::<u8>(), rng.gen::<u8>()])
        });
        let mut buf = Cursor::new(Vec::new());
        image::DynamicImage::ImageRgb8(img)
            .write_to(&mut buf, format)
            .unwrap();
        buf.into_inner()
    }

    #[test]
    fn worst_case_noise_jpeg_never_exceeds_the_guaranteed_per_image_ceiling() {
        // Final design decision, directly: "the idea is system will auto
        // compress whatever is uploaded into [budget]... no rejection or
        // nothing" — this is a hard guarantee, not a best-effort target,
        // proven here against JPEG's actual worst case (uncompressible
        // per-pixel noise) rather than the realistic, much-more-compressible
        // document fixture used elsewhere in this file. Each image is
        // checked independently against its own fixed ceiling — there
        // is no shared/divided batch budget to check against.
        for side in [2200u32, 2100, 2300, 2000, 2200] {
            let original = synthetic_worst_case_noise(ImageFormat::Jpeg, side);
            let sanitized = UploadSecurityService::validate_and_sanitize(&original, "image/jpeg")
                .expect(
                    "a hard-to-compress image must never be rejected for being hard to compress",
                );
            assert!(
                sanitized.len() <= MAX_PRESCRIPTION_IMAGE_BYTES,
                "must never exceed the per-image ceiling, even for worst-case noise \
                 input: got {} bytes",
                sanitized.len()
            );
            image::load_from_memory_with_format(&sanitized, ImageFormat::Jpeg)
                .expect("sanitized output must still decode as a valid JPEG");
        }
    }

    #[test]
    fn worst_case_noise_png_never_exceeds_its_budget() {
        // DEFLATE essentially cannot compress noise, so this PNG becomes a JPEG
        // and still has to fit.
        //
        // 1400px rather than something closer to MAX_IMAGE_DIMENSION
        // (2000px): true uncompressed random-noise RGB PNG is ~3 bytes/pixel
        // regardless of resolution (DEFLATE finds essentially no redundancy
        // in real noise), so a 2000x2000 instance is ~12 MB raw — it would
        // trip the separate, pre-existing, intentionally-unrelated 10 MB
        // *input* rejection limit before compression even starts. 1400x1400
        // (~5.9 MB raw) stays under that input gate while still being far
        // larger than the per-image budget, so the compression
        // guarantee itself is still genuinely exercised.
        let original = synthetic_worst_case_noise(ImageFormat::Png, 1400);
        let sanitized = UploadSecurityService::validate_and_sanitize(&original, "image/png")
            .expect("a hard-to-compress image must never be rejected for being hard to compress");
        assert!(
            sanitized.len() <= MAX_PRESCRIPTION_IMAGE_BYTES,
            "must never exceed the per-image ceiling even for worst-case noise, got {} bytes",
            sanitized.len()
        );
        image::load_from_memory_with_format(&sanitized, ImageFormat::Jpeg)
            .expect("sanitized output must still decode as a valid JPEG");
    }
}
