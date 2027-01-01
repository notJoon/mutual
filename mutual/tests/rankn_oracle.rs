//! Compare verdicts on a closed core shared with the paper prototype.
//! Set MUTUAL_RANKN_ORACLE to the path printed by tools/rankn-oracle/setup.sh.
//! Override MUTUAL_RANKN_SEED and MUTUAL_RANKN_CASES to replay or extend a run.
use std::collections::BTreeMap;
use std::io::Write;
use std::path::Path;
use std::process::{Command, Stdio};

const SEED: u64 = 1;
const CASES: usize = 256;
const MAX_NODES: usize = 64;

#[derive(Clone, Copy)]
enum Language {
    Oracle,
    Mutual,
}

use Language::{Mutual, Oracle};

#[derive(Clone, Debug)]
enum Ty {
    Int,
    Var(u8),
    Arrow(Box<Ty>, Box<Ty>),
    Forall(u8, Box<Ty>),
}

impl Ty {
    fn render(&self, lang: Language) -> String {
        match self {
            Self::Int => match lang {
                Oracle => "Int".into(),
                Mutual => "i32".into(),
            },
            Self::Var(x) => format!("a{x}"),
            Self::Arrow(a, b) => format!("({} -> {})", a.render(lang), b.render(lang)),
            Self::Forall(x, t) => match lang {
                Oracle => format!("(forall a{x}. {})", t.render(lang)),
                Mutual => format!("(for<a{x}> {})", t.render(lang)),
            },
        }
    }

    fn size(&self) -> usize {
        match self {
            Self::Var(_) | Self::Int => 1,
            Self::Forall(_, t) => 1 + t.size(),
            Self::Arrow(a, b) => 1 + a.size() + b.size(),
        }
    }

    fn smaller(&self, scope: u64, sigma: bool) -> Vec<Self> {
        let mut out = Vec::new();
        match self {
            Self::Int | Self::Var(_) => {}
            Self::Forall(x, t) => {
                out.extend([Self::Int, *t.clone()]);
                out.extend(
                    t.smaller(scope | 1 << x, false)
                        .into_iter()
                        .map(|s| Self::Forall(*x, Box::new(s))),
                );
            }
            Self::Arrow(a, b) => {
                out.extend([Self::Int, *a.clone(), *b.clone()]);
                out.extend(
                    a.smaller(scope, true)
                        .into_iter()
                        .map(|s| Self::Arrow(Box::new(s), b.clone())),
                );
                out.extend(
                    b.smaller(scope, false)
                        .into_iter()
                        .map(|s| Self::Arrow(a.clone(), Box::new(s))),
                );
            }
        }
        out.retain(|t| t.valid(scope, sigma));
        out
    }

    // A forall can head a sigma, including an arrow domain. Its body and arrow results are rho.
    fn valid(&self, scope: u64, sigma: bool) -> bool {
        match self {
            Self::Int => true,
            Self::Var(x) => scope & (1 << x) != 0,
            Self::Forall(x, t) => sigma && t.valid(scope | (1 << x), false),
            Self::Arrow(a, b) => a.valid(scope, true) && b.valid(scope, false),
        }
    }
}

#[derive(Clone, Debug)]
enum Term {
    Int,
    Var(u8),
    Lam(u8, Option<Ty>, Box<Term>),
    App(Box<Term>, Box<Term>),
    Ann(Box<Term>, Ty),
    Let(u8, Box<Term>, Option<Ty>, Box<Term>),
}

impl Term {
    fn render(&self, lang: Language) -> String {
        match self {
            Self::Int => match lang {
                Oracle => "3".into(),
                Mutual => "3i32".into(),
            },
            Self::Var(x) => format!("x{x}"),
            Self::Lam(x, ty, body) => {
                let sep = match lang {
                    Oracle => "::",
                    Mutual => ":",
                };
                let param = ty.as_ref().map_or_else(
                    || format!("x{x}"),
                    |t| format!("(x{x} {sep} {})", t.render(lang)),
                );
                let body = body.render(lang);
                match lang {
                    Oracle => format!("(\\{param}. {body})"),
                    Mutual => format!("({param} -> {body})"),
                }
            }
            Self::App(f, arg) => {
                let (f, arg) = (f.render(lang), arg.render(lang));
                match lang {
                    Oracle => format!("({f} {arg})"),
                    Mutual => format!("{f}({arg})"),
                }
            }
            Self::Ann(e, t) => annotation(e, t, lang),
            Self::Let(x, e, t, body) => {
                let rhs = t
                    .as_ref()
                    .map_or_else(|| e.render(lang), |ty| annotation(e, ty, lang));
                let body = body.render(lang);
                match lang {
                    Oracle => format!("(let x{x} = {rhs} in {body})"),
                    Mutual => format!("{{ x{x} = {rhs}; {body} }}"),
                }
            }
        }
    }

    fn size(&self) -> usize {
        1 + match self {
            Self::Int | Self::Var(_) => 0,
            Self::Lam(_, ty, b) => ty.as_ref().map_or(0, Ty::size) + b.size(),
            Self::App(f, a) => f.size() + a.size(),
            Self::Ann(e, t) => e.size() + t.size(),
            Self::Let(_, e, t, b) => e.size() + t.as_ref().map_or(0, Ty::size) + b.size(),
        }
    }

    fn closed(&self, scope: u64) -> bool {
        match self {
            Self::Int => true,
            Self::Var(x) => scope & (1 << x) != 0,
            Self::Lam(x, _, b) => b.closed(scope | (1 << x)),
            Self::App(f, a) => f.closed(scope) && a.closed(scope),
            Self::Ann(e, _) => e.closed(scope),
            Self::Let(x, e, _, b) => e.closed(scope) && b.closed(scope | (1 << x)),
        }
    }

    fn smaller(&self) -> Vec<Self> {
        let mut out = Vec::new();
        match self {
            Self::Int | Self::Var(_) => {}
            Self::Lam(x, ty, b) => {
                out.extend([Self::Int, *b.clone()]);
                if let Some(t) = ty {
                    out.push(Self::Lam(*x, None, b.clone()));
                    out.extend(
                        t.smaller(0, true)
                            .into_iter()
                            .map(|s| Self::Lam(*x, Some(s), b.clone())),
                    );
                }
                out.extend(
                    b.smaller()
                        .into_iter()
                        .map(|s| Self::Lam(*x, ty.clone(), Box::new(s))),
                );
            }
            Self::App(f, a) => {
                out.extend([Self::Int, *f.clone(), *a.clone()]);
                out.extend(
                    f.smaller()
                        .into_iter()
                        .map(|s| Self::App(Box::new(s), a.clone())),
                );
                out.extend(
                    a.smaller()
                        .into_iter()
                        .map(|s| Self::App(f.clone(), Box::new(s))),
                );
            }
            Self::Ann(e, t) => {
                out.extend([Self::Int, *e.clone()]);
                out.extend(
                    t.smaller(0, true)
                        .into_iter()
                        .map(|s| Self::Ann(e.clone(), s)),
                );
                out.extend(
                    e.smaller()
                        .into_iter()
                        .map(|s| Self::Ann(Box::new(s), t.clone())),
                );
            }
            Self::Let(x, e, t, b) => {
                out.extend([Self::Int, *e.clone(), *b.clone()]);
                if let Some(t) = t {
                    out.push(Self::Ann(e.clone(), t.clone()));
                    out.extend(
                        t.smaller(0, true)
                            .into_iter()
                            .map(|s| Self::Let(*x, e.clone(), Some(s), b.clone())),
                    );
                }
                out.extend(
                    e.smaller()
                        .into_iter()
                        .map(|s| Self::Let(*x, Box::new(s), t.clone(), b.clone())),
                );
                out.extend(
                    b.smaller()
                        .into_iter()
                        .map(|s| Self::Let(*x, e.clone(), t.clone(), Box::new(s))),
                );
            }
        }
        out
    }
}

fn annotation(e: &Term, t: &Ty, lang: Language) -> String {
    let sep = match lang {
        Oracle => "::",
        Mutual => ":",
    };
    format!("({} {sep} {})", e.render(lang), t.render(lang))
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Property {
    Equivalence,
    Inclusion,
}

struct Gen {
    state: u64,
    property: Property,
}

impl Gen {
    fn pick(&mut self, n: u8) -> u8 {
        self.state = self
            .state
            .wrapping_mul(6364136223846793005)
            .wrapping_add(1442695040888963407);
        ((self.state >> 32) % u64::from(n)) as u8
    }

    fn ty(&mut self, depth: u8, vars: u8, sigma: bool) -> Ty {
        if depth > 0 {
            match self.pick(5) {
                0 | 1 => {
                    return Ty::Arrow(
                        Box::new(self.ty(depth - 1, vars, true)),
                        Box::new(self.ty(depth - 1, vars, false)),
                    )
                }
                2 | 3 if sigma => {
                    return Ty::Forall(vars, Box::new(self.ty(depth - 1, vars + 1, false)))
                }
                _ => {}
            }
        }
        if vars > 0 && self.pick(4) != 0 {
            return Ty::Var(self.pick(vars));
        }
        Ty::Int
    }

    fn term(&mut self, depth: u8, vars: u8) -> Term {
        use Term::*;
        if depth == 0 || self.pick(6) == 0 {
            if vars > 0 && self.pick(4) != 0 {
                return Var(self.pick(vars));
            }
            return Int;
        }
        let d = depth - 1;
        let choices = if self.property == Property::Inclusion {
            10
        } else {
            8
        };
        match self.pick(choices) {
            0 | 1 => {
                let t = (self.pick(2) == 0).then(|| self.ty(4, 0, true));
                Lam(vars, t, Box::new(self.term(d, vars + 1)))
            }
            2 => App(Box::new(self.term(d, vars)), Box::new(self.term(d, vars))),
            3 => Ann(Box::new(self.term(d, vars)), self.ty(4, 0, true)),
            4 => Let(
                vars,
                Box::new(self.term(d, vars)),
                Some(self.ty(4, 0, true)),
                Box::new(self.term(d, vars + 1)),
            ),
            // Give annotated lets an inhabitable polymorphic RHS and use it in a generated body.
            5 => {
                let a = Ty::Var(0);
                let id = Ty::Forall(0, Box::new(Ty::Arrow(Box::new(a.clone()), Box::new(a))));
                Let(
                    vars,
                    Box::new(Lam(vars, None, Box::new(Var(vars)))),
                    Some(id),
                    Box::new(self.term(d, vars + 1)),
                )
            }
            // A higher-rank parameter can consume values at different instantiations.
            6 => {
                let t = self.ty(4, 0, true);
                App(
                    Box::new(Lam(vars, Some(t), Box::new(self.term(d, vars + 1)))),
                    Box::new(Lam(vars, None, Box::new(Var(vars)))),
                )
            }
            8 => Let(
                vars,
                Box::new(self.term(d, vars)),
                None,
                Box::new(self.term(d, vars + 1)),
            ),
            // Applying a let-bound identity to itself needs let generalisation.
            9 => Let(
                vars,
                Box::new(Lam(vars, None, Box::new(Var(vars)))),
                None,
                Box::new(App(Box::new(Var(vars)), Box::new(Var(vars)))),
            ),
            _ => App(Box::new(Int), Box::new(self.term(d, vars))),
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum OracleVerdict {
    Accept,
    Reject,
    Error,
}

struct Verdict {
    oracle: OracleVerdict,
    output: String,
    diagnostics: Vec<mutual::Diagnostic>,
}

impl Verdict {
    fn report(&self, t: &Term) -> String {
        format!(
            "term: {t:?}\noracle: {}\noracle {:?}: {}\nmutual: {}\nmutual diagnostics: {:?}",
            t.render(Oracle),
            self.oracle,
            self.output.trim_end(),
            program(t),
            self.diagnostics
        )
    }
}

fn program(t: &Term) -> String {
    format!("fn main() {{ t = {} }}", t.render(Mutual))
}

fn compare(bin: &Path, t: &Term) -> Verdict {
    let src = t.render(Oracle);
    let mut child = Command::new(bin)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap_or_else(|e| panic!("starting {}: {e}", bin.display()));
    child
        .stdin
        .take()
        .unwrap()
        .write_all(src.as_bytes())
        .unwrap();
    let result = child.wait_with_output().unwrap();
    let mut output = String::from_utf8(result.stdout).unwrap();
    let oracle = if !result.status.success() {
        output.push_str(&format!(
            "{}: {}",
            result.status,
            String::from_utf8_lossy(&result.stderr)
        ));
        OracleVerdict::Error
    } else if [
        "Cannot unify types:",
        "Occurs check for ",
        "Subsumption check failed:",
        "Type not polymorphic enough",
    ]
    .iter()
    .any(|prefix| output.starts_with(prefix))
    {
        OracleVerdict::Reject
    } else if (output.starts_with('(') || output.starts_with('3'))
        && output.split_whitespace().any(|s| s == "::")
    {
        OracleVerdict::Accept
    } else {
        OracleVerdict::Error
    };
    let source = program(t);
    let mut diagnostics = mutual::check(&source).err().unwrap_or_default();
    diagnostics.retain(|d| d.kind != mutual::DiagnosticKind::Ownership);
    assert!(
        diagnostics
            .iter()
            .all(|d| matches!(d.kind, mutual::DiagnosticKind::Type(_))),
        "invalid mutual program: {source}\n{diagnostics:?}"
    );
    Verdict {
        oracle,
        output,
        diagnostics,
    }
}

fn shrink(bin: &Path, mut t: Term, mut verdict: Verdict) -> (Term, Verdict) {
    loop {
        let mut candidates = t.smaller();
        candidates.sort_by_key(Term::size);
        let next = candidates
            .into_iter()
            .filter(|s| s.closed(0))
            .find_map(|s| {
                let v = compare(bin, &s);
                (v.oracle == verdict.oracle
                    && v.diagnostics.is_empty() == verdict.diagnostics.is_empty())
                .then_some((s, v))
            });
        let Some(pair) = next else {
            return (t, verdict);
        };
        (t, verdict) = pair;
    }
}

#[test]
#[ignore = "requires the external higher-rank prototype"]
fn rankn_oracle() {
    run(Property::Equivalence);
}

#[test]
#[ignore = "requires the external higher-rank prototype"]
fn rankn_oracle_inclusion() {
    run(Property::Inclusion);
}

fn run(property: Property) {
    let Some(bin) = std::env::var_os("MUTUAL_RANKN_ORACLE") else {
        eprintln!(
            "Set MUTUAL_RANKN_ORACLE to the binary path printed by tools/rankn-oracle/setup.sh"
        );
        return;
    };
    let seed =
        std::env::var("MUTUAL_RANKN_SEED").map_or(SEED, |v| v.parse().expect("numeric seed"));
    let cases = std::env::var("MUTUAL_RANKN_CASES")
        .map_or(CASES, |v| v.parse().expect("numeric case count"));
    let mut gen = Gen {
        state: seed,
        property,
    };
    let (mut accepted, mut rejected, mut mismatches) = (0, 0, 0);
    let mut oracle_only = 0;
    let mut oracle_errors = 0;
    let mut examples = BTreeMap::new();
    let mut smallest_error: Option<(Term, Verdict)> = None;
    let bin = Path::new(&bin);
    for index in 0..cases {
        let t = loop {
            let t = gen.term(4, 0);
            if t.size() <= MAX_NODES {
                break t;
            }
        };
        let v = compare(bin, &t);
        match (v.oracle, v.diagnostics.is_empty()) {
            (OracleVerdict::Accept, true) => accepted += 1,
            (OracleVerdict::Reject, false) => rejected += 1,
            (OracleVerdict::Accept, false) if property == Property::Inclusion => oracle_only += 1,
            (OracleVerdict::Error, _) => {
                oracle_errors += 1;
                if smallest_error
                    .as_ref()
                    .is_none_or(|(prev, _)| t.size() < prev.size())
                {
                    smallest_error = Some((t, v));
                }
            }
            _ => {
                mismatches += 1;
                let original = v.report(&t);
                let (small, v) = shrink(bin, t, v);
                examples
                    .entry((small.size(), small.render(Oracle)))
                    .or_insert_with(|| {
                        format!(
                            "case {index}, generated {original}\nshrunk {}",
                            v.report(&small)
                        )
                    });
            }
        }
    }
    let summary = format!("{property:?}, seed {seed}, {cases} cases: {accepted} both accept, {rejected} both reject, {oracle_only} allowed only by the oracle, {mismatches} mismatches, {oracle_errors} oracle errors");
    eprintln!("{summary}");
    // The prototype's `Eq Type` has no case for nested `forall`, so it can crash before a verdict.
    // Those inputs say nothing about mutual and are reported without failing the run.
    if let Some((t, v)) = smallest_error {
        let (small, v) = shrink(bin, t, v);
        eprintln!(
            "skipped oracle errors (smallest input, shrunk)\n{}",
            v.report(&small)
        );
    }
    if mismatches > 0 {
        let reports = examples
            .into_values()
            .take(10)
            .collect::<Vec<_>>()
            .join("\n\n");
        panic!("{summary}\n\n{reports}");
    }
    if cases >= CASES {
        assert!(accepted > 0 && rejected > 0, "{summary}");
    }
}
