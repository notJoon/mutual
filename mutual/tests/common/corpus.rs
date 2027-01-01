//! Collects the `.mt` corpus. It needs only `std`, so the editor grammar tests share it.
use std::{fs, path::Path, path::PathBuf};

/// The repository root, above the crate at `manifest`.
pub fn root(manifest: &str) -> &Path {
    Path::new(manifest).parent().unwrap()
}

/// Every `.mt` file under `examples/` and `mutual/tests/` of `root`, in path order.
pub fn paths(root: &Path) -> Vec<PathBuf> {
    fn walk(dir: &Path, out: &mut Vec<PathBuf>) {
        for entry in fs::read_dir(dir).unwrap() {
            let path = entry.unwrap().path();
            if path.is_dir() {
                walk(&path, out);
            } else if path.extension().is_some_and(|e| e == "mt") {
                out.push(path);
            }
        }
    }

    let mut out = Vec::new();
    walk(&root.join("examples"), &mut out);
    walk(&root.join("mutual/tests"), &mut out);
    out.sort();
    out
}
