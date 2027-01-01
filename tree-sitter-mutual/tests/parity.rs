//! The editor grammar accepts every file that the compiler's parser accepts.
use std::{fs, path::Path};

fn walk(dir: &Path, out: &mut Vec<std::path::PathBuf>) {
    for entry in fs::read_dir(dir).unwrap() {
        let path = entry.unwrap().path();
        if path.is_dir() {
            walk(&path, out);
        } else if path.extension().is_some_and(|e| e == "mt") {
            out.push(path);
        }
    }
}

fn first_error(node: tree_sitter::Node<'_>) -> Option<tree_sitter::Node<'_>> {
    if node.is_error() || node.is_missing() {
        return Some(node);
    }
    if !node.has_error() {
        return None;
    }
    let mut cursor = node.walk();
    let children: Vec<_> = node.children(&mut cursor).collect();
    children.into_iter().find_map(first_error)
}

#[test]
fn every_file_the_parser_accepts_has_no_error_node() {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).parent().unwrap();
    let mut paths = Vec::new();
    walk(&root.join("examples"), &mut paths);
    walk(&root.join("mutual/tests"), &mut paths);
    paths.sort();
    let mut parser = tree_sitter::Parser::new();
    parser
        .set_language(&tree_sitter_mutual::LANGUAGE.into())
        .unwrap();
    let mut checked = 0;
    let mut failures = Vec::new();
    for path in paths {
        let source = fs::read_to_string(&path).unwrap();
        if syntax::parse_file(&source).into_result().is_err() {
            continue;
        }
        checked += 1;
        let tree = parser.parse(&source, None).unwrap();
        if let Some(node) = first_error(tree.root_node()) {
            let name = path.strip_prefix(root).unwrap().display();
            let at = node.start_position();
            let text = &source[node.byte_range()];
            failures.push(format!(
                "{name}:{}:{}: {} at `{text}`",
                at.row + 1,
                at.column + 1,
                node.to_sexp()
            ));
        }
    }
    assert!(checked > 100, "only {checked} files parsed");
    assert!(failures.is_empty(), "{}", failures.join("\n"));
}
