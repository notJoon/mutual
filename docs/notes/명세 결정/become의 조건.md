---
tags: [mutual, 명세-결정]
status: 결정
---

- 대상은 정적 함수와 `fn` 포인터만. 클로저 값은 불가.
- 순서: 인자 평가 → 현재 프레임의 스코프 끝 의무(drop, 선형 검사) → 호출.
- 인자가 지역이나 임시값을 빌릴 수 없다.
- 구현: [[become의 꼬리 호출 구현]].

출처: `docs/design-analysis/borrow-origin.md` Q6, `docs/grammar.md` 규칙 40
