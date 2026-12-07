//! What Ctrl+V should paste.
//!
//! Read in Rust, synchronously with the keypress, so voice-input tools that
//! put text on the clipboard, simulate Ctrl+V and then restore the old
//! clipboard still get their text pasted, not the restored one.
//!
//! Precedence (same idea as the Mac build's ⌘V):
//! 1. Files copied in Explorer → their paths
//! 2. Non-blank text → the text (Office copies text *and* a bitmap rendering
//!    of it; the user wants the text)
//! 3. An image (screenshots, "copy image") → saved as PNG, its path pasted
//!    so Claude Code / Codex attach it

use serde::Serialize;

#[derive(Debug, Serialize, PartialEq)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum ClipboardPaste {
    Files { paths: Vec<String> },
    Text { text: String },
    Image { path: String },
    Empty,
}

pub fn read_for_paste() -> ClipboardPaste {
    let snapshot = platform::snapshot();
    decide(snapshot, save_png)
}

/// What the clipboard held, before any decision.
#[derive(Default)]
pub struct Snapshot {
    pub files: Vec<String>,
    pub text: Option<String>,
    /// Encoded image bytes: PNG, or BMP (with file header) from CF_DIB.
    pub image: Option<Vec<u8>>,
}

pub fn decide(s: Snapshot, save: impl Fn(&[u8]) -> Option<String>) -> ClipboardPaste {
    if !s.files.is_empty() {
        return ClipboardPaste::Files { paths: s.files };
    }
    if let Some(text) = s.text.filter(|t| !t.trim().is_empty()) {
        return ClipboardPaste::Text { text };
    }
    if let Some(bytes) = s.image {
        if let Some(path) = save(&bytes) {
            return ClipboardPaste::Image { path };
        }
    }
    ClipboardPaste::Empty
}

/// Re-encode as PNG under the paste cache and return the path.
fn save_png(bytes: &[u8]) -> Option<String> {
    let dir = crate::paths::paste_dir();
    std::fs::create_dir_all(&dir).ok()?;
    let name = format!(
        "glint-paste-{}-{}.png",
        chrono::Local::now().format("%Y%m%d-%H%M%S%3f"),
        std::process::id()
    );
    let path = dir.join(name);
    let is_png = bytes.starts_with(&[0x89, b'P', b'N', b'G']);
    if is_png {
        std::fs::write(&path, bytes).ok()?;
    } else {
        let img = image::load_from_memory(bytes).ok()?;
        img.save_with_format(&path, image::ImageFormat::Png).ok()?;
    }
    prune_old(&dir);
    Some(path.to_string_lossy().into_owned())
}

/// Keep the paste cache from growing forever: drop files older than 7 days.
fn prune_old(dir: &std::path::Path) {
    let Ok(entries) = std::fs::read_dir(dir) else { return };
    let cutoff = std::time::SystemTime::now() - std::time::Duration::from_secs(7 * 24 * 3600);
    for e in entries.flatten() {
        let old = e
            .metadata()
            .and_then(|m| m.modified())
            .map(|t| t < cutoff)
            .unwrap_or(false);
        if old {
            let _ = std::fs::remove_file(e.path());
        }
    }
}

/// Plain text to the clipboard (copy selection, copy prompt).
pub fn write_text(text: &str) -> Result<(), String> {
    platform::write_text(text)
}

#[cfg(windows)]
mod platform {
    use super::Snapshot;
    use clipboard_win::{formats, get_clipboard, register_format, set_clipboard};

    pub fn snapshot() -> Snapshot {
        let mut s = Snapshot::default();
        if let Ok(files) = get_clipboard::<Vec<String>, _>(formats::FileList) {
            s.files = files;
        }
        if let Ok(text) = get_clipboard::<String, _>(formats::Unicode) {
            s.text = Some(text);
        }
        // Browsers and Snipaste also publish a registered "PNG" format that
        // keeps transparency; prefer it over the CF_DIB rendering.
        if let Some(png) = register_format("PNG") {
            if let Ok(bytes) = get_clipboard::<Vec<u8>, _>(formats::RawData(png.get())) {
                if !bytes.is_empty() {
                    s.image = Some(bytes);
                }
            }
        }
        if s.image.is_none() {
            if let Ok(bmp) = get_clipboard::<Vec<u8>, _>(formats::Bitmap) {
                if !bmp.is_empty() {
                    s.image = Some(bmp);
                }
            }
        }
        s
    }

    pub fn write_text(text: &str) -> Result<(), String> {
        set_clipboard(formats::Unicode, text).map_err(|e| e.to_string())
    }
}

#[cfg(not(windows))]
mod platform {
    use super::Snapshot;

    // Development on macOS: enough to exercise the paste flow.
    pub fn snapshot() -> Snapshot {
        let mut s = Snapshot::default();
        let Ok(mut cb) = arboard::Clipboard::new() else { return s };
        if let Ok(text) = cb.get_text() {
            s.text = Some(text);
        }
        if let Ok(img) = cb.get_image() {
            if let Some(buf) = image::RgbaImage::from_raw(img.width as u32, img.height as u32, img.bytes.into_owned()) {
                let mut out = std::io::Cursor::new(Vec::new());
                if image::DynamicImage::ImageRgba8(buf)
                    .write_to(&mut out, image::ImageFormat::Png)
                    .is_ok()
                {
                    s.image = Some(out.into_inner());
                }
            }
        }
        s
    }

    pub fn write_text(text: &str) -> Result<(), String> {
        arboard::Clipboard::new()
            .and_then(|mut cb| cb.set_text(text.to_owned()))
            .map_err(|e| e.to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn saved(_: &[u8]) -> Option<String> {
        Some("C:/cache/p.png".into())
    }

    #[test]
    fn files_win_over_everything() {
        let s = Snapshot {
            files: vec![r"C:\a.txt".into()],
            text: Some("x".into()),
            image: Some(vec![1]),
        };
        assert_eq!(decide(s, saved), ClipboardPaste::Files { paths: vec![r"C:\a.txt".into()] });
    }

    #[test]
    fn office_text_with_bitmap_pastes_text() {
        let s = Snapshot { files: vec![], text: Some("hello".into()), image: Some(vec![1]) };
        assert_eq!(decide(s, saved), ClipboardPaste::Text { text: "hello".into() });
    }

    #[test]
    fn screenshot_pastes_image_path() {
        let s = Snapshot { files: vec![], text: Some("  \r\n".into()), image: Some(vec![1]) };
        assert_eq!(decide(s, saved), ClipboardPaste::Image { path: "C:/cache/p.png".into() });
    }

    #[test]
    fn nothing_usable_is_empty() {
        assert_eq!(decide(Snapshot::default(), saved), ClipboardPaste::Empty);
    }
}
