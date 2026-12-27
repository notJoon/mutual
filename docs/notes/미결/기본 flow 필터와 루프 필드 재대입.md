---
tags: [mutual, 미결]
status: 미결
---

- 뷰 종류에 대한 `&mut` 둘을 받는 `pub fn`은 두 인자를 모두 오염시킨다. 타입 지향 필터는 증명이 없어 미뤘다.
- 루프 안 `h.r := &mut x` 재대입은 거부된다. rustc NLL도 거부하므로 급하지 않다.

출처: `docs/design-analysis/borrow-origin.md` Q2, `docs/design-analysis/feature-composition.md` §8·§9
