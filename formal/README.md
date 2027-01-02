# mutual 형식 검증 PoC

[최소 명세](../docs/spec.md)와 [로드맵](../ROADMAP.md)의 규칙이 서로 맞는지 Lean 4로 확인한다. 증명에는 `sorry`가 없고 표준 공리만 쓴다. mathlib은 쓰지 않는다.

```sh
lake build                                # 증명 검사
lake exe search                           # 호출 모델 전수 검색
lake exe formation                        # 반환 뷰 형성 검사 전수 검색
lake env lean --run GradeSearch.lean      # 등급·제약 전수 검색
lake env lean --run PromotionSearch.lean  # 선언 승격 전수 검색
lake env lean --run LinearSearch.lean     # 선형 의무·루프 전수 검색
```

## 핵심 결과

| 주제 | 정리 | 뜻 |
|---|---|---|
| 판정 동등(테제) | `verdict_eq`, `verdict_eq_noReserve` | 명세 §5 조건 2·3·4에서 추출한 호출과 인라인의 판정이 같다. 인자는 모두 평가한 뒤 `&mut`을 만든다 |
| 조건의 필요성 | `need_viewArgsLiveOut`, `need_noStoreMoved`, `need_slotsDisjoint`, `need_movePath` | 각 조건을 빼거나 이동을 슬롯 통째의 `W`로 세면 판정이 갈린다 |
| 호출 건전성 | `callOk_runtimeOk`, `callOk_no_uninit` | 허용한 호출은 어느 반환 출처를 골라도 대출을 위반하지 않고 미초기화 경로를 읽지 않는다 |
| 반환 뷰 | `ret_components`, `need_retPrecise` | 반환 뷰는 성분별로 출처를 추적한다. 제목 뷰가 살아 있어도 본문을 수정할 수 있다 |
| 늦은 형성 | `need_lateFormation`, `argMove_entry` | 수신자를 미리 예약하면 인라인이 허용하는 코드를 거부한다. 인자에서 이동한 경로는 호출 진입 때 검사한다 |
| 뷰 뒤 이동과 복구 | `refill_no_uninit`, `need_liveHole` | 복구 검사를 통과한 본문은 빈 경로를 읽지 않는다. 마지막 사용 검사가 필요하다 |
| 등급과 제약 | `copy_no_linear`, `subst_grade`, `viewFree_no_view`, `solve_grade`, `repl_subst_grade` | 치환·인스턴스화·메타 해결·REPL clamp가 등급을 높이지 않고 뷰 금지를 지킨다 |
| 팬텀 매개변수 | `phantom_grade` | 어떤 필드도 언급하지 않는 매개변수의 인자는 명목 타입의 등급에 들어가지 않는다 |
| 선언 승격 | `promote_spec`, `promote_perm` | 승격은 최소 고정점에 도달하고 검사 순서와 무관하다 |
| 선형 의무 | `CFG.linear_sound`, `CFG.roots_conservative` | 허용한 CFG는 선형 토큰을 정상 반환에서 정확히 한 번 소비한다. 구현의 루트 단위 판정은 토큰 판정보다 엄격하다 |

나머지 정리는 각 파일에 있다. `Counterexamples.lean`의 `need_*` 정리는 규칙 하나를 빼면 생기는 반례다.

## 전수 검색

| 검색 | 규모 | 결과 |
|---|---|---|
| 호출 | 프로그램 12,147,356개, 단계별 호출 1,288,848건(두 검색에 반환 뷰 203,424건 포함) | 판정 동등·건전성 반례 없음 |
| 등급 | 메타·타입 2,304쌍, 등급 배정 10,940건 | 상한 반례 없음 |
| 승격 | 선언 집합 9,216개 × 두 순서 | 직접 대입과 일치 |
| 선형 | 프로그램 22,621개, 루프 프로그램 392개 | 반례 없음. 루트·토큰 판정 모두 루프 152개 허용 |
| 반환 뷰 형성 | 프로그램 3,087,112개 × 결과 모드 R/W | `callOkF = inlineOkF` 반례 없음, `callOkF` 건전. 형성 검사 없는 호출(`callOkNF`)만 허용하는 호출 263,104건은 인라인도 모두 거부하고 그중 236,672건은 실행 위반 |

## 모델에 없는 것

- 호출 모델은 호출 하나를 다루고 분기·루프가 없다. 분기와 루프는 선형 CFG 모델에만 있다.
- 공유 인자 대출(`&x`), 본문 안의 재대여, 뷰 구조체가 없다. 반환 뷰는 공유 뷰만 다룬다. 구현의 `&mut` 반환 뷰, 다른 뷰 뒤에 있는 출처, `opaque` 출처, 재귀 함수의 요약 고정점은 Rust 테스트로만 확인한다.
- 인자 장소는 고정 경로다. 뷰를 다시 묶는 연산이 없어 역참조 시점은 구별하지 않는다. 구현은 대기 중인 경로의 뷰를 `Freeze`로 잠근다.
- 호출은 명세의 경로별 `use`를 따른다. 구현은 5b 전이라 인자 통째를 빌린다.
- Rust 구현과 Lean 모델 사이의 번역은 증명하지 않았다.
