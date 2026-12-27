---
tags: [mutual, 명세-결정]
status: 결정
---

- 피연산자 읽기·이동·빌림 생성은 문장 전 지점, 대상 쓰기는 문장 후 지점의 Live와 대조한다.
- 같은 문장에서 만든 대출을 건너뛰던 `ignore_pt`는 루프 별칭 구멍의 원인이라 삭제했다.

출처: `docs/design-analysis/borrow-origin.md` Q5, 커밋 `081d22a`
