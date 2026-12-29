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

그렇다면 같은 정수를 상자에 담아 건네면 무엇이 달라질까요?[^box]

[^box]: `box`는 값 하나를 담는 상자를 만듭니다. `box(7u8)`처럼 `u8` 값을 담은 상자의 타입은 `Box<u8>`입니다.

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

## 함수에 건넨 상자는 어디에 있을까?

내장 함수 `print(x)`는 `x`의 값을 읽어 출력합니다. 호출한 뒤에도 `x`는 그대로 쓸 수 있습니다. 그렇다면 출력 한 줄을 `show`라는 함수에 넣어도 `show(x)` 뒤에 `x`를 다시 쓸 수 있을까요?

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
error[Ownership]: use of a possibly moved value
  print(x)
        ^
note: value moved here
  show(x)
       ^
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

## 튜플에서 상자 하나만 옮기면?

이번에는 상자 두 개를 튜플 `t`에 담아 봅시다. 첫 번째 상자(`t.0`)를 `saved`로 옮긴 뒤에도 두 번째 상자(`t.1`)를 읽을 수 있을까요?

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

타입별 복사 조건과 이동 규칙은 [소유권 규칙 참조](ownership-reference.md)에서 확인할 수 있습니다.
