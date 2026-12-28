---
tags: [mutual, 명세-결정]
status: 결정
---

- `instance` 키워드를 없애고 트레이트 구현을 `impl Trait for T`로 쓴다. `instance`는 다시 일반 식별자다.
- `impl` 하나가 두 형태를 맡는다. 제네릭 뒤에 타입 하나를 읽고, 그 뒤에 `for`가 오면 앞의 것이 트레이트였다.
- `impl T { }`(고유 항목)와 `impl Trait for T { }`(트레이트 구현)의 규칙은 키워드가 아니라 트레이트 참조 유무로 갈린다.
- 트레이트 구현은 블록에만 `pub`을 붙일 수 있고, 고유 `impl T`는 항목마다 붙인다.
- 선언 164개와 테스트·문서를 옮겼다. 진단 문구는 "trait implementation".
- 관련: [[impl 블록]], [[트레이트 규칙]].

출처: 커밋 `b4e3026`, `docs/grammar.md` 규칙 41. `implementation` 브랜치에 구현
