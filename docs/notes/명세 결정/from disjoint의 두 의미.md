---
tags: [mutual, 명세-결정]
status: 결정
---

- `from disjoint p`: 장소 분할. 자식 대출끼리 충돌하지 않고 부모와는 충돌한다 (`split_at_mut`).
- `from disjoint *p`: 내용 떼어내기. 호출자에게는 `from *p`와 같고 본문을 신뢰한다는 표시다 (`IterMut::next`).
- 인스턴스는 `from`을 좁힐 수만 있고 `disjoint`를 뗄 수 없다. 트레이트가 `disjoint`인 슬롯에서 `impl` 메서드도 마찬가지다.

**어디에 쓸 수 있나**

- 본문 없는 선언(트레이트 메서드 선언, `extern fn`): 신뢰 계약 선언이라 `unsafe` 없이 쓴다.
- 본문 있는 함수(`fn`, `pub fn`, 트레이트 기본 메서드, 계약을 적거나 생략해 물려받은 `impl Trait for T` 메서드): 다음 중 하나일 때만.
  - 본문에 `unsafe` 블록이 있다.
  - 추론 반환 출처에서 그 슬롯의 모든 반환 대출이 이미 하위 `disjoint` 호출에서 왔다 (`ret.disjoint == true`, 안전 위임 래퍼).
- 근거: `trait IterMut` 선언이나 `split_at_mut` 안전 래퍼에 의미 없는 `unsafe {}`를 강제하던 모순을 없앤다. `unsafe` 없는 별칭 분리 위조는 정적으로 막는다.
- 구현: 커밋 `8851292` (`fix/v0.1-soundness`).
- 주의: MOP 문서와 README는 `split_at_mut`을 아직 `from disjoint *p`로 적는다 → [[문서 모순과 오래된 문서]].
- 관련: [[신뢰 기반과 건전성 불변식]], [[트레이트 기본 메서드]].

출처: `docs/design-analysis/borrow-origin.md` Q3, `docs/grammar.md` 규칙 8, 세션 2026-12-28 결정, 커밋 `8851292`
