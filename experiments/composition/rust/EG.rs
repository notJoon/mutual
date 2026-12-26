enum Either<T> {
    Left(T),
    Right(T),
}
fn get<T>(e: Either<T>) -> T {
    match e {
        Either::Left(x) => x,
        Either::Right(y) => y,
    }
}
fn flip<T>(e: Either<T>) -> Either<T> {
    match e {
        Either::Left(x) => Either::Right(x),
        Either::Right(y) => Either::Left(y),
    }
}
fn run() -> u32 {
    let a = get(flip(Either::Left(40)));
    let b = get(flip(Either::Right(2)));
    a + b
}

fn main() {
    println!("{}", run());
}
