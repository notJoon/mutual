mod parse;
use std::collections::HashMap;
use Ty::*;

#[derive(Debug, PartialEq, Eq)]
pub enum Error {
    Mismatch,
    OccursCheck,
    SkolemEscape,
    UnboundVariable,
    Parse,
    NestingLimit,
}

#[derive(Clone, PartialEq, Eq)]
enum Ty {
    Int,
    Bool,
    Meta(usize),
    Rigid(usize),
    Arr(Box<Ty>, Box<Ty>),
    All(Vec<usize>, Box<Ty>),
}

enum Expr {
    Var(String),
    Lit(Ty),
    App(Box<Expr>, Box<Expr>),
    Lam(String, Option<Ty>, Box<Expr>),
    Let(String, Box<Expr>, Box<Expr>),
    Ann(Box<Expr>, Ty),
}

fn arrow(a: Ty, b: Ty) -> Ty {
    Arr(a.into(), b.into())
}

impl Ty {
    fn map(&self, f: &mut impl FnMut(&Ty) -> Option<Ty>) -> Ty {
        if let Some(t) = f(self) {
            return t;
        }
        match self {
            Arr(a, b) => arrow(a.map(f), b.map(f)),
            All(ids, b) => All(ids.clone(), b.map(f).into()),
            t => t.clone(),
        }
    }

    fn any(&self, p: &mut impl FnMut(&Ty) -> bool) -> bool {
        p(self)
            || match self {
                Arr(a, b) => a.any(p) || b.any(p),
                All(_, b) => b.any(p),
                _ => false,
            }
    }
}

struct Infer {
    next: usize,
    solutions: HashMap<usize, Ty>,
    env: Vec<(String, Ty)>,
}

impl Infer {
    fn fresh(&mut self) -> usize {
        let id = self.next;
        self.next += 1;
        id
    }

    fn meta(&mut self) -> Ty {
        Meta(self.fresh())
    }

    fn zonk(&self, t: &Ty) -> Ty {
        t.map(&mut |v| {
            if let Meta(id) = v {
                self.solutions.get(id).map(|s| self.zonk(s))
            } else {
                None
            }
        })
    }

    fn infer_sigma(&mut self, expr: &Expr) -> Result<Ty, Error> {
        let inferred = self.infer(expr)?;
        let env: Vec<_> = self.env.iter().map(|(_, t)| self.zonk(t)).collect();
        let mut ids = Vec::new();
        let body = self.zonk(&inferred).map(&mut |v| match v {
            Meta(id) if !env.iter().any(|t| t.any(&mut |node| node == v)) => {
                if !ids.contains(id) {
                    ids.push(*id);
                }
                Some(Rigid(*id))
            }
            _ => None,
        });

        if ids.is_empty() {
            return Ok(body);
        }
        Ok(All(ids, body.into()))
    }

    fn open(&mut self, mut t: Ty, mut skolems: Option<&mut Vec<usize>>) -> Ty {
        while let All(ids, b) = t {
            let replacements: HashMap<_, _> = ids
                .into_iter()
                .map(|i| {
                    let n = self.fresh();
                    let v = if let Some(s) = &mut skolems {
                        s.push(n);
                        Rigid(n)
                    } else {
                        Meta(n)
                    };
                    (i, v)
                })
                .collect();
            t = b.map(&mut |x| {
                if let Rigid(i) = x {
                    replacements.get(i).cloned()
                } else {
                    None
                }
            });
        }
        t
    }

    // pr moves only result-side quantifiers past arrows. Fresh IDs prevent capture.
    fn deep(&mut self, t: Ty, sk: &mut Vec<usize>) -> Ty {
        match self.open(t, Some(sk)) {
            Arr(a, b) => arrow(*a, self.deep(*b, sk)),
            t => t,
        }
    }

    // Both arguments are free of forall after zonking.
    fn unify(&mut self, a: &Ty, b: &Ty) -> Result<(), Error> {
        let (a, b) = (self.zonk(a), self.zonk(b));
        if a == b {
            return Ok(());
        }

        match (a, b) {
            (Meta(i), t) | (t, Meta(i)) => {
                if t.any(&mut |x| *x == Meta(i)) {
                    return Err(Error::OccursCheck);
                }
                self.solutions.insert(i, t);
                Ok(())
            }
            (Arr(a, b), Arr(c, d)) => {
                self.unify(&a, &c)?;
                self.unify(&b, &d)
            }
            _ => Err(Error::Mismatch),
        }
    }

    fn parts(&mut self, t: Ty) -> Result<(Ty, Ty), Error> {
        if let Arr(a, b) = t {
            return Ok((*a, *b));
        }
        let (a, b) = (self.meta(), self.meta());
        self.unify(&t, &arrow(a.clone(), b.clone()))?;
        Ok((a, b))
    }

    fn escape(&self, sk: &[usize], roots: &[&Ty]) -> Result<(), Error> {
        if sk.is_empty() {
            return Ok(());
        }
        if self
            .env
            .iter()
            .map(|(_, t)| t)
            .chain(roots.iter().copied())
            .any(|t| {
                self.zonk(t)
                    .any(&mut |x| matches!(x,Rigid(i) if sk.contains(i)))
            })
        {
            return Err(Error::SkolemEscape);
        }

        Ok(())
    }
    fn sub(&mut self, a: &Ty, b: &Ty) -> Result<(), Error> {
        let mut sk = Vec::new();
        let target = self.deep(self.zonk(b), &mut sk);
        let source = self.open(self.zonk(a), None);
        let mut is_forall = |t: &Ty| matches!(t, All(..));
        if source.any(&mut is_forall) || target.any(&mut is_forall) {
            let (a1, r1) = self.parts(source)?;
            let (a2, r2) = self.parts(target)?;
            self.sub(&a2, &a1)?;
            self.sub(&r1, &r2)?;
        } else {
            self.unify(&source, &target)?;
        }
        self.escape(&sk, &[a, b])
    }

    fn check(&mut self, e: &Expr, t: &Ty) -> Result<(), Error> {
        let mut sk = Vec::new();
        let target = self.deep(self.zonk(t), &mut sk);
        match e {
            Expr::Lam(n, ann, body) => {
                let (arg, res) = self.parts(target)?;
                // Peyton Jones et al., Appendix A.1 (ALam): the domain is contravariant.
                if let Some(a) = ann {
                    self.sub(&arg, a)?
                }
                self.with_binding(n, ann.clone().unwrap_or(arg), |cx| cx.check(body, &res))?;
            }
            Expr::Let(n, r, b) => {
                let scheme = self.infer_sigma(r)?;
                self.with_binding(n, scheme, |cx| cx.check(b, &target))?;
            }
            _ => {
                let src = self.infer(e)?;
                self.sub(&src, &target)?
            }
        }
        self.escape(&sk, &[t])
    }

    fn with_binding<T>(&mut self, name: &str, ty: Ty, body: impl FnOnce(&mut Self) -> T) -> T {
        self.env.push((name.into(), ty));
        let result = body(self);
        self.env.pop();
        result
    }

    fn infer(&mut self, e: &Expr) -> Result<Ty, Error> {
        let t = match e {
            Expr::Var(n) => self
                .env
                .iter()
                .rev()
                .find(|(k, _)| k == n)
                .ok_or(Error::UnboundVariable)?
                .1
                .clone(),
            Expr::Lit(t) => t.clone(),
            Expr::Ann(e, t) => {
                self.check(e, t)?;
                t.clone()
            }
            Expr::App(f, x) => {
                let t = self.infer(f)?;
                let (arg, res) = self.parts(t)?;
                self.check(x, &arg)?;
                res
            }
            Expr::Lam(n, a, b) => {
                let arg = a.clone().unwrap_or_else(|| self.meta());
                let res = self.with_binding(n, arg.clone(), |cx| cx.infer(b))?;
                arrow(arg, res)
            }
            Expr::Let(n, r, b) => {
                let scheme = self.infer_sigma(r)?;
                return self.with_binding(n, scheme, |cx| cx.infer(b));
            }
        };
        Ok(self.open(self.zonk(&t), None))
    }
}

fn render(t: &Ty, prec: u8, names: &mut HashMap<usize, String>) -> String {
    let (s, p) = match t {
        Int => ("Int".into(), 3),
        Bool => ("Bool".into(), 3),
        Meta(_) => unreachable!(),
        Rigid(i) => {
            let mut k = names.len();
            let mut name = String::new();
            loop {
                name.insert(0, (b'a' + (k % 26) as u8) as char);
                if k < 26 {
                    break;
                }
                k = k / 26 - 1
            }
            (names.entry(*i).or_insert(name).clone(), 3)
        }
        Arr(a, b) => (
            format!("{} -> {}", render(a, 2, names), render(b, 1, names)),
            1,
        ),
        All(ids, b) => {
            let body = render(b, 0, names);
            let mut order = Vec::new();
            b.any(&mut |x| {
                if let Rigid(i) = x {
                    if ids.contains(i) && !order.contains(i) {
                        order.push(*i)
                    }
                }
                false
            });
            for i in ids {
                if !order.contains(i) {
                    render(&Rigid(*i), 0, names);
                    order.push(*i)
                }
            }
            (
                format!(
                    "forall {}. {}",
                    order
                        .iter()
                        .map(|i| names[i].as_str())
                        .collect::<Vec<_>>()
                        .join(" "),
                    body
                ),
                0,
            )
        }
    };

    if p < prec {
        return format!("({s})");
    }
    s
}

/// Infers a closed expression. Expression and type syntax allow up to 64 nested
/// levels, counting the outer expression and each left-associated application. Exceeding this returns `Error::NestingLimit`.
pub fn infer_str(src: &str) -> Result<String, Error> {
    let (e, next) = parse::parse(src)?;
    let mut cx = Infer {
        next,
        solutions: HashMap::new(),
        env: Vec::new(),
    };
    let scheme = cx.infer_sigma(&e)?;
    Ok(render(&scheme, 0, &mut HashMap::new()))
}
