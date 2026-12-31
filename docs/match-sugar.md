# `match` 가지에 문장 쓰기와 `if let`, `while let`

연결 리스트에서 노드 하나를 지울 때는 이웃 노드의 링크를 바꿉니다. 예전에는 링크 하나를 바꾸는 데도 `Nil -> { self.head := n.next }`처럼 중괄호를 써야 했습니다. 이제는 `->` 뒤에 대입문을 바로 쓸 수 있습니다.

패턴 하나에만 관심이 있을 때도 코드가 짧아집니다. 노드를 할당했을 때만 할 일이 있다면 `if let`으로 그 경우만 적습니다. 다음 노드가 있는 동안 리스트를 따라가려면 `while let`으로 반복 조건을 나타냅니다.

## `match` 가지에서 바로 대입하기

`remove`는 노드를 지울 때 앞뒤 링크를 이어 줍니다. 아래에서 첫 번째 `match`는 앞 노드가 있는지 살펴봅니다. 앞 노드가 있으면 그 노드의 `next`를 바꾸고, 없으면 리스트의 `head`를 바꿉니다. 두 번째 `match`는 뒤 노드의 `prev`나 리스트의 `tail`을 같은 방식으로 갱신합니다.

```mutual
match n.prev {
  Nil -> self.head := n.next
  At(p) -> self.nodes[p].next := n.next
}
match n.next {
  Nil -> self.tail := n.prev
  At(q) -> self.nodes[q].prev := n.prev
}
```

위 예시처럼 `->` 뒤에 대입문을 바로 쓰면 중괄호로 감쌌을 때와 마찬가지로 그 가지의 값은 `()`입니다.

`break`, `continue`, `return`, `return 식`도 바로 쓸 수 있습니다. 이 문장들은 제어를 옮기므로 해당 가지에서 `match`의 값을 만들지 않습니다. 예를 들어 `match ok { true -> return 7, false -> 9 }`에서 `ok`가 참이면 함수가 즉시 `7`을 반환하고, 거짓이면 `match`의 값이 `9`가 됩니다.

가지 안에서 `x = e`나 `mut x = e`로 이름을 만들 때는 중괄호가 필요합니다. 그 이름은 같은 블록 안에서만 쓸 수 있습니다.

## `if let`으로 필요한 경우만 처리하기

`push_back`은 새 노드를 할당하면 그 노드를 리스트 끝에 붙입니다. `self.alloc(v)`가 `At(i)`를 돌려주면 블록 안에서 새 노드의 인덱스 `i`를 쓸 수 있습니다. 할당에 실패해 `Nil`이 나오면 블록을 건너뜁니다. 예전에 쓰던 빈 가지 `Nil -> ()`는 생략할 수 있습니다.

```mutual
if let At(i) = self.alloc(v) {
  match self.tail {
    Nil -> self.head := At(i)
    At(t) -> {
      self.nodes[t].next := At(i)
      self.nodes[i].prev := At(t)
    }
  }
  self.tail := At(i)
}
```

패턴이 맞지 않을 때도 할 일이 있다면 `else`를 붙입니다. `if let P = e A else B`는 `match e { P -> A, _ -> B }`와 같습니다. 다른 조건을 더 검사하려면 `else if`나 `else if let`을 이어 쓸 수 있습니다.

위 예시처럼 `else`를 생략하면 나머지 경우는 `_ -> ()`로 처리합니다. 이때는 패턴이 맞을 때 실행하는 블록의 값도 `()`여야 합니다.

## `while let`으로 리스트 끝까지 순회하기

`print_forward`는 리스트의 첫 노드부터 차례로 값을 출력합니다. 예전에는 `loop` 안에서 `cur`를 검사하고 `Nil -> { break }`로 빠져나왔습니다. `while let`을 쓰면 언제 반복을 이어 갈지 첫 줄에서 알 수 있습니다.

```mutual
mut cur = self.head
while let At(i) = cur {
  print(self.nodes[i].val)
  cur := self.nodes[i].next
}
```

`while let`은 반복할 때마다 대상 식을 다시 평가합니다. 여기서는 갱신된 `cur`가 `At(i)`이면 다음 노드를 출력하고, `Nil`이면 순회를 마칩니다. 이를 `match`로 풀어 쓰면 `while let P = e B`는 `loop { match e { P -> B, _ -> break } }`와 같습니다.

## 두 구문에 공통인 규칙

### 소유권과 이름의 범위

`if let`과 `while let`은 `match`의 소유권 규칙을 따릅니다. 대상이 변수나 필드 같은 장소라면 그 자리에서 값을 읽습니다. 복사할 수 없는 값은 패턴이 맞을 때만 새 이름으로 이동합니다. 패턴에서 만든 이름은 `if let`의 첫 번째 블록이나 `while let`의 본문 안에서만 쓸 수 있습니다.

두 구문이 만들어 주는 `_` 가지에도 직접 쓴 `_`와 같은 규칙이 적용됩니다. 선형 임시값은 이 가지에서 버릴 수 없으므로 패턴 조건의 대상으로 쓸 수 없습니다. 이때는 `match`로 나머지 경우까지 직접 처리합니다.

### 패턴 조건을 쓰는 법

`let`은 변수 이름으로도 쓸 수 있습니다. `if`나 `while` 바로 뒤에 `let`이 오고 패턴과 `=`가 이어질 때만 패턴 조건이 됩니다. 예를 들어 `if let == x`는 변수 `let`의 값과 `x`를 비교합니다.

패턴 조건의 대상 식에는 `&&`나 `||`를 직접 쓸 수 없습니다. 패턴이 맞은 뒤 조건을 더 확인하려면 블록 안에 `if`를 씁니다. 항상 맞는 패턴도 쓸 수 있으며, 이 경우 컴파일러는 경고를 내지 않습니다.
