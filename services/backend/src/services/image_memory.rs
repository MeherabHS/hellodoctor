// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! One memory budget for opening uploaded files (2026-12-28).
//!
//! Compression makes a photo small on the wire and in storage. To check and
//! shrink it the server must open it first, and then every pixel counts: a
//! 1 MB photo of 12 megapixels takes 36 MB open, and three to four times that
//! while it is resized. Each upload path limits how many pictures it opens;
//! this limits what all of them take together. How much a picture needs is read
//! from its header before it is opened. Pictures that fit together run
//! together, the others wait a moment for their turn.

use crate::error::AppError;
use image::ImageDecoder;
use std::{
    io::Cursor,
    sync::{Arc, OnceLock},
    time::Duration,
};
use tokio::sync::{OwnedSemaphorePermit, Semaphore};

const MIB: u64 = 1024 * 1024;
/// Beside the 313 MiB measured at the peak, inside the container's 640 MiB
/// (deploy/single-vm/compose.digitalocean.yml).
const BUDGET_MIB: u64 = 256;
/// Few can wait at once: each path still limits how many it takes.
const MAX_WAIT: Duration = Duration::from_secs(10);

/// From this many times the wanted size on, a sharp resize goes through a
/// smaller copy first (`upload_security_service::downscale_if_needed`).
pub const TWO_STEPS_FROM: (u32, u32) = (5, 2);
/// How much larger than the wanted size that copy is.
pub const FIRST_STEP: (u32, u32) = (5, 4);

/// Holds the memory to open the picture `bytes` and shrink its long edge to
/// `side`, until dropped. `sharp` is the slower resize for documents.
pub async fn for_picture(
    bytes: &[u8],
    side: u32,
    sharp: bool,
) -> Result<OwnedSemaphorePermit, AppError> {
    // What cannot be read here is refused by the caller, before it is opened.
    let need = need_of(bytes, side.into(), sharp).unwrap_or_default();
    if need.open > BUDGET_MIB * MIB {
        return Err(AppError::PayloadTooLarge(
            "This picture is too large to open. Please send a smaller copy.".into(),
        ));
    }
    reserve(need.peak).await
}

/// Holds `bytes` of the budget until dropped; more than all of it is all of it.
pub async fn reserve(bytes: u64) -> Result<OwnedSemaphorePermit, AppError> {
    static MEMORY: OnceLock<Arc<Semaphore>> = OnceLock::new();
    let memory = MEMORY.get_or_init(|| Arc::new(Semaphore::new(BUDGET_MIB as usize)));
    let mib = bytes.div_ceil(MIB).clamp(1, BUDGET_MIB) as u32;
    match tokio::time::timeout(MAX_WAIT, memory.clone().acquire_many_owned(mib)).await {
        Ok(Ok(held)) => Ok(held),
        _ => Err(AppError::RateLimitExceeded(
            "Too many uploads in progress. Please try again shortly.".into(),
        )),
    }
}

/// Bytes to open a picture, and at most at once until it is stored.
#[derive(Default)]
struct Need {
    open: u64,
    peak: u64,
}

fn need_of(bytes: &[u8], side: u64, sharp: bool) -> Option<Need> {
    let format = image::guess_format(bytes).ok()?;
    let reader = image::ImageReader::with_format(Cursor::new(bytes), format);
    let decoder = reader.into_decoder().ok()?;
    let (width, height) = decoder.dimensions();
    // The decoder has its own copy of the file.
    let beside = bytes.len() as u64 + progressive_parts(bytes);
    Some(need(
        (width.into(), height.into()),
        decoder.total_bytes(),
        beside,
        side,
        sharp,
    ))
}

fn need((w, h): (u64, u64), pixels: u64, beside: u64, side: u64, sharp: bool) -> Need {
    let open = pixels.saturating_add(beside);
    if open > BUDGET_MIB * MIB {
        return Need { open, peak: open };
    }
    let long = w.max(h);
    let within = |side: u64| {
        let long = long.max(side).max(1);
        (w * side / long, h * side / long)
    };
    let each = pixels / (w * h).max(1);
    let (small_w, small_h) = within(side);
    let small = small_w * small_h;
    // A sharp resize works on a copy of 16 bytes a pixel, as wide as the
    // picture and already as low as the result.
    let sharply = |w: u64, h: u64| w * h * each + w * small_h * 16 + small * each;
    let shrink = if long <= side {
        0
    } else if !sharp {
        pixels + small * each
    } else if long * u64::from(TWO_STEPS_FROM.1) < side * u64::from(TWO_STEPS_FROM.0) {
        sharply(w, h)
    } else {
        let (mid_w, mid_h) = within(side * u64::from(FIRST_STEP.0) / u64::from(FIRST_STEP.1));
        (pixels + mid_w * mid_h * each).max(sharply(mid_w, mid_h))
    };
    // Storing: a copy in the stored colours, the file itself and, if that is
    // too big, a still smaller picture.
    let store = small * (2 * each + 8);
    Need {
        open,
        peak: open.max(shrink).max(store),
    }
}

/// What a progressive JPEG needs beside its pixels. It arrives in rounds that
/// each sharpen the whole picture, so the decoder keeps two bytes for every
/// stored value until the last round. Nothing for any other picture.
fn progressive_parts(bytes: &[u8]) -> u64 {
    let word = |at: usize| {
        let pair = bytes.get(at..at + 2)?;
        Some(u64::from(pair[0]) * 256 + u64::from(pair[1]))
    };
    let mut at = 2;
    // From segment to segment (FF, its kind, its length) to the picture's own.
    while bytes.get(at) == Some(&0xFF) {
        let (Some(&kind), Some(length)) = (bytes.get(at + 1), word(at + 2)) else {
            break;
        };
        match kind {
            0xC2 => {
                let (Some(h), Some(w)) = (word(at + 5), word(at + 7)) else {
                    break;
                };
                // Three bytes for each colour: the second says how finely it
                // is stored, across and down.
                let count = usize::from(bytes.get(at + 9).copied().unwrap_or(0));
                let colours = bytes.get(at + 10..).unwrap_or_default();
                let fine: Vec<u64> = colours
                    .chunks(3)
                    .take(count)
                    .filter_map(|colour| colour.get(1))
                    .map(|&s| u64::from(s >> 4) * u64::from(s & 15))
                    .collect();
                let finest = fine.iter().copied().max().unwrap_or(1).max(1);
                return 2 * w * h * fine.iter().sum::<u64>() / finest;
            }
            0xC0 | 0xC1 | 0xDA => break,
            0xFF => at += 1,
            _ => at += 2 + length as usize,
        }
    }
    0
}

#[cfg(test)]
mod tests {
    use super::*;

    const MB: u64 = 1_000_000;

    #[test]
    fn a_phone_photo_needs_what_the_library_takes() {
        // As the apps send it: 2000 x 1500, nothing to shrink.
        let sent = need((2000, 1500), 9 * MB, MB, 2000, true);
        assert_eq!((sent.open, sent.peak), (10 * MB, 42 * MB));
        // As the camera wrote it: 12 megapixels, resized sharply.
        let camera = need((4000, 3000), 36 * MB, 4 * MB, 2000, true);
        assert_eq!((camera.open, camera.peak), (40 * MB, 141 * MB));
        // The same as an article cover, resized the quick way.
        let cover = need((4000, 3000), 36 * MB, 4 * MB, 2000, false);
        assert_eq!(cover.peak, 45 * MB);
    }

    #[test]
    fn a_very_large_picture_is_not_resized_in_one_step() {
        // One step would need 98 + 224 + 8 MB.
        let large = need((7000, 7000), 98 * MB, 0, 2000, true);
        assert_eq!(large.peak, 98 * MB + 2 * 2500 * 2500);
    }

    #[test]
    fn a_header_that_promises_too_much_is_refused_without_counting_on() {
        let bomb = need((1 << 31, 1 << 31), u64::MAX, 100, 2000, true);
        assert!(bomb.open > BUDGET_MIB * MIB);
    }

    /// The header of a JPEG of 4000 x 3000: colour stored half as finely, and
    /// before it a segment that holds the same marker by chance.
    fn jpeg_header(kind: u8) -> Vec<u8> {
        let frame = [
            0xFF, kind, 0, 17, 8, 0x0B, 0xB8, 0x0F, 0xA0, 3, 1, 0x22, 0, 2, 0x11, 1, 3, 0x11, 1,
        ];
        let mut bytes = vec![0xFF, 0xD8, 0xFF, 0xE1, 0, 8, 0xFF, 0xC2, 0, 17, 8, 1];
        bytes.extend_from_slice(&frame);
        bytes
    }

    #[test]
    fn a_progressive_jpeg_needs_room_for_its_rounds() {
        assert_eq!(progressive_parts(&jpeg_header(0xC2)), 36 * MB);
        assert_eq!(progressive_parts(&jpeg_header(0xC0)), 0);
        for cut in 0..jpeg_header(0xC2).len() {
            progressive_parts(&jpeg_header(0xC2)[..cut]);
        }
    }

    #[tokio::test]
    async fn what_is_no_picture_waits_for_nothing() {
        let held = for_picture(b"not a picture", 2000, true).await.unwrap();
        assert_eq!(held.num_permits(), 1);
    }
}
