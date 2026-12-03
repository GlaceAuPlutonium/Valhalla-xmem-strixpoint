//! Frame times one by one (`VICTORY_FRAME_TIMES=<file>`): for every frame
//! shown, the time since the one before, in microseconds, one per line.
//! The log's meter gives means over about five seconds; stutter (the
//! slowest 1 % of frames, "1 % lows") needs each frame. The file must be
//! outside the source tree (docs/asset-policy.md); it holds only times.

use std::io::Write;
use std::sync::Mutex;
use std::time::Instant;

struct Times {
    file: std::fs::File,
    last: Option<Instant>,
    lines: String,
}

static TIMES: Mutex<Option<Times>> = Mutex::new(None);

fn open() -> Option<Times> {
    let path = std::path::PathBuf::from(std::env::var_os("VICTORY_FRAME_TIMES").filter(|v| !v.is_empty())?);
    if let Err(error) = victory_core::ensure_outside_repo(&path) {
        tracing::warn!(%error, "VICTORY_FRAME_TIMES: not written");
        return None;
    }
    match std::fs::File::create(&path) {
        Ok(file) => {
            tracing::info!(path = %path.display(), "frame times are written (VICTORY_FRAME_TIMES)");
            Some(Times { file, last: None, lines: String::new() })
        }
        Err(error) => {
            tracing::warn!(%error, path = %path.display(), "VICTORY_FRAME_TIMES: cannot create");
            None
        }
    }
}

/// A frame is shown now.
pub(crate) fn shown() {
    static ON: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
    if !*ON.get_or_init(|| std::env::var_os("VICTORY_FRAME_TIMES").is_some_and(|v| !v.is_empty())) {
        return;
    }
    let now = Instant::now();
    let mut times = TIMES.lock().unwrap_or_else(|e| e.into_inner());
    if times.is_none() {
        *times = open();
    }
    let Some(t) = times.as_mut() else { return };
    if let Some(last) = t.last.replace(now) {
        use std::fmt::Write as _;
        let _ = writeln!(t.lines, "{}", now.saturating_duration_since(last).as_micros());
        // About every four seconds at 60 fps: a killed process loses little.
        if t.lines.len() > 2048 {
            let _ = t.file.write_all(t.lines.as_bytes());
            t.lines.clear();
        }
    }
}
