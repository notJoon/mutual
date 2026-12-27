---
tags: [mutual, 미결]
status: 미결
---

- 우려: 뷰를 반환하는 `pub fn`에 `from`을 의무화하면 보일러플레이트가 된다.
- 합의안(미확정): 의무화하지 않는다. 생략하면 보수적 기본값.
- 도구: `mutualc emit-summary`로 추론 요약을 보여 주고, 호출이 거부될 때 검증된 `from` 절을 진단에 제안한다. `impl`과 같은 릴리스에 내야 한다.
- derive와 새 연산자는 기각: `from`은 타입 구조가 아니라 본문의 성질이다.
- 참고: 비공개 함수의 `from` 24개는 지워도 통과했다.

출처: 세션 2026-12-27, 합의 보고서 `/private/tmp/claude-501/s/047856940559/scratchpad/consensus/` (임시 폴더, 사라질 수 있음), `docs/design-analysis/feature-composition.md` §5
