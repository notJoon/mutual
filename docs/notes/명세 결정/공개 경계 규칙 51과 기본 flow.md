---
tags: [mutual, 명세-결정]
status: 결정
---

- `pub fn`, 트레이트 메서드, `dyn`, `fn` 포인터, `extern fn`은 서명만 노출한다. 같은 파일 안 호출도 마찬가지다.
- `from`을 생략하면 모든 뷰 슬롯이 상한이다.
- 기본 `flow`에서 자기 흐름 `(b → *b)`는 빼고 본문에서 부재를 검증한다. 넣으면 뷰 타입 반복자의 `it.next()`가 전부 깨진다.
- `.mti` 잠금 파일은 없다.
- 관련: [[규칙 51과 점 호출 판정 불일치]], [[from 보일러플레이트]], [[필드 가시성]].

출처: `docs/design-analysis/borrow-origin.md` Q2, `docs/grammar.md` 규칙 51, 커밋 `65e426a`
