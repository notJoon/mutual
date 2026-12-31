# 소유권과 이동

## `y = x` 다음에도 `x`를 쓸 수 있을까?

아래 코드는 `7`을 두 번 출력합니다.

```mutual
fn main() {
  x = 7u8
  y = x
  print(x)
  print(y)
}
```

`y = x`에서 정수 `7`이 복사되므로 `x`와 `y`에는 각각 `7`이 들어 있습니다. 정수처럼 값을 건넬 때 복사되는 타입을 `Copy`라고 합니다.

이번에는 같은 정수를 상자에 담아 건넵니다.[^1]

```mutual
fn main() {
  x = box(7u8)
  y = x
  z = y
  print(z)
}
```

이번에 `y = x`로 건네는 값은 상자입니다. 상자는 복사되지 않으므로 소유권이 `x`에서 `y`로 이동합니다. 이제 `y`로 상자 안의 값을 읽을 수 있고, `x`로 읽으면 오류가 납니다.

`z = y`는 같은 상자를 한 번 더 옮깁니다. 마지막 줄에서는 `z`가 상자를 가지고 있으므로 `print(z)`는 `7`을 출력합니다.

## 함수로 상자를 건네고 돌려받기

내장 함수 `print(x)`로 상자 안의 값을 출력한 뒤에도 `x`는 그대로 쓸 수 있습니다. 아래 코드는 같은 출력문을 `show`라는 함수에 넣고, `main`에서 상자를 `show`에 건넵니다.

```mutual
fn show(value: Box<u8>) {
  print(value)
}

fn main() {
  x = box(7u8)
  show(x)
  print(x)
}
```

마지막 줄의 `print(x)`에서 소유권 오류가 납니다. 컴파일러는 상자가 어디에서 이동했는지도 함께 알려 줍니다.

```text
error[Ownership]: use of moved value `x`
  print(x)
        ^
note: value moved here
  show(x)
       ^
help: move this use before the move
```

`show(x)`를 호출할 때 상자는 `x`에서 매개변수 `value`로 이동합니다. 따라서 `show` 안에서는 `print(value)`로 값을 읽을 수 있습니다. 함수가 끝나도 상자가 저절로 `x`에 돌아오지는 않습니다.

호출한 쪽에서 상자를 계속 쓰려면 `show`가 상자를 반환하면 됩니다.

```mutual
fn show(value: Box<u8>) -> Box<u8> {
  print(value)
  value
}

fn main() {
  x = box(7u8)
  saved = show(x)
  print(saved)
}
```

`show`는 먼저 상자 안의 `7`을 출력합니다. 함수 본문의 마지막 식은 `value`이므로 `show`는 그 상자를 반환합니다. `main`은 돌려받은 상자를 `saved`에 담고 `print(saved)`로 `7`을 한 번 더 출력합니다.

## 튜플의 필드 이동

상자 두 개가 든 튜플 `t`에서 첫 번째 상자(`t.0`)만 `saved`로 옮겨 봅시다. 두 번째 상자(`t.1`)는 튜플에 그대로 남습니다.

```mutual
fn main() {
  mut t = (box(true), box(false))
  saved = t.0
  print(t.1)
  t.0 := saved
  print(t)
}
```

`saved = t.0`을 실행해도 두 번째 상자는 `t.1`에 그대로 있습니다. 그래서 다음 줄의 `print(t.1)`은 `false`를 출력합니다. 이 줄을 `print(t)`로 바꾸면 소유권 오류가 납니다. 튜플 전체를 읽으려면 첫 번째 상자도 있어야 하는데, 그 상자는 지금 `saved`에 있기 때문입니다.

`t`를 `mut`로 선언했으므로 `t.0 := saved`로 첫 번째 상자를 제자리에 돌려놓을 수 있습니다. 이제 튜플 전체를 읽을 수 있고, 마지막 `print(t)`는 `(true, false)`를 출력합니다.

이처럼 소유권 검사기는 값을 읽을 수 있는지 판단할 때 튜플 전체와 각 필드를 구별합니다. `t`, `t.0`, `t.1`처럼 값을 읽거나 저장할 수 있는 자리를 **장소**라고 합니다.

## 선형 값의 이동과 소비

트랜잭션을 열고 처리를 빠뜨리면 컴파일러가 알려 주도록 `Tx`를 `linear struct`로 선언할 수 있습니다. 이렇게 만든 **선형 값**은 정상적으로 끝나는 모든 실행 경로에서 정확히 한 번 소비해야 합니다.

값을 실수로 버리는 일을 막는다는 점에서 Rust의 `#[must_use]`와 비슷합니다[^2]. Rust는 표시된 값을 쓰지 않으면 기본적으로 경고하지만, `let _ = …`로 명시적으로 버리면 이 경고가 나지 않습니다. mutual의 선형 값은 `_`로 버리거나 소비하지 않은 채 함수가 끝나면 소유권 오류가 납니다.


```mutual
linear struct Tx { id: u32 }

fn rollback(t: Tx) {
  Tx { id } = t
  print(id)
}

fn main() {
  t = Tx { id: 7 }
  print(t)
  rollback(t)
}
```

`main`의 `print(t)`는 `Tx { id: 7 }`을 출력합니다. 이때는 값을 읽기만 하므로 `t`는 그대로 남습니다. 다음 줄에서 `rollback(t)`를 호출하면 트랜잭션과 함께 그 값을 소비할 책임도 `rollback`으로 넘어갑니다.

`rollback`은 `Tx { id } = t`에서 트랜잭션 전체를 분해합니다. 이 줄에서 `Tx` 값은 소비되고 정수 필드 `id`만 남습니다. 이어서 `print(id)`가 `7`을 출력합니다.

`rollback(t)` 호출을 빼면 `main`이 끝날 때까지 트랜잭션이 남아 소유권 오류가 납니다. 다른 변수로 옮기거나 튜플이나 상자에 담아 두어도, 그 트랜잭션은 여전히 한 번 소비해야 합니다.

## 배열을 나누거나 순회하기

배열 길이를 알고 각 원소에 이름을 붙이고 싶으면 `[x, y] = a`처럼 씁니다. 하나씩 처리하려면 `for`를 씁니다.

```mutual
fn main() {
  mut a = [2u8, 5]
  for x in &mut a { *x := *x + 1 }
  [x, y] = a
  print(x + y)
  for i in 0..len(a) { print(a[i]) }
}
```

첫 반복은 배열을 한 번 빌려 각 원소를 고칩니다. 반복이 끝나면 `a`를 다시 쓸 수 있습니다. 정수 배열은 복사되므로 구조 분해 뒤에도 두 번째 반복이 원래 배열을 읽습니다. 출력은 차례로 `9`, `3`, `6`입니다.

`for x in a`에 상자 배열을 건네면 배열이 이동하고 각 상자가 차례로 `x`에 들어옵니다. 중간에 멈추면 남은 상자는 해제됩니다. 원소가 선형이면 매번 `x`를 소비해야 하며 미처 소비하지 않은 원소가 남을 수 있으면 `break`나 `return`으로 빠져나갈 수 없습니다. 길이가 1인 배열에서는 유일한 원소를 소비한 뒤 빠져나갈 수 있습니다. 원소를 읽기만 하려면 `for x in &a`로 빌릴 수 있습니다.

## REPL에서 뷰를 보관하기

`r = &mut n`을 제출한 뒤 `print(n)`을 제출하면 값을 출력하고 `r`을 무효화합니다. 공유 뷰는 소유자를 읽어도 유지되지만 쓰거나 이동하면 무효화되며, 실패한 제출은 뷰 상태를 바꾸지 않습니다.

타입별 복사 조건과 이동 규칙은 [소유권 규칙 참조](ownership-reference.md)에서 확인할 수 있습니다.





[^1]: `box`는 값 하나를 담는 상자를 만듭니다. `box(7u8)`처럼 `u8` 값을 담은 상자의 타입은 `Box<u8>`입니다.
[^2]: https://doc.rust-lang.org/reference/attributes/diagnostics.html#the-must_use-attribute