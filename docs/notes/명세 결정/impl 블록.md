---
tags: [mutual, 명세-결정]
status: 결정
---

- `impl T { .. }`는 같은 파일에서 선언한 `struct`/`enum`에만 붙인다. 기본 타입과 alias에는 불가 (확장 트레이트나 newtype을 쓴다).
- 한 타입에 블록 여러 개 가능. `impl<t> T<t>`의 인자는 서로 다른 타입 변수만 된다 (특수화 금지).
- 항목은 모듈 값 이름공간이 아니라 `T.` 아래에 들어간다. `Stack.push`와 `Heap.push`가 공존한다.
- 블록 안에서 맨 이름 `push`는 항목을 가리키지 않는다. `Self.push`나 `self.push()`로 쓴다.
- `pub` 항목은 공개 경계이고, 표시 없는 항목은 본문에서 요약을 추론한다.
- 트레이트 구현도 같은 키워드를 쓴다 → [[트레이트 구현은 impl Trait for T]].
- 관련: [[self와 Self]], [[점 호출 규칙]], [[필드 가시성]].

출처: 커밋 `aae1814`. `implementation` 브랜치에 구현
