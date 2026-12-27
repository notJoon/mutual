-- pair: EG
-- expect: 42
enum Either<t> { Left(t), Right(t) }
fn get<t>(e: Either<t>) -> t = match e {
    Left(x) -> x
    Right(y) -> y
}
fn flip<t>(e: Either<t>) -> Either<t> = match e {
    Left(x) -> Right(x)
    Right(y) -> Left(y)
}
fn main() -> u32 {
    a = get(flip(Left(40)))
    b = get(flip(Right(2)))
    a + b
}
