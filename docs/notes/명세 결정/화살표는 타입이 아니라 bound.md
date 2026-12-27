---
tags: [mutual, 명세-결정]
status: 결정
---

- `a -> b`는 bound, `dyn`, `fn` 아래에서만 쓴다. 타입 자리의 맨 화살표는 오류.
- 클로저 반환은 `Box<dyn …>`. `-> impl`은 v0.2 ([[불투명 반환 타입]]).
- 이유: 람다의 `Discard`/`Escape` 속성이 지워지면 안 된다 → [[클로저 속성 지우기와 본문 미검사]].

출처: `docs/design-analysis/type-system.md` Q1, `docs/grammar.md` 규칙 32~39, 커밋 `fda06a1`
