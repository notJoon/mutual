use mutual::fmt::{format, format_with, Config};
use std::{fs, path::Path};
use syntax::{SyntaxElement, SyntaxKind, SyntaxNode};

fn collect_comments(node: &SyntaxNode) -> Vec<String> {
    node.descendants_with_tokens()
        .filter_map(SyntaxElement::into_token)
        .filter(|t| t.kind() == SyntaxKind::COMMENT)
        .map(|t| t.text().trim_end().to_owned())
        .collect()
}

fn assert_invariants(src: &str, formatted: &str) {
    // No trailing whitespace on any line.
    for (idx, line) in formatted.lines().enumerate() {
        assert_eq!(
            line,
            line.trim_end(),
            "trailing whitespace on line {}: {line:?}",
            idx + 1
        );
    }

    // Reparse cleanly.
    let orig_tree = syntax::parse_file(src).into_result().unwrap();
    let fmt_tree = syntax::parse_file(formatted)
        .into_result()
        .unwrap_or_else(|e| panic!("formatted output failed to parse: {e:?}\n---\n{formatted}"));

    // Preserve CST structure (ignoring trivia).
    assert_eq!(
        syntax::sexp(&orig_tree),
        syntax::sexp(&fmt_tree),
        "AST changed after formatting:\n---\n{formatted}"
    );

    // Preserve every comment verbatim.
    assert_eq!(
        collect_comments(&orig_tree),
        collect_comments(&fmt_tree),
        "comments changed after formatting:\n---\n{formatted}"
    );

    // Idempotency.
    let second = format(formatted).unwrap();
    assert_eq!(formatted, second, "formatter is not idempotent");
}

#[test]
fn formats_all_examples_and_preserves_semantics() {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).parent().unwrap();
    let mut files = vec![root.join("syntax/tests/examples.mt")];
    for entry in fs::read_dir(root.join("examples")).unwrap() {
        let path = entry.unwrap().path();
        if path.extension().is_some_and(|e| e == "mt") {
            files.push(path);
        }
    }
    files.sort();
    assert!(!files.is_empty());

    for path in files {
        let src = fs::read_to_string(&path).unwrap();
        let formatted = format(&src)
            .unwrap_or_else(|e| panic!("failed to format {}: {e:?}", path.display()));
        assert_invariants(&src, &formatted);

        // If the example has a golden `.out` file, verify formatted code produces the same output.
        let out_path = path.with_extension("out");
        if out_path.exists() {
            let expected = fs::read(&out_path).unwrap();
            let program = mutual::check(&formatted)
                .unwrap_or_else(|e| panic!("formatted {} failed check: {e:?}", path.display()));
            let mut actual = Vec::new();
            mutual::eval(&program, &mut actual).unwrap();
            assert_eq!(actual, expected, "eval mismatch for {}", path.display());
        }
    }
}

#[test]
fn empty_and_comment_only_files() {
    assert_eq!(format("").unwrap(), "");
    assert_eq!(format("   \n\n\t\n").unwrap(), "");
    assert_eq!(
        format("  // hello\n\n\n// world  \n").unwrap(),
        "// hello\n\n// world\n"
    );
}

#[test]
fn structs_enums_traits_and_impls() {
    let src = "\
import a::b
pub import c::d
copy struct Empty {}
linear view struct Transfer { buf: &mut [u8], len: usize }
enum Option<a> { None, Some(a) }
trait Show { fn show(&self) -> i32; fn extra(&self) }
impl Show for Empty { fn show(&self) -> i32 { 0 }; fn extra(&self) {} }
";
    let expected = "\
import a::b
pub import c::d

copy struct Empty {}

linear view struct Transfer {
    buf: &mut [u8],
    len: usize,
}

enum Option<a> {
    None,
    Some(a),
}

trait Show {
    fn show(&self) -> i32
    fn extra(&self)
}

impl Show for Empty {
    fn show(&self) -> i32 {
        0
    }

    fn extra(&self) {}
}
";
    let formatted = format(src).unwrap();
    assert_eq!(formatted, expected);
    assert_invariants(src, &formatted);
}

#[test]
fn function_signatures_and_clauses() {
    let src = "\
pub fn f<a: Ord, b>(x, y: a, z: &mut b) -> &a from x use (z: mut z.a, z.b) where a: Ord, b: Copy {
  x
}
pub fn very_long_function_name<a: Ord, b>(first_param, second_param: a, third_param: &mut b) -> &a from first_param {
  first_param
}
fn decl_one(x: i32) -> i32
fn decl_two(x: i32) -> i32
";
    let expected = "\
pub fn f<a: Ord, b>(x, y: a, z: &mut b) -> &a from x use (z: mut z.a, z.b) where a: Ord, b: Copy {
    x
}

pub fn very_long_function_name<a: Ord, b>(
    first_param, second_param: a,
    third_param: &mut b,
) -> &a from first_param {
    first_param
}

fn decl_one(x: i32) -> i32
fn decl_two(x: i32) -> i32
";
    let formatted = format(src).unwrap();
    assert_eq!(formatted, expected);
    assert_invariants(src, &formatted);
}

#[test]
fn preserves_meaningful_trailing_semicolon() {
    let src = "\
fn discard() {
  1; 2;
}
fn keep_value() -> i32 {
  x = 1;
  x + 1
}
";
    let expected = "\
fn discard() {
    1
    2;
}

fn keep_value() -> i32 {
    x = 1
    x + 1
}
";
    let formatted = format(src).unwrap();
    assert_eq!(formatted, expected);
    assert_invariants(src, &formatted);
}

#[test]
fn wraps_long_calls_records_arrays_and_binary_expressions() {
    let src = "\
fn long_stuff(first_argument: i32, second_argument: i32, third_argument: i32, fourth_argument: i32) -> i32 {
  a = some_very_long_function_call(first_argument, second_argument, third_argument, fourth_argument, 100)
  b = RecordName { first_field: first_argument, second_field: second_argument, third_field: third_argument, ..base }
  c = first_argument + second_argument + third_argument + fourth_argument + first_argument + second_argument
  d = (1,)
  e = [first_argument, second_argument, third_argument, fourth_argument, first_argument, second_argument]
  a + c
}
";
    let formatted = format(src).unwrap();
    assert_invariants(src, &formatted);
    assert!(formatted.contains("..base\n"), "{formatted}");
    assert!(!formatted.contains("..base,"), "{formatted}");
    assert!(formatted.contains("d = (1,)"), "{formatted}");
    // Every binary operator wrap puts the operator at the end of the line (ASI safe).
    assert!(formatted.contains("+\n"), "{formatted}");
}

#[test]
fn control_flow_lambdas_types_and_patterns() {
    let src = "\
fn demo(f: for<a> a -> a, g: mut i32 -> i32, h: fn(i32 -> i32), k: dyn(once i32 -> i32)) {
  mut acc: i32
  acc := 0
  if let Some(v) = x { acc += v } else if y { acc -= 1 } else { acc := 2 }
  while let Some(v) = next() { break }
  for i in 0..10 { continue }
  loop { return }
  unsafe { p = (x: i32); (a, b) = (1, 2); [u, v] = [3, 4]; Foo { x, y: z, .. } = r }
  id = x -> x
  add = (x: i32, y: i32) -> { x + y }
  _ = f::<i32>(1)
  _ = [0u8; 4]
}
";
    let formatted = format(src).unwrap();
    assert_invariants(src, &formatted);
    assert!(formatted.contains("for<a> a -> a"), "{formatted}");
    assert!(formatted.contains("mut i32 -> i32"), "{formatted}");
    assert!(formatted.contains("fn(i32 -> i32)"), "{formatted}");
    assert!(formatted.contains("dyn(once i32 -> i32)"), "{formatted}");
    assert!(formatted.contains("Foo { x, y: z, .. } = r"), "{formatted}");
    assert!(formatted.contains("0..10"), "{formatted}");
    assert!(formatted.contains("} else if y {"), "{formatted}");
}

#[test]
fn comments_and_blank_lines_are_preserved() {
    let src = "\
// file header

fn f() { // open comment
  // before a
  a = 1 // trailing a


  // after blank
  b = 2
  // dangling inside block
}
// trailing file comment
";
    let expected = "\
// file header

fn f() { // open comment
    // before a
    a = 1 // trailing a

    // after blank
    b = 2
    // dangling inside block
}
// trailing file comment
";
    let formatted = format(src).unwrap();
    assert_eq!(formatted, expected);
    assert_invariants(src, &formatted);
}

#[test]
fn custom_config_is_respected() {
    let src = "fn f(a: i32, b: i32) -> i32 { a + b }\n";
    let config = Config {
        indent_width: 2,
        max_width: 20,
    };
    let formatted = format_with(src, &config).unwrap();
    assert_eq!(
        formatted,
        "fn f(\n  a: i32,\n  b: i32,\n) -> i32 {\n  a + b\n}\n"
    );
}

#[test]
fn syntax_error_returns_err() {
    let err = format("fn broken( {").unwrap_err();
    assert!(!err.is_empty());
}
