//! Generates random Mutual programs that stress evaluation order, scoping, control flow,
//! closures and runtime errors. Most are well-typed; the rest are skipped by the caller.

/// A small deterministic generator, so every failure reproduces from its seed.
pub struct Rng(u64);

impl Rng {
    pub fn new(seed: u64) -> Self {
        Self(seed)
    }

    // SplitMix64.
    fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9e37_79b9_7f4a_7c15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
        z ^ (z >> 31)
    }

    fn unit(&mut self) -> f64 {
        (self.next() >> 11) as f64 / (1u64 << 53) as f64
    }

    fn chance(&mut self, p: f64) -> bool {
        self.unit() < p
    }

    fn range(&mut self, lo: i64, hi: i64) -> i64 {
        lo + (self.next() % (hi - lo + 1) as u64) as i64
    }

    fn pick<'a, T>(&mut self, items: &'a [T]) -> &'a T {
        &items[(self.next() % items.len() as u64) as usize]
    }
}

const INT_OPS: &[&str] = &[
    "+", "-", "*", "/", "%", "+%", "-%", "*%", "+|", "-|", "&", "|", "^", "<<", ">>",
];
const CMP_OPS: &[&str] = &["<", "<=", ">", ">=", "==", "!="];

#[derive(Clone, Copy, PartialEq)]
enum Kind {
    Int,
    Bool,
    /// An `i32 -> i32` closure.
    Unary,
    /// A `() -> i32` closure.
    Thunk,
}

#[derive(Clone)]
struct Var {
    name: String,
    kind: Kind,
    /// Whether generated assignments may target it; loop counters are excluded.
    assignable: bool,
    init: bool,
}

fn var(name: &str, kind: Kind, assignable: bool, init: bool) -> Var {
    Var {
        name: name.to_owned(),
        kind,
        assignable,
        init,
    }
}

pub struct Gen {
    rng: Rng,
    next: usize,
    helpers: Vec<String>,
}

impl Gen {
    pub fn new(seed: u64) -> Self {
        Self {
            rng: Rng::new(seed),
            next: 0,
            helpers: Vec::new(),
        }
    }

    fn fresh(&mut self, prefix: &str) -> String {
        self.next += 1;
        format!("{prefix}{}", self.next)
    }

    fn literal(&mut self) -> String {
        if self.rng.chance(0.1) {
            return (*self
                .rng
                .pick(&["2147483647i32", "-2147483648i32", "65536i32"]))
            .to_owned();
        }
        format!("{}i32", self.rng.range(-5, 40))
    }

    fn int(&mut self, scope: &[Var], depth: u32, in_loop: bool) -> String {
        let r = self.rng.unit();
        // Occasionally read a declared local before it is assigned.
        let ints: Vec<&Var> = scope
            .iter()
            .filter(|v| v.kind == Kind::Int && (v.init || self.rng.chance(0.08)))
            .collect();
        if depth == 0 || r < 0.25 {
            if !ints.is_empty() && self.rng.chance(0.7) {
                return self.rng.pick(&ints).name.clone();
            }
            return self.literal();
        }
        let d = depth - 1;
        if r < 0.55 {
            let op = *self.rng.pick(INT_OPS);
            return format!(
                "({} {op} {})",
                self.int(scope, d, in_loop),
                self.int(scope, d, in_loop)
            );
        }
        if r < 0.62 {
            return format!("-({})", self.int(scope, d, in_loop));
        }
        if r < 0.66 {
            // Read the same local twice, possibly before it is assigned: only the offset tells
            // which read an error came from.
            let all: Vec<&Var> = scope.iter().filter(|v| v.kind == Kind::Int).collect();
            if !all.is_empty() {
                let name = self.rng.pick(&all).name.clone();
                let op = *self.rng.pick(INT_OPS);
                return format!("({name} {op} {name})");
            }
        }
        if r < 0.70 && !self.helpers.is_empty() {
            let helper = self.rng.pick(&self.helpers).clone();
            return format!(
                "{helper}({}, {})",
                self.int(scope, d, in_loop),
                self.int(scope, d, in_loop)
            );
        }
        if r < 0.76 {
            let unary: Vec<&Var> = scope.iter().filter(|v| v.kind == Kind::Unary).collect();
            if !unary.is_empty() {
                let name = self.rng.pick(&unary).name.clone();
                return format!("{name}({})", self.int(scope, d, in_loop));
            }
            let thunks: Vec<&Var> = scope.iter().filter(|v| v.kind == Kind::Thunk).collect();
            if !thunks.is_empty() {
                return format!("{}()", self.rng.pick(&thunks).name);
            }
        }
        if r < 0.82 {
            return format!(
                "if {} {{ {} }} else {{ {} }}",
                self.boolean(scope, d, in_loop),
                self.int(scope, d, in_loop),
                self.int(scope, d, in_loop)
            );
        }
        if r < 0.88 {
            let mut inner = scope.to_vec();
            let mut parts = self.stmts(&mut inner, d, in_loop, 2, false);
            parts.push(self.int(&inner, d, in_loop));
            return format!("{{ {} }}", parts.join("; "));
        }
        if r < 0.91 {
            return format!("rec({} % 30i32)", self.int(scope, d, in_loop));
        }
        if r < 0.93 && in_loop {
            return format!(
                "({} + {{ if {} {{ break }}; 1i32 }})",
                self.int(scope, d, in_loop),
                self.boolean(scope, d, in_loop)
            );
        }
        format!("({} : i32)", self.int(scope, d, in_loop))
    }

    fn boolean(&mut self, scope: &[Var], depth: u32, in_loop: bool) -> String {
        let r = self.rng.unit();
        let bools: Vec<&Var> = scope.iter().filter(|v| v.kind == Kind::Bool).collect();
        if depth == 0 || r < 0.15 {
            if !bools.is_empty() && self.rng.chance(0.5) {
                return self.rng.pick(&bools).name.clone();
            }
            return (*self.rng.pick(&["true", "false"])).to_owned();
        }
        let d = depth - 1;
        if r < 0.6 {
            let op = *self.rng.pick(CMP_OPS);
            return format!(
                "({} {op} {})",
                self.int(scope, d, in_loop),
                self.int(scope, d, in_loop)
            );
        }
        if r < 0.75 {
            let op = *self.rng.pick(&["&&", "||"]);
            return format!(
                "({} {op} {})",
                self.boolean(scope, d, in_loop),
                self.boolean(scope, d, in_loop)
            );
        }
        if r < 0.85 {
            return format!("!{}", self.boolean(scope, d, in_loop));
        }
        format!(
            "({} == {})",
            self.boolean(scope, d, in_loop),
            self.boolean(scope, d, in_loop)
        )
    }

    fn stmts(
        &mut self,
        scope: &mut Vec<Var>,
        depth: u32,
        in_loop: bool,
        max: i64,
        returns: bool,
    ) -> Vec<String> {
        (0..self.rng.range(1, max))
            .map(|_| self.stmt(scope, depth, in_loop, returns))
            .collect()
    }

    fn block(&mut self, scope: &[Var], depth: u32, in_loop: bool, returns: bool) -> String {
        let mut inner = scope.to_vec();
        format!(
            "{{ {} }}",
            self.stmts(&mut inner, depth, in_loop, 4, returns)
                .join("; ")
        )
    }

    /// Emits a bounded loop whose counter the body cannot reassign.
    fn bounded_loop(
        &mut self,
        scope: &mut Vec<Var>,
        depth: u32,
        in_loop: bool,
        returns: bool,
    ) -> String {
        let counter = self.fresh("c");
        scope.push(var(&counter, Kind::Int, false, true));
        let mut inner = scope.clone();
        let body = self
            .stmts(&mut inner, depth - 1, true, 4, returns)
            .join("; ");
        let limit = self.rng.range(0, 6);
        if self.rng.chance(0.65) {
            let extra = self.boolean(scope, 1, in_loop);
            format!(
                "mut {counter} = 0i32; while {counter} < {limit}i32 && {extra} {{ \
                 {counter} := {counter} + 1i32; {body} }}"
            )
        } else {
            format!(
                "mut {counter} = 0i32; loop {{ {counter} := {counter} + 1i32; \
                 if {counter} > {limit}i32 {{ break }}; {body} }}"
            )
        }
    }

    fn stmt(&mut self, scope: &mut Vec<Var>, depth: u32, in_loop: bool, returns: bool) -> String {
        let r = self.rng.unit();
        let assignable: Vec<usize> = (0..scope.len())
            .filter(|&i| scope[i].kind == Kind::Int && scope[i].assignable)
            .collect();
        if r < 0.18 {
            let name = self.fresh("v");
            let mutable = self.rng.chance(0.6);
            let value = self.int(scope, depth, in_loop);
            scope.push(var(&name, Kind::Int, mutable, true));
            return format!("{}{name} = {value}", if mutable { "mut " } else { "" });
        }
        if r < 0.22 {
            let name = self.fresh("u");
            scope.push(var(&name, Kind::Int, true, false));
            return format!("mut {name}: i32");
        }
        if r < 0.27 {
            let name = self.fresh("b");
            let value = self.boolean(scope, depth, in_loop);
            scope.push(var(&name, Kind::Bool, false, true));
            return format!("{name} = {value}");
        }
        if r < 0.42 && !assignable.is_empty() {
            let i = *self.rng.pick(&assignable);
            let value = self.int(scope, depth, in_loop);
            scope[i].init = true;
            return format!("{} := {value}", scope[i].name);
        }
        if r < 0.55 {
            let value = if self.rng.chance(0.8) {
                self.int(scope, depth, in_loop)
            } else {
                self.boolean(scope, depth, in_loop)
            };
            return format!("print({value})");
        }
        if r < 0.67 && depth > 0 {
            return self.bounded_loop(scope, depth, in_loop, returns);
        }
        if r < 0.75 && depth > 0 {
            let cond = self.boolean(scope, depth - 1, in_loop);
            let then = self.block(scope, depth - 1, in_loop, returns);
            if self.rng.chance(0.5) {
                return format!("if {cond} {then}");
            }
            let otherwise = self.block(scope, depth - 1, in_loop, returns);
            return format!("if {cond} {then} else {otherwise}");
        }
        if r < 0.79 && in_loop {
            let cond = self.boolean(scope, 1, in_loop);
            let control = *self.rng.pick(&["break", "continue"]);
            return format!("if {cond} {{ {control} }}");
        }
        if r < 0.82 && returns {
            let cond = self.boolean(scope, 1, in_loop);
            return format!("if {cond} {{ return {} }}", self.int(scope, 1, in_loop));
        }
        if r < 0.88 {
            let name = self.fresh("f");
            let mut inner = scope.clone();
            inner.push(var("p", Kind::Int, false, true));
            let body = self.int(&inner, depth.saturating_sub(1), false);
            scope.push(var(&name, Kind::Unary, false, true));
            return format!("{name} = (p -> {body})");
        }
        if r < 0.91 {
            let name = self.fresh("g");
            let body = self.int(scope, depth.saturating_sub(1), false);
            scope.push(var(&name, Kind::Thunk, false, true));
            return format!("{name} = () -> {body}");
        }
        if r < 0.94 {
            return self.int(scope, depth, in_loop);
        }
        if r < 0.96 {
            let n = if self.rng.chance(0.001) {
                mutual::eval::MAX_CALL_DEPTH
            } else {
                5
            };
            return format!("print(rec({n}i32))");
        }
        format!("print({})", self.int(scope, depth, in_loop))
    }

    pub fn program(&mut self) -> String {
        let mut parts = vec![
            "fn rec(n: i32) -> i32 { if n <= 0i32 { 0i32 } else { 1i32 +% rec(n - 1i32) } }"
                .to_owned(),
        ];
        self.helpers.clear();
        for _ in 0..self.rng.range(0, 3) {
            let name = self.fresh("h");
            let mut scope = vec![
                var("a", Kind::Int, false, true),
                var("b", Kind::Int, false, true),
            ];
            let mut body = self.stmts(&mut scope, 2, false, 4, true);
            body.push(self.int(&scope, 2, false));
            parts.push(format!(
                "fn {name}(a, b: i32) -> i32 {{\n    {}\n}}",
                body.join("\n    ")
            ));
            self.helpers.push(name);
        }
        let mut scope = Vec::new();
        let mut body = self.stmts(&mut scope, 3, false, 10, false);
        if self.rng.chance(0.5) {
            parts.push(format!("fn main() {{\n    {}\n}}", body.join("\n    ")));
        } else {
            body.push(self.int(&scope, 2, false));
            parts.push(format!(
                "fn main() -> i32 {{\n    {}\n}}",
                body.join("\n    ")
            ));
        }
        parts.join("\n") + "\n"
    }
}
