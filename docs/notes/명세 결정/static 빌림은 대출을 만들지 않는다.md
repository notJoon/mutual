---
tags: [mutual, 명세-결정]
status: 결정
---

- `static`에 뿌리를 둔 공유 빌림은 출처가 비어 있어 어떤 `from`에서도 반환할 수 있다.
- static place는 이동 소스나 `&mut` 소스가 될 수 없고 타입은 `Discard`여야 한다 (규칙 49).
- v0.1의 static은 정수·불리언 리터럴만 받는다.

출처: `docs/design-analysis/borrow-origin.md` Q7, `docs/grammar.md` 규칙 49
