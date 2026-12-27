---
tags: [mutual, 구현]
status: 구현됨
---

- `musttail`은 서명이 같아야 해서 `become`에 관여하는 함수는 `tailcc`를 쓴다.
- 레지스터 6개를 넘는 인자는 모듈 전역 버퍼 `@mutual.spill`로 넘긴다. 단일 스레드 가정이라 v0.2 동시성에서 재설계가 필요하다.
- 클로저 값을 통한 간접 `become`은 미지원.

출처: 커밋 `2c65c04`, `1e5d4b9`, `cbf8f9b`
