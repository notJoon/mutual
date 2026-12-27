---
tags: [mutual, 로드맵-v0.2]
status: 연기
---

- `pinned`: rvalue 없음, 필드별 제자리 생성, `Move`/`?Move`.
- `Share`/`Send`는 내장 표로 시작한다.
- `Mmio = Box<t, Device>`로 두면 장치 전용 예외 규칙이 사라진다.
- 관련: [[IrqLock 재진입]].

출처: `docs/design-analysis/ownership-init.md` Q5·Q7, `docs/mutual 언어 설계 v0.1 (export).md` "전역 상태와 동기화"
