---
tags: [mutual, 명세-결정]
status: 결정
---

- `self`, `mut self`, `&self`, `&mut self`는 0번 매개변수의 줄임이다. 대여 검사와 요약은 그대로다.
- `Self`는 `impl`에서는 블록의 타입, 트레이트에서는 주체, 인스턴스에서는 `for` 뒤 타입.
- 선형 값 소비는 값 수신자로 쓴다: `fn commit(self)`.
- 없는 것: `self: T` 명시형, `&out self`, `self: Box<Self>`. 초기화는 `fn init(dst: &out Self)`.
- 다시 넣은 이유: 뺐던 전제("타입별 메서드 조회에는 모듈 시스템이 필요")가 `impl`로 사라졌다.

출처: 커밋 `aae1814`, `4ecc58c`. `struct-impl` 브랜치에 구현, `implementation`에는 미병합
