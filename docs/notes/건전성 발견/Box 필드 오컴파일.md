---
tags: [mutual, 건전성-발견]
status: 수정됨
---

- `Box`를 통한 `b.f`가 항상 0번 필드로 컴파일됐다.
- 검사기와 오라클이 같은 NIR을 읽어 둘 다 못 봤고 실행 값 불일치로 발견했다 → [[oracle과 그 한계]].

출처: `docs/design-analysis/feature-composition.md`, 커밋 `b4017f1`
