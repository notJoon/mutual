enum List {
    Nil,
    Cons(u32, Box<List>),
}
fn head(l: &List) -> u32 {
    match *l {
        List::Nil => 0,
        List::Cons(h, _) => h,
    }
}
fn run() -> u32 {
    let a = List::Cons(2, Box::new(List::Nil));
    let b = List::Cons(40, Box::new(a));
    match b {
        List::Nil => 0,
        List::Cons(h, t) => h + head(&t),
    }
}

fn main() {
    println!("{}", run());
}
