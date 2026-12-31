//! Enumerate every word up to a bound in each fixed, typed fragment alphabet.
use mutual::{check, eval, DiagnosticKind, RuntimeKind};
use std::{collections::BTreeMap, panic::catch_unwind};

const HEADER: &str = "
linear struct Tx { id: u32 }
fn begin(id: u32) -> Tx { print(1000u32 + id); Tx { id: id } }
fn rollback(t: Tx) { Tx { id } = t; print(2000u32 + id) }
fn replace(r: &mut Tx, id: u32) { old = *r; *r := begin(id); rollback(old) }
fn take(b: Box<u8>) { print(unbox(b)) }
fn bump(r: &mut u8) { *r := *r + 1 }
";

struct Space {
    setup: &'static str,
    operations: &'static [&'static str],
}

// A # expands to the statement position. Each allocation site runs at most once.
const SPACES: &[Space] = &[
    Space {
        setup: "mut x: u8; mut y = 0u8;",
        operations: &[
            "print(x)",
            "x := y",
            "if y == 0 { x := 1 }",
            "while y < 2 { y := y + 1; x := y }",
            "bump(&mut x)",
            "match y { n if n == 0 -> print(n), _ -> print(y) }",
        ],
    },
    Space {
        setup: "mut b = box(1u8); mut c: Box<u8>;",
        operations: &[
            "c := b",
            "take(b)",
            "take(c)",
            "b := box(2u8)",
            "b := c",
            "if true { c := b }",
        ],
    },
    Space {
        setup: "mut t = begin(0); r = &mut t;",
        operations: &[
            "rollback(*r)",
            "*r := begin(#)",
            "rollback(t)",
            "t := begin(#)",
            "print((*r).id)",
            "if true { rollback(*r) }",
            "replace(r, #)",
            "match *r { old if old.id == 0 -> rollback(old), rest -> rollback(rest) }",
            "{ old = *r; *r := begin(#); rollback(old) }",
        ],
    },
    Space {
        setup: "mut p = (box(1u8), 2u8); r = &p.1;",
        operations: &[
            "p.0 := box(3u8)",
            "take(p.0)",
            "print(*r)",
            "bump(&mut p.1)",
            "{ (b, n) = p; take(b); print(n) }",
        ],
    },
    Space {
        setup: "mut a = [begin(0), begin(1)];",
        operations: &[
            "for t in a { rollback(t) }",
            "for t in &a { print((*t).id) }",
            "for t in &mut a { (*t).id := (*t).id }",
            "{ [x, y] = a; rollback(x); rollback(y) }",
            "a[0] := begin(#)",
            "print(a[2].id)",
        ],
    },
    Space {
        setup: "mut a = [1u8, 2]; r = &mut a[0];",
        operations: &[
            "a[1] := 3",
            "*r := 4",
            "print(*r)",
            "for n in &mut a { bump(n) }",
            "for n in &a { print(*n) }",
            "for n in a { print(n) }",
        ],
    },
];

fn words(size: usize, depth: usize, word: &mut Vec<usize>, visit: &mut impl FnMut(&[usize])) {
    visit(word);
    if word.len() == depth {
        return;
    }
    for i in 0..size {
        word.push(i);
        words(size, depth, word, visit);
        word.pop();
    }
}

#[derive(Default, Debug)]
struct Counts {
    accepted: usize,
    rejected: usize,
    runtime_errors: BTreeMap<String, usize>,
    transactions: usize,
    panics: usize,
}

#[derive(Default)]
struct Example {
    count: usize,
    source: String,
}

#[derive(Default)]
struct Report {
    counts: Counts,
    failures: BTreeMap<String, Example>,
}

impl Report {
    fn fail(&mut self, reason: String, src: &str) {
        let example = self.failures.entry(reason).or_default();
        example.count += 1;
        if example.count == 1 || src.len() < example.source.len() {
            example.source = src.into();
        }
    }

    fn program(&mut self, src: &str) {
        let program = match catch_unwind(|| check(src)) {
            Ok(Ok(program)) => program,
            Ok(Err(errors)) => {
                self.counts.rejected += 1;
                for error in errors {
                    if !matches!(
                        error.kind,
                        DiagnosticKind::Ownership | DiagnosticKind::Type(_)
                    ) {
                        self.fail(format!("P4 {:?}: {}", error.kind, error.message), src);
                    }
                }
                return;
            }
            Err(payload) => {
                self.panic(payload, src);
                return;
            }
        };
        self.counts.accepted += 1;
        match catch_unwind(|| {
            let mut out = Vec::new();
            eval(&program, &mut out).map(|()| out)
        }) {
            Err(payload) => self.panic(payload, src),
            Ok(Err(error)) => {
                *self
                    .counts
                    .runtime_errors
                    .entry(format!("{:?}", error.kind))
                    .or_default() += 1;
                if error.kind == DiagnosticKind::Runtime(RuntimeKind::Uninitialized) {
                    self.fail(format!("P1 {}", error.message), src);
                }
            }
            Ok(Ok(out)) => {
                // All ordinary numeric prints in these fragments are below 1000.
                let mut events = BTreeMap::new();
                for line in String::from_utf8_lossy(&out).lines() {
                    let Ok(n) = line.parse::<u32>() else {
                        self.fail(format!("P3 unreadable event stream: {line}"), src);
                        return;
                    };
                    match n {
                        1000..2000 => events.entry(n - 1000).or_insert([0, 0])[0] += 1,
                        2000..3000 => events.entry(n - 2000).or_insert([0, 0])[1] += 1,
                        _ => (),
                    }
                }
                for (id, counts) in events {
                    self.counts.transactions += counts[0];
                    if counts != [1, 1] {
                        self.fail(format!("P3 id={id} begin/rollback={counts:?}"), src);
                    }
                }
            }
        }
    }

    fn panic(&mut self, payload: Box<dyn std::any::Any + Send>, src: &str) {
        self.counts.panics += 1;
        let message = payload
            .downcast_ref::<String>()
            .map(String::as_str)
            .or_else(|| payload.downcast_ref::<&str>().copied())
            .unwrap_or("unknown panic");
        self.fail(format!("P2 {message}"), src);
    }
}

fn programs(depth: usize) -> Report {
    let mut report = Report::default();
    for space in SPACES {
        words(
            space.operations.len(),
            depth,
            &mut Vec::new(),
            &mut |word| {
                let mut src = format!("{HEADER}fn main() {{ {}\n", space.setup);
                for (position, &op) in word.iter().enumerate() {
                    src.push_str(&space.operations[op].replace('#', &(position + 2).to_string()));
                    src.push_str(";\n");
                }
                src.push('}');
                report.program(&src);
            },
        );
    }
    report
}

#[derive(Clone, Copy)]
enum Shape {
    Enum,
    Tuple,
    Record,
    Array,
}

impl Shape {
    fn pattern(self, x: &str, y: &str) -> String {
        match self {
            Self::Enum => format!("B({x})"),
            Self::Tuple => format!("({x}, {y})"),
            Self::Record => format!("P {{ x: {x}, y: {y} }}"),
            Self::Array => format!("[{x}, {y}]"),
        }
    }

    // Map every possible diagnostic witness to the concrete values it denotes.
    fn patterns(self) -> BTreeMap<String, u8> {
        let mut patterns = BTreeMap::new();
        if matches!(self, Self::Enum) {
            for (bit, value) in ["false", "true"].into_iter().enumerate() {
                patterns.insert(self.pattern(value, "_"), 1 << bit);
            }
            patterns.insert(self.pattern("_", "_"), 3);
            patterns.insert("A".into(), 4);
            patterns.insert("_".into(), 7);
            return patterns;
        }
        for (index, (a, b)) in [
            ("false", "false"),
            ("false", "true"),
            ("true", "false"),
            ("true", "true"),
        ]
        .into_iter()
        .enumerate()
        {
            for x in [a, "_"] {
                for y in [b, "_"] {
                    *patterns.entry(self.pattern(x, y)).or_default() |= 1 << index;
                }
            }
        }
        patterns.insert("_".into(), 15);
        patterns
    }
}

// Array arm syntax is explicitly unsupported by lowering. Exercise the same
// inference entry point on a match HIR as well as probing the source frontend.
fn array_match(rows: &[&str]) -> Result<(), Vec<mutual::Diagnostic>> {
    use infer::hir::{Arm, Expr, ExprId, ExprKind, Pattern, Shape};
    let mut module = check("fn f(v: [bool; 2]) {}").unwrap().module().clone();
    let body = &mut module.functions[0].body;
    let mut next = body.id.0 + 1;
    let mut expr = |kind| {
        let id = ExprId(next);
        next += 1;
        Expr {
            id,
            span: body.span,
            kind,
        }
    };
    let mut arms = Vec::new();
    for row in rows {
        let (pat, guard) = row.split_once(" if ").map_or((*row, None), |(p, g)| {
            (p, Some(expr(ExprKind::Bool(g.parse().unwrap()))))
        });
        let pattern = if pat == "_" {
            Pattern::Any(None)
        } else {
            let elements = pat
                .trim_matches(['[', ']'])
                .split(", ")
                .map(|atom| match atom {
                    "_" => Pattern::Any(None),
                    b => Pattern::Bool(b.parse().unwrap(), syntax::TextRange::default()),
                })
                .collect();
            Pattern::Product(Shape::Array, elements, syntax::TextRange::default())
        };
        arms.push(Arm(pattern, guard, expr(ExprKind::Unit)));
    }
    body.kind = ExprKind::Match(Box::new(expr(ExprKind::Var("v".into()))), arms);
    infer::check_module(&module)
        .map(|_| ())
        .map_err(|errors| errors.into_iter().map(mutual::Diagnostic::from).collect())
}

fn matrices(depth: usize, array_source: bool) -> Report {
    let mut report = Report::default();
    for shape in [Shape::Enum, Shape::Tuple, Shape::Record, Shape::Array] {
        if array_source && !matches!(shape, Shape::Array) {
            continue;
        }
        let (decl, ty) = match shape {
            Shape::Enum => ("enum E { A, B(bool) }", "E"),
            Shape::Tuple => ("", "(bool, bool)"),
            Shape::Record => ("struct P { x: bool, y: bool }", "P"),
            Shape::Array => ("", "[bool; 2]"),
        };
        let patterns = shape.patterns();
        let mut rows = vec![shape.pattern("true", "_"), shape.pattern("false", "_")];
        if matches!(shape, Shape::Enum) {
            rows.push("A".into());
        } else {
            rows.push(shape.pattern("_", "true"));
            rows.push(shape.pattern("false", "false"));
            rows.push(shape.pattern("_", "_"));
        }
        rows.extend([
            "_".into(),
            "_ if true".into(),
            format!("{} if false", rows[0]),
        ]);
        words(rows.len(), depth, &mut Vec::new(), &mut |word| {
            if word.is_empty() {
                return;
            }
            let mut missing = patterns["_"];
            let mut arms = Vec::new();
            for &index in word {
                let row = &rows[index];
                if let Some(mask) = patterns.get(row) {
                    missing &= !mask;
                }
                arms.push(row.as_str());
            }
            let src = format!(
                "{decl}\nfn f(v: {ty}) {{ match v {{ {} }} }}\nfn main() {{}}",
                arms.iter()
                    .map(|row| format!("{row} -> ()"))
                    .collect::<Vec<_>>()
                    .join(", ")
            );
            if array_source && arms.iter().any(|row| row.contains('[')) {
                // Array patterns in match arms are deferred, so the frontend must refuse them.
                match check(&src) {
                    Err(errors)
                        if errors
                            .iter()
                            .all(|e| matches!(e.kind, DiagnosticKind::Lower(_))) =>
                    {
                        report.counts.rejected += 1;
                    }
                    other => report.fail(
                        format!("deferred array arm not refused: {:?}", other.err()),
                        &src,
                    ),
                }
                return;
            }
            match catch_unwind(|| {
                if matches!(shape, Shape::Array) && !array_source {
                    return array_match(&arms);
                }
                check(&src).map(|_| ())
            }) {
                Ok(Ok(_)) => {
                    report.counts.accepted += 1;
                    if missing != 0 {
                        report.fail(format!("P5 accepted, missing mask {missing}"), &src);
                    }
                }
                Ok(Err(errors)) => {
                    report.counts.rejected += 1;
                    if let Some(error) = errors.iter().find(|e| {
                        !matches!(e.kind, DiagnosticKind::Type(_) | DiagnosticKind::Ownership)
                    }) {
                        report.fail(
                            format!(
                                "P4/P5 {:?}: {} (expected {})",
                                error.kind,
                                error.message,
                                if missing == 0 {
                                    "accept"
                                } else {
                                    "NonExhaustive with witness"
                                }
                            ),
                            &src,
                        );
                        return;
                    }
                    let valid = matches!(errors.as_slice(), [e] if
                        e.kind == DiagnosticKind::Type(infer::ErrorKind::NonExhaustive)
                        && e.message.strip_prefix("missing pattern: ").and_then(|w| patterns.get(w))
                            .is_some_and(|mask| mask & missing == *mask && *mask != 0));
                    if !valid {
                        report.fail(format!("P5 missing mask {missing}, got {errors:?}"), &src);
                    }
                }
                Err(payload) => report.panic(payload, &src),
            }
        });
    }
    report
}

fn enumerate(depth: usize) {
    let programs = programs(depth);
    let matrices = matrices(depth, false);
    eprintln!(
        "depth {depth}, programs {:?}, matrices {:?}",
        programs.counts, matrices.counts
    );
    for (reason, example) in programs.failures.iter().chain(&matrices.failures) {
        eprintln!("{reason} ({} cases)\n{}", example.count, example.source);
    }
    assert!(programs.failures.is_empty() && matrices.failures.is_empty());
}

#[test]
fn bounded() {
    enumerate(2);
}

#[test]
#[ignore = "larger exhaustive space"]
fn bounded_full() {
    let arrays = matrices(3, true);
    eprintln!("array source {:?}", arrays.counts);
    for (reason, example) in &arrays.failures {
        eprintln!("{reason} ({} cases)\n{}", example.count, example.source);
    }
    enumerate(3);
    assert!(arrays.failures.is_empty());
}

/// Returned-view callees, as (signature, body). `{s}` is the struct argument and `{c}` a bool.
const RETURNS: &[(&str, &str)] = &[
    ("s: &S", "&{s}.a"),
    ("s: &S", "&{s}.p.0"),
    ("s: &S, c: bool", "if {c} { &{s}.a } else { &{s}.b }"),
    ("s: &mut S", "&mut {s}.a"),
    ("s: &mut S", "&mut {s}.p.0"),
    (
        "s: &mut S, c: bool",
        "if {c} { &mut {s}.a } else { &mut {s}.b }",
    ),
    ("s: &S, u: &S", "&{s}.a"),
    ("s: &mut S, u: &mut S", "&mut {s}.a"),
];

const AFTER: &[&str] = &[
    "print(*r)",
    "s.a := 9",
    "s.b := 9",
    "s.p.1 := 9",
    "print(s.a)",
    "print(s.p.0)",
    "u.a := 9",
];

/// Extracting a returned view into a private function gives the same verdict and output as
/// writing it inline; a public function, judged by its signature, is never more permissive.
#[test]
fn returned_views_match_inlining() {
    let mut failures = Vec::new();
    for ((params, body), via_view) in RETURNS.iter().flat_map(|r| [(r, false), (r, true)]) {
        let exclusive = params.contains("&mut");
        // Each parameter is passed as a borrow of the struct with its name, or as the bool `c`.
        let args: Vec<String> = params
            .split(", ")
            .map(|p| match p.split_once(": ").unwrap() {
                (name, "bool") => name.to_string(),
                (name, ty) => format!("{}{name}", ty.trim_end_matches('S')),
            })
            .collect();
        let mut args = args.join(", ");
        let callee = body.replace("{s}", "s").replace("{c}", "c");
        let mut expr = callee.clone();
        // Pass `s` through a view variable that stays usable after the call.
        let view = if !via_view {
            ""
        } else if exclusive {
            "    v = &mut s\n"
        } else {
            "    v = &s\n"
        };
        if via_view {
            let borrow = if exclusive { "&mut s" } else { "&s" };
            args = args.replacen(borrow, "v", 1);
            expr = body.replace("{s}", "v").replace("{c}", "c");
        }
        let mut after = AFTER.to_vec();
        if exclusive {
            after.push("*r := 7");
        }
        words(after.len(), 3, &mut Vec::new(), &mut |word| {
            let rest: String = word
                .iter()
                .map(|&i| format!("    {}\n", after[i]))
                .collect();
            let main = |init: &str| {
                format!(
                    "fn main() {{\n    mut s = S {{ a: 1, b: 2, p: (3, 4) }}\n    mut u = S {{ a: 5, b: 6, p: (7, 8) }}\n    c = true\n{view}    r = {init}\n{rest}    print(s.b)\n    print(u.a)\n}}\n"
                )
            };
            let decl = "struct S { a: u8, b: u8, p: (u8, u8) }\n";
            let call = |vis: &str| {
                format!(
                    "{decl}{vis}fn f({params}) -> {} {{ {callee} }}\n{}",
                    if exclusive { "&mut u8" } else { "&u8" },
                    main(&format!("f({args})"))
                )
            };
            let inlined = format!("{decl}{}", main(&expr));
            let run = |src: &str| {
                check(src).ok().map(|p| {
                    let mut out = Vec::new();
                    let result = eval(&p, &mut out).map_err(|e| format!("{:?}", e.kind));
                    (result, out)
                })
            };
            let (private, public, inline) = (run(&call("")), run(&call("pub ")), run(&inlined));
            if private.is_some() != inline.is_some() {
                failures.push(format!(
                    "verdict differs (private {}, inline {}):\n{}",
                    private.is_some(),
                    inline.is_some(),
                    call("")
                ));
            } else if let (Some(a), Some(b)) = (&private, &inline) {
                if a != b {
                    failures.push(format!("run differs:\n{}", call("")));
                }
            }
            if public.is_some() && inline.is_none() {
                failures.push(format!("public is more permissive:\n{}", call("pub ")));
            }
        });
    }
    let mut kinds = BTreeMap::<&str, usize>::new();
    for f in &failures {
        *kinds.entry(f.lines().next().unwrap()).or_default() += 1;
    }
    assert!(failures.is_empty(), "{kinds:?}\nfirst:\n{}", failures[0]);
}
