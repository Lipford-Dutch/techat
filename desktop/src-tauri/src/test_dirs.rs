//! Scratch folders for the tests, each with a name of its own.

use rand::RngCore;
use std::fs;
use std::path::PathBuf;

/// A path nothing is at yet.
pub fn temp_path(label: &str) -> PathBuf {
    let mut bytes = [0u8; 6];
    rand::thread_rng().fill_bytes(&mut bytes);
    let suffix: String = bytes.iter().map(|b| format!("{b:02x}")).collect();
    std::env::temp_dir().join(format!("techat-desktop-test-{label}-{suffix}"))
}

/// A new, empty folder.
pub fn temp_dir(label: &str) -> PathBuf {
    let dir = temp_path(label);
    fs::create_dir_all(&dir).unwrap();
    dir
}
