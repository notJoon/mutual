# 인자 평가 중 예약 범위 회의록

- 날짜: 2026-12-30
- 참석: 사용자(안건 제기와 결정), 위원 4(codex 독립 effort high, 건전성·형식 모델(Fable, 스크래치 Lean 증명), 언어 표면·사용성, 구현 비용), 2라운드
- 안건: `&mut` 호출 인자(자동 빌린 수신자 포함)를 인자 평가 동안 어떻게 예약할지 정한다. 명세 §4(인자 장소 통째를 공유로 예약)와 결정 기록 D16·E10(footprint 경로만 예약, 인자가 `lx.pos`를 쓰면 거부)이 어긋났다. 사용자는 "증명한 명제 자체가 잘못된 명제였을 수도 있다"며 council을 요청했다.

## 1. 안건과 배경

5a·5b 검토(Fable)에서 예약 범위 불일치가 나왔다. Lean 호출 모델은 §4를 따라 `base pg s`를 R로 예약하고, `need_sharedReservation`(처음부터 배타 예약은 과잉 거부), `need_reservationWriteCheck`(예약 중 쓰기 허용은 실행 위반)를 증명했다. 종합자 관찰: `verdict_eq_after_args`(Theorems.lean:449)는 `argsOk`(통째 예약 검사 통과)를 가정으로 둔다. 그래서 통째 예약이 거부하는 인자 평가는 판정 동등 주장 밖으로 빠진다.

## 2. 1라운드 요지

- 모두 관찰이 맞다고 확인했다(현재 CLI와 Lean `#eval`). call 거부, inline 허용: `lx.set_pos({ lx.buf[0] := 9; 1 })`, `lx.set_pos({ lx.pos := 9; 1 })`, `lx.set_pos(lx.grow())`(`grow`는 `buf`만 씀), 인자에서 필드 이동 `{ t = lx.b; 1 }`.
- codex: B(footprint 경로를 모두 R로 예약, 호출 직전 모드별 활성화). `pos` 쓰기는 footprint 예약으로도 inline과 갈리므로 §5에 인자 평가 조건을 추가. Lean은 순차 인라인을 독립적으로 정의.
- 건전성: Lean 실행 의미론에서 예약은 소유자 R 접근이고 대출은 활성화(`createEvs`)에서 생긴다. `need_reservationWriteCheck`는 "검사를 빼면 검사가 정의한 술어를 어긴다"는 정책 재진술이지 실행 위반이 아니다. 스크래치 증명: `argsOk_imp_FP`, `verdict_eq_noReserve`(예약 없음, `argsOk` 가정 없이 조건 2·3·4로 동등), `verdict_eq_footprint`. 작은 검색에서 통째 거부·footprint와 inline 허용 24건, footprint 거부·inline 허용 144건. `ArgStep`에 이동이 없는 모델 공백. 권고 B + §5 조건 5("인자 평가는 예약된 footprint 경로에 쓰지 않는다"), C는 E10을 뒤집으므로 사용자 결정.
- 언어 표면: C(늦은 형성, Swift SE-0176처럼 인자를 먼저 평가하고 `&mut`은 호출 직전에 만든다). 정의상 inline과 같고 예약이 사용자 모델과 진단에서 사라진다. 대가: 이미 `&mut` 뷰인 수신자와 빌더 체인은 거부된다(inline, Rust와 같음). `lx.set_pos(lx.bump())` 허용은 Rust 사용자에게 의외일 수 있다.
- 구현 비용: B(5b 위에 30~50줄, 통째 예약은 "use가 통째"인 특수형). C는 borrow.rs 약 -40줄, cfg.rs +30~60줄(수신자 인덱스 평가 순서 보존). 순환성 지적: `runtimeOk`가 `reservationViolation`을 포함해 실행 위반이 예약 규칙으로 정의돼 있다. Lean `ret` 확장 전에 정해야 증명을 두 번 고치지 않는다.

## 3. 2라운드 쟁점과 결론

쟁점: 예약 구간에 독립적인 실행 위험이 없다면 B의 조건 5는 E10 정책만 지킨다. Rust 친숙성 외에 유지할 이유가 있는가.

- 구현 비용·건전성이 새로 확인: 지금 예약은 관대한 방향으로도 동등을 깬다. `v = &mut lx; v.set_pos(lx.pos + 1)` 허용, inline `v = &mut lx; p = lx.pos + 1; v.pos := p` 거부. `v.pos := 1; v.set_pos(lx.pos)`도 허용되는데 Tree Borrows에서는 UB 모양(추론). B는 이 방향을 고치지 못한다.
- 건전성 스크래치 증명 `callNone_traceOk`: 예약 없이 허용한 호출은 실행 의미론에서 대출 위반이 없다.
- 조건 5가 막는 실제 위험은 찾지 못했다. `noalias`는 피호출자 실행 중에만, Tree Borrows 위험은 백엔드가 포인터를 일찍 retag할 때만이며 C에서는 질문 자체가 사라진다. 조건 5는 피호출자 footprint를 알아야 하는 비국소 규칙이고, 직접형 `lx.pos := { lx.pos := 9; 1 }`은 허용돼 설명이 어렵다.

| 쟁점 | 결론 | 입장 |
|---|---|---|
| 관찰(통째 예약이 동등 범위를 좁힘) | 맞다 | 만장일치 |
| 예약 범위 | C: 예약 없음, 인자 평가 뒤 호출 직전에 `&mut` 형성 | 1라운드 B 3 : C 1 → 2라운드 C 만장일치 |
| E10·D16 | 뒤집는다(사용자 결정) | |
| Lean 명제 | `argsOk` 가정 없는 동등(인자 평가의 저장소 검사 가정은 남는다)과 예약 없는 실행 건전성. 예약 반례 둘은 지우고 `need_lateFormation`을 추가. `ArgStep`에 이동 추가 | 만장일치 |
| 시점 | Lean 예약 모델 교체 → Rust 늦은 형성(5a 전, 사용자 결정) → Lean `ret` 확장 → 5a → 5b | |

## 4. C에서 바뀌는 판정

| 코드 | 이전 | C |
|---|---|---|
| `lx.set_pos(lx.bump())` | 거부 | 허용 |
| `c.set({ c.n := 5; 1 })` | 거부 | 허용 |
| 인자에서 형제 필드 쓰기, 다시 채운 이동 | 거부 | 허용 |
| `v = &mut c; v.set(c.n + 1)` | 허용 | 거부 |
| 빌더 체인 `c.set(2).set(c.n + 1)` | 허용 | 거부 |
| `c.set(c.get() + 1)`, `a[i].set(bump(&mut i))` | 허용 | 허용(결과 같음) |

## 5. 결정 목록

1. 명세 §4의 "인자 장소 통째를 공유로 예약"을 뒤집는다. 예약 없이, 인자를 모두 평가한 뒤 호출 직전에 `&mut`을 형성한다(C, 늦은 형성). E10·D16을 뒤집는다.
2. Lean 호출 모델의 예약 전제를 교체한다. `argsOk` 가정 없는 판정 동등(인자 평가의 저장소 검사 가정은 남는다)과 예약 없는 실행 건전성을 증명하고, 예약 반례 두 건은 지우고 `need_lateFormation`을 추가하며 `ArgStep`에 이동을 추가한다.
3. 순서: Lean 예약 모델 교체 → Rust 늦은 형성 구현(5a 전) → Lean `ret` 확장 → 5a → 5b.

## 6. 후속 조치

- 회의록을 남긴다.
- 판정 쌍을 먼저 고정했다: tests/borrow/late-{write,nested,move}-ok, late-{view-receiver,chain,whole-move}-bad, verdict `borrow_two_phase`의 거부형 교체(기존 two-phase-bad는 허용으로 바뀌어 view-receiver 사례로 대체). red 확인.
- Rust 구현과 Lean 예약 모델 교체를 각각 codex에 병렬 할당. 명세 §4 문장은 코드와 Lean 검증 뒤에 고친다(사용자 방침: 주석 먼저, 검증 뒤 명세 고정).
- 형제 필드를 이동만 하고 호출하는 형태는 5b 전까지 거부된다. 호출이 슬롯 통째를 빌려 `&mut s`를 만들 때 `s` 전체가 초기화되어 있어야 하기 때문이다. Lean `argMove_entry`는 footprint 기준으로 이를 허용하므로 5b 판정 쌍에 넣는다.
- 코드 리뷰(서브에이전트 둘, codex는 사이버보안 필터로 중단)에서 미뤄진 `&mut` 장소의 역참조가 형성 시점에 풀리는 문제를 찾았다. `v.set({ v := &mut b; 9 })`가 `b`에 썼다. `&mut *v`, `&mut v.p`, `&mut v[0]`도 같다. 대기 중인 인자의 역참조 경로에 있는 뷰를 다시 묶으면 거부하기로 했다. Claude 서브에이전트와 agy가 서로 모르게 구현했고, 인자에서 뷰 뒤의 구멍을 채운 뒤 호출하는 프로그램을 agy 구현만 허용해 agy 구현을 택했다. 이 잠금은 검사기 전용 `Freeze` 연산이며 match 가드의 역참조 접두사도 같은 연산을 쓴다.
