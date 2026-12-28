//! Many large pictures at once, on every upload path, stay within one memory
//! budget (`services::image_memory`). This is a test program of its own, since
//! it counts every byte the process holds.
use hellodoctor_backend::services::article_media_service::{sanitize_admin_async, sanitize_async};
use hellodoctor_backend::services::upload_security_service::UploadSecurityService;
use std::alloc::{GlobalAlloc, Layout, System};
use std::io::Cursor;
use std::sync::atomic::{AtomicUsize, Ordering::Relaxed};

struct Counting;
static HELD: AtomicUsize = AtomicUsize::new(0);
static PEAK: AtomicUsize = AtomicUsize::new(0);

unsafe impl GlobalAlloc for Counting {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        PEAK.fetch_max(
            HELD.fetch_add(layout.size(), Relaxed) + layout.size(),
            Relaxed,
        );
        unsafe { System.alloc(layout) }
    }
    unsafe fn dealloc(&self, ptr: *mut u8, layout: Layout) {
        HELD.fetch_sub(layout.size(), Relaxed);
        unsafe { System.dealloc(ptr, layout) }
    }
}

#[global_allocator]
static COUNTING: Counting = Counting;

const MIB: usize = 1024 * 1024;

fn png(picture: image::DynamicImage) -> Vec<u8> {
    let mut file = Cursor::new(Vec::new());
    picture
        .write_to(&mut file, image::ImageFormat::Png)
        .unwrap();
    file.into_inner()
}

#[tokio::test(flavor = "multi_thread")]
async fn seven_large_pictures_at_once_stay_within_the_budget() {
    // Small files, 64, 48 and 147 MB once opened.
    let page = png(image::DynamicImage::new_luma8(8192, 8192));
    let cover = png(image::DynamicImage::new_rgb8(4000, 4000));
    let photo = png(image::DynamicImage::new_rgb8(7000, 7000));
    let mime = || "image/png".to_string();
    let before = HELD.load(Relaxed);
    PEAK.store(before, Relaxed);

    let mut uploads = tokio::task::JoinSet::new();
    for _ in 0..4 {
        uploads.spawn(UploadSecurityService::sanitize_async(page.clone(), mime()));
    }
    for _ in 0..2 {
        uploads.spawn(sanitize_async(cover.clone(), mime()));
    }
    uploads.spawn(sanitize_admin_async(photo.clone(), mime()));
    while let Some(stored) = uploads.join_next().await {
        assert!(!stored.unwrap().unwrap().is_empty());
    }
    let peak = (PEAK.load(Relaxed) - before) / MIB;
    assert!(peak > 140, "the largest one alone needs more: {peak} MiB");
    assert!(peak < 280, "together they needed {peak} MiB");
}
