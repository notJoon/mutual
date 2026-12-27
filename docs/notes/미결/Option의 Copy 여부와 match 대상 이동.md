---
tags: [mutual, 미결]
status: 미결
---

- `Option<T>`는 `T`가 Copy여도 Copy가 아니다. 명세에 규칙이 없다.
- `match a { S(_) -> f(a) }`는 거부된다 (Rust는 허용).

출처: `examples/programs/README.md` "남은 것"
