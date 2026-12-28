---
tags: [mutual, 명세-결정]
status: 결정
---

- 선형 필드나 payload를 담은 타입은 struct든 enum이든 `linear`로 선언해야 한다(규칙 23). 없으면 "must be declared with `linear`" 오류.
- 이전 규칙: enum의 선형성은 payload를 따랐고 struct만 선언이 필요했다.
- 이유: 타입은 자기 속성을 선언하고 인자의 속성은 통과시킨다는 규칙 23과 맞춘다.
- 필드 판정에서 타입 매개변수는 모든 속성을 가진 것으로 가정한다(`u32`로 치환). `enum Opt<a> { Some(a), None }`은 선언 없이 괜찮고, `Opt<Tok>`의 선형성은 인자에서 유도된다.
- 관련: [[사용 등급과 타입 속성]], [[선형 값 규칙]], [[struct와 enum 선언]].

출처: `docs/grammar.md` 규칙 23. `implementation` 브랜치 작업 중 (2026-12-28 미커밋)
