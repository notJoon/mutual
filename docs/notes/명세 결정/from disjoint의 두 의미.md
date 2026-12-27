---
tags: [mutual, 명세-결정]
status: 결정
---

- `from disjoint p`: 장소 분할. 자식 대출끼리 충돌하지 않고 부모와는 충돌한다 (`split_at_mut`).
- `from disjoint *p`: 내용 떼어내기. 호출자에게는 `from *p`와 같고 본문을 신뢰한다는 표시다 (`IterMut::next`).
- 인스턴스는 `from`을 좁힐 수만 있고 `disjoint`를 뗄 수 없다.
- 주의: MOP 문서와 README는 `split_at_mut`을 아직 `from disjoint *p`로 적는다.

출처: `docs/design-analysis/borrow-origin.md` Q3, `docs/grammar.md` 규칙 8
