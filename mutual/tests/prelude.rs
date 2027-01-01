//! Each kind of declaration shadows only the prelude name it declares, in a file and in the REPL.
use mutual::{check, eval, ReplSession};

const PRELUDE: [&str; 3] = ["Option", "Some", "None"];

/// A declaration of `{}` and a statement that uses it, with the statement's output.
struct Kind {
    name: &'static str,
    declaration: &'static str,
    usage: &'static str,
    output: &'static str,
    // Whether the declaration hides a prelude type or value of the same name outside itself.
    shadows_type: bool,
    shadows_value: bool,
}

const KINDS: [Kind; 7] = [
    Kind {
        name: "fn",
        declaration: "fn {}(x: u8) -> u8 { x + 1 }",
        usage: "print({}(3u8))",
        output: "4",
        shadows_type: false,
        shadows_value: true,
    },
    Kind {
        name: "struct",
        declaration: "struct {} { v: u8 }",
        usage: "print({} { v: 3u8 }.v)",
        output: "3",
        shadows_type: true,
        shadows_value: true,
    },
    Kind {
        name: "enum variant",
        declaration: "enum Zz { {}(u8), Zq }",
        usage: "print(match {}(3u8) { Zq -> 0u8, Zz::{}(v) -> v })",
        output: "3",
        shadows_type: false,
        shadows_value: true,
    },
    Kind {
        name: "enum",
        declaration: "enum {} { Zv(u8) }",
        usage: "print(match {}::Zv(3u8) { Zv(v) -> v })",
        output: "3",
        shadows_type: true,
        shadows_value: false,
    },
    Kind {
        name: "struct type",
        declaration: "struct {} { v: u8 }\nfn zz(s: {}) -> u8 { s.v }",
        usage: "print(zz({} { v: 3u8 }))",
        output: "3",
        shadows_type: true,
        shadows_value: true,
    },
    Kind {
        name: "fn type parameter",
        declaration: "fn zz<{}>(x: {}) -> {} { y: {} = x; y }",
        usage: "print(zz(3u8))",
        output: "3",
        shadows_type: false,
        shadows_value: false,
    },
    Kind {
        name: "impl type parameter",
        declaration:
            "struct Zw<t> { x: t }\nimpl Zw<{}> { fn get(self) -> {} { y: {} = self.x; y } }",
        usage: "print(Zw { x: 3u8 }.get())",
        output: "3",
        shadows_type: false,
        shadows_value: false,
    },
];

/// Statements that use prelude names, with their output and the names each depends on.
const PROBES: [(&str, &str, &[&str]); 4] = [
    ("print(Some(1u8))", "Some(1)", &["Some"]),
    (
        "n: Option<u8> = None; print(n)",
        "None",
        &["Option", "None"],
    ),
    ("print(Option::Some(2u8))", "Some(2)", &["Option"]),
    (
        "print(match Option::None { Option::Some(v) -> v, Option::None -> 5u8 })",
        "5",
        &["Option"],
    ),
];

/// The statements of one case, with the output they must print.
fn case(kind: &Kind, name: &str) -> (String, Vec<String>, String) {
    let declaration = kind.declaration.replace("{}", name);
    let shadowed = |n: &str| {
        let type_name = n == "Option";
        n == name && (type_name && kind.shadows_type || !type_name && kind.shadows_value)
    };
    let mut statements = vec![kind.usage.replace("{}", name)];
    let mut output = format!("{}\n", kind.output);
    for (probe, printed, uses) in PROBES {
        if !uses.iter().any(|n| shadowed(n)) {
            statements.push(probe.to_owned());
            output += &format!("{printed}\n");
        }
    }
    (declaration, statements, output)
}

fn file(declaration: &str, statements: &[String]) -> Result<String, String> {
    let source = format!(
        "{declaration}\nfn main() {{\n{}\n}}\n",
        statements.join("\n")
    );
    let program = check(&source).map_err(|e| format!("{e:?}"))?;
    let mut out = Vec::new();
    eval(&program, &mut out).map_err(|e| format!("{e:?}"))?;
    Ok(String::from_utf8(out).unwrap())
}

// The first statement runs before the declaration, so the prelude is already declared when the
// declaration shadows it.
fn repl(declaration: &str, statements: &[String]) -> Result<String, String> {
    let mut session = ReplSession::default();
    let mut out = Vec::new();
    let mut submit = |source: &str, declarations: bool| {
        let parse = if declarations {
            syntax::parse_file
        } else {
            syntax::parse_submission
        };
        let tree = parse(source).into_result().map_err(|e| format!("{e:?}"))?;
        session
            .submit(tree, &mut out)
            .map(drop)
            .map_err(|r| format!("{:?}", r.diagnostics))
    };
    submit("print(0u8)", false)?;
    submit(declaration, true)?;
    for statement in statements {
        submit(statement, false)?;
    }
    Ok(String::from_utf8(out).unwrap().replacen("0\n", "", 1))
}

#[test]
fn a_declaration_shadows_only_its_own_prelude_name() {
    let mut failures = Vec::new();
    for kind in &KINDS {
        for name in PRELUDE {
            let (declaration, statements, expected) = case(kind, name);
            for (mode, run) in [("file", file as fn(&_, &_) -> _), ("repl", repl)] {
                let found = run(&declaration, &statements);
                if found.as_deref() != Ok(expected.as_str()) {
                    failures.push(format!(
                        "{} `{name}` ({mode}):\n{declaration}\n{}\nexpected {expected:?}, found {found:?}",
                        kind.name,
                        statements.join("\n")
                    ));
                }
            }
        }
    }
    assert!(failures.is_empty(), "{}", failures.join("\n\n"));
}
