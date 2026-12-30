# mutual 형식 검증 PoC

[최소 명세](../docs/spec.md)의 호출 규칙과 [로드맵](../ROADMAP.md)의 타입 등급·제약과 선형 의무를 Lean 4로 모델링하고 증명한다. mathlib은 쓰지 않는다.

```sh
lake build          # 증명 검사
lake exe search     # 구멍과 인자 평가 중 이동을 포함한 호출 프로그램 전수 검색
lake env lean --run GradeSearch.lean  # 작은 타입, 치환, 메타 해결 전수 검색
lake env lean --run PromotionSearch.lean # 작은 선언 집합과 검사 순서 전수 검색
lake env lean --run LinearSearch.lean # 작은 명령 프로그램, 분기, 루프와 소비 반복 전수 검색
```

## 증명한 것

| 정리 | 내용 |
|---|---|
| `callOk_runtimeOk` | 허용한 호출의 실행 추적에는 인자 평가와 반환 뒤의 접근까지 대출 위반이 없다. |
| `refill_no_uninit` | 각 뷰가 가능한 출처 중 어느 하나를 가리켜도 복구 검사를 통과한 본문은 미초기화 경로를 읽지 않는다 |
| `callOk_no_uninit`, `inlineOk_no_uninit` | 호출 전 이동했을 수 있는 경로 중 어느 것이 실제로 비어 있어도 허용한 프로그램은 미초기화 경로를 읽지 않는다. 호출에서는 인자 평가와 반환 뒤의 읽기까지 검사한다 |
| `need_liveHole`, `refill_one_origin`, `linear_refill_definite` | 마지막 사용 검사를 빼면 소유자가 빈 경로를 읽고 중단할 수 있다. 같은 뷰를 통한 저장은 선택된 출처만 채운다. 선형 저장은 모든 유입 경로에서 정확히 그 자리가 비어 있어야 한다 |
| `need_lateFormation`, `need_lateFormation_view` | 수신자 전체를 미리 공유로 예약하면 인라인이 허용하는 형제 필드 쓰기를 거부한다. 공유 예약 자체는 소유자 읽기를 허용한다. 수신자가 기존 배타 뷰이면 호출과 인라인 모두 그 읽기를 거부한다. |
| `argMove_entry` | 인자에서 이동한 필드를 본문이 쓰면 호출은 진입 시 거부하고 인라인은 저장으로 복구한다. 형제 필드를 이동하면 호출도 허용한다. |
| `callOk_inlineOk` | 호출 판정은 인라인 판정보다 느슨하지 않다 |
| `summarize_covers`, `summarize_exact`, `entryOk_iff`, `verdict_eq` | 명세 §5 조건 2, 3, 4에서 호출과 인라인 판정이 같다. 호출 전 이동 경로와 겹치는지는 압축한 요약과 모든 본문 접근에서 판정이 같다 |
| `verdict_eq_noReserve` | 배타 인자의 슬롯과 부모 권한이 유효하고 인자 평가의 저장소 검사가 성공하면, 그 직후의 이동 상태에서 조건 2·3·4로 호출과 인라인 판정이 같다. |
| `need_viewArgsLiveOut`, `need_noStoreMoved`, `need_slotsDisjoint` | 조건 2, 3, 4를 각각 빼면 판정이 갈린다. 조건 3의 반례에서 인라인 저장은 이동한 필드를 다시 채우지만 호출은 진입할 때 그 필드의 `W`를 거부한다 |
| `need_moveW`, `refilled_moveAsRead_covers`, `refilled_moveAsRead_sound` | 이동만 `R`로 세면 복구 전 본문에서 공유 대출 위반을 놓친다. 모든 이동을 복구한 본문에서는 복구 저장이 `W`를 남겨 이 반례가 생기지 않는다 |
| `need_movePath` | `p.a`를 이동하고 복구할 때 슬롯 전체를 `W`로 잡으면 `p.b`의 공유 대출 때문에 인라인이 허용하는 호출을 거부한다 |
| `copy_no_linear` | Copy 값의 쌍 성분, 명목 인자, Box와 forall 본문을 따라가면 Linear 성분이 없다 |
| `copy_with_linear_occurrence` | 공유 뷰의 대상과 화살표의 인자까지 세면 `&Tx`와 `Tx -> ()`가 반례다 |
| `subst_grade`, `instantiate_grade` | 제약을 만족하는 치환과 Unrestricted 인자를 쓰는 forall 인스턴스화는 등급을 높이지 않는다 |
| `viewFree_no_view` | ViewFree 제약을 만족하는 타입에는 뷰가 나타나지 않는다 |
| `subst_formation`, `fieldOk_subst` | 치환할 타입이 형성 규칙과 변수의 뷰 제약을 만족하면 명목 인자와 필드의 뷰 금지가 보존된다 |
| `satisfies_copy_iff` | 캡처 시점의 Copy 사용 제약을 만족하는 것과 등급이 Copy인 것은 동치다 |
| `solve_grade`, `unclamped_counterexample` | 캡처했거나 사용 상한이 Affine 이하면 해결 타입의 등급은 임시 등급 이하다. 캡처하지 않은 ANY 메타는 clamp 전에 Linear로 풀릴 수 있다 |
| `repl_subst_grade`, `solveOpen_grade` | REPL clamp 뒤에는 메타와 이를 포함한 이전 식의 등급이 높아지지 않는다. 해결할 타입에 다른 메타가 남으면 등급에 기여하는 성분에 상한을 넘긴다 |
| `promotion_decreases`, `promote_spec`, `promote_perm` | 승격마다 남은 선언이 하나 줄고 성공하면 최소 고정점에 도달한다. 순서를 바꿔도 최종 등급과 성공 여부가 같다 |
| `promote_only_affine`, `forced_rejects_copy` | copy 필드 검증 뒤에는 제네릭 Affine 선언만 Linear로 승격된다. 승격을 일으키는 필드는 원래 환경에서도 copy 검증에 실패한다 |
| `CFG.need_overwrite`, `CFG.need_scopeEnd` | 덮어쓰기 검사를 빼면 옛 토큰이 해제되고 블록 끝 검사를 빼면 예제 4의 거짓 분기에서 토큰이 해제된다 |
| `CFG.need_fieldMove`, `CFG.token_sound` | 단일 필드 이동을 허용하면 예제 5의 선형 루트를 우회할 수 있다. 그때도 토큰 필드의 소비·해제 횟수는 보존된다 |
| `CFG.deadAt_join`, `CFG.moves_fixedPoint`, `CFG.entries_fixedPoint` | 미초기화는 이동보다 우선한다. 이동 상태 표와 소유 의무 표는 각각 해당 전이 규칙으로 유도할 수 있는 블록 진입 사실을 정확히 담는다. |
| `CFG.linear_sound`, `CFG.explore_path` | 허용된 CFG의 모든 유한 실행 접두부에서 미초기화 읽기와 선형 토큰 해제가 없다. 생성된 각 토큰의 소비는 한 번 이하고 정상 반환에서는 정확히 한 번이다. 검색이 내놓은 접두부와 종료 경로도 이 실행 관계에 속한다. |
| `CFG.need_backEdge`, `CFG.fresh_backEdge`, `CFG.fresh_iterations` | 루프 밖에서 한 번 만든 토큰을 계속 소비하면 두 번째 순회에서 빈 자리를 읽는다. 반복 안에서 생성하고 소비하면 같은 프로그램이 임의의 양의 횟수만큼 반복하고 정상 종료할 수 있다. |
| `CFG.need_forBreak`, `CFG.need_forReturn` | 선형 원소 두 개 중 첫 원소를 소비하고 나가면 둘째 토큰이 해제된다. 남은 원소 검사만 끄면 두 판정 모두 이 실행을 허용한다. |
| `CFG.affine_rest_allowed`, `CFG.affine_dropRest`, `CFG.for_exhausted`, `CFG.for_moves_source` | 아핀 원소는 몇 개가 남아도 해제 검사를 통과한다. 선형 배열을 끝까지 순회하면 원소를 순서대로 소비한다. 소비 반복에 넘긴 배열을 다시 순회하면 거부한다. |
| `CFG.root_guard_iff`, `CFG.roots_no_held_entries`, `CFG.roots_conservative`, `CFG.singleton_earlyExit` | 값 전체에 대한 해제 검사는 루트가 `live`에 있는지 보는 것과 같다. 루트 집합 판정이 허용하면 같은 CFG의 토큰 판정도 허용한다. 단일 원소를 소비한 직후의 조기 탈출은 두 판정 모두 허용한다. |

호출과 인라인 판정은 추출할 함수의 슬롯 범위와 복구 의무를 먼저 검사한다(`bodyOk`). 호출 지점은 검사를 마친 함수의 요약을 쓴다. `wellFormed`는 뷰 번호의 중복 선언과 선언 전 사용도 검사한다.

호출 정리는 요약의 두 성질을 쓴다. `Covers`는 요약이 모든 본문 접근을 덮는다는 뜻이다. `Exact`는 각 요약 항목에 같은 슬롯, 경로, 대출 모드의 본문 접근이 있다는 뜻이다. `summarize`가 두 성질을 만족한다는 것도 증명했다. 증명은 `sorry`가 없고 표준 공리(`propext`, `Quot.sound`, `Classical.choice`)만 쓴다.

다음은 위 정리 전체의 `#print axioms` 결과다. 표 안에서는 각 절의 이름공간을 생략한다.

### `Mutual`

| 공리 | 정리 |
|---|---|
| `propext` | `need_liveHole`, `refill_one_origin`, `linear_refill_definite`, `need_lateFormation`, `need_lateFormation_view`, `argMove_entry` |
| `propext`, `Quot.sound` | `summarize_covers`, `summarize_exact`, `entryOk_iff`, `need_slotsDisjoint`, `need_viewArgsLiveOut`, `need_noStoreMoved`, `need_moveW`, `need_movePath` |
| `propext`, `Quot.sound`, `Classical.choice` | `refilled_moveAsRead_covers`, `callOk_runtimeOk`, `refilled_moveAsRead_sound`, `refill_no_uninit`, `callOk_no_uninit`, `inlineOk_no_uninit`, `callOk_inlineOk`, `verdict_eq`, `verdict_eq_noReserve` |

### `Mutual.Grades`

| 공리 | 정리 |
|---|---|
| `propext` | `copy_with_linear_occurrence`, `satisfies_copy_iff`, `solve_grade`, `unclamped_counterexample` |
| `propext`, `Quot.sound`, `Classical.choice` | `copy_no_linear`, `subst_grade`, `instantiate_grade`, `viewFree_no_view`, `subst_formation`, `fieldOk_subst`, `repl_subst_grade`, `solveOpen_grade`, `promotion_decreases`, `promote_spec`, `promote_perm`, `promote_only_affine`, `forced_rejects_copy` |

### `Mutual.Linear.CFG`

| 공리 | 정리 |
|---|---|
| `propext` | `deadAt_join` |
| `propext`, `Quot.sound` | `explore_path`, `need_overwrite`, `need_scopeEnd`, `need_fieldMove`, `need_backEdge`, `fresh_backEdge`, `need_forBreak`, `need_forReturn`, `singleton_earlyExit`, `affine_dropRest`, `for_exhausted`, `for_moves_source` |
| `propext`, `Quot.sound`, `Classical.choice` | `moves_fixedPoint`, `entries_fixedPoint`, `linear_sound`, `token_sound`, `affine_rest_allowed`, `root_guard_iff`, `roots_no_held_entries`, `roots_conservative`, `fresh_iterations` |

## 모델

- 호출 모델의 실행 의미는 접근 기반이다. 장소와 뷰 인자 모두 슬롯별 임시 뷰를 만들고, 본문이 접근하는 위치를 호출이 끝날 때까지 보호한다. 재대여를 통한 접근은 부모 뷰의 사용으로도 센다.
- 배타 뷰 뒤의 이동은 `(뷰 번호, 상대 경로)`에 구멍을 남긴다. 겹치는 경로를 읽거나 이동할 수 없고, 같은 뷰로 그 경로 또는 상위 경로를 저장하면 구멍이 닫힌다. 형제 필드는 계속 쓸 수 있다. 선형 값을 저장할 때는 목적지와 정확히 같은 구멍이 `definite`에 있어야 한다. 합류에서 `may`는 합집합, `definite`는 교집합이다.
- 구멍이 열린 뷰는 남은 명령에서 다시 쓰여야 하며 정상 반환에는 구멍이 없어야 한다. `need_liveHole`은 뷰 뒤에서 이동하고 소유자를 읽은 뒤 중단한다. 정상 반환 검사를 그대로 둔 채 마지막 사용 검사만 빼도 읽기가 일어난다.
- 복구 검사기는 가능한 출처를 모두 고려한다. 실행은 뷰마다 출처 하나를 고정하고 절대 경로에 미초기화를 기록한다. 함수 본문은 매개변수별로 검사하며, 호출에서는 이동한 슬롯의 대출이 다른 슬롯을 통한 겹치는 접근을 막는다. 이동 요약은 복구 저장의 범위와 관계없이 이동한 경로에만 `W`를 기록한다.
- 접근 모드가 부모 뷰의 권한을 넘으면 그 접근은 부모 대출과 충돌한다. 인라인 추적은 뷰 접근 직후에 사용을 표시하므로 마지막 접근이 읽기 전용 뷰를 통한 쓰기여도 위반을 검출한다.
- 모든 인자 식을 먼저 평가한다. `mutArg`는 배타 인자의 슬롯과 부모 뷰의 권한만 확인한다. 자동으로 빌리는 수신자를 포함해 모든 배타 대출은 호출 직전에 만든다. 호출은 요약에 나온 경로와 모드로 빌리고 뷰 인자를 호출 끝까지 살려 둔다.
- 호출자의 `moved`는 인자 평가 전에 이동했을 수 있는 절대 경로다. 인자를 평가하면서 이동한 경로를 추가하고 저장으로 채운 경로를 지운다. 호출 진입 시 요약의 접근이 남은 이동 경로와 겹치면 거부한다. 인라인은 본문의 저장으로 빈 필드를 복구할 수 있다. 조건 3(`noStoreMoved`)은 본문의 저장이 호출 진입 시 이동 경로와 겹치지 않는다는 뜻이다.
- 등급은 Copy, Affine, Linear 순이다. 쌍과 자료 인자는 성분의 등급을 전파하고 공유 뷰와 화살표는 항상 Copy다. 선언 검증은 필드에서 뷰를 찾고 비제네릭 선언에서는 forall 안의 선형 성분까지 확인한다.
- 강체 변수의 등급은 사용 제약으로 정한다. Comparable은 Unrestricted와 ViewFree를 함의한다. forall은 드브루인 인덱스로 변수를 묶고 본문에서는 그 변수를 Unrestricted로 둔다.
- 미해결 메타의 임시 등급과 해결 시 검사하는 사용 상한을 구분한다. 캡처하지 않은 `ANY` 메타는 같은 제출에서 Affine으로 보이다가 Linear로 풀릴 수 있다(`unclamped_counterexample`). 제출이 끝나면 REPL은 남은 메타의 사용 상한을 Affine 이하로 저장한다.
- `solve`는 순환과 forall 검사를 통과한 타입에 저장된 제약을 적용하고 지연된 캡처 오류까지 확인한다. `solveOpen`은 해결 대상에 메타가 남아 있을 때 전파하는 등급만 다룬다. 바이트코드에 관한 정리는 이전 식에 기록한 등급을 비교한다.
- 자료 선언은 이름 해석 뒤의 번호로 참조한다. 자료 매개변수를 Copy로 두고 고정 선형 필드를 찾는다. 비제네릭 선언은 화살표 안의 선형 이름도 찾으면 `LinearField`를 낸다. 여러 선언이 잘못되면 첫 오류의 위치는 검사 순서에 따라 달라진다. 유한 크기 검사는 승격 뒤의 별도 단계다.
- 선형 의무 모델은 지역 번호와 필드 경로별로 초기화를 추적한다. 분기가 합류하면 확실히 초기화된 장소는 교집합, 초기화됐을 수 있는 장소는 합집합을 취한다. 저장은 우변을 먼저 평가하고 옛값의 초기화된 부분을 해제한다. `return`은 남은 스코프를 정리하고 `abort`는 즉시 멈춘다.
- 선형 토큰은 생성 순서로 번호를 붙이고 `consume` 호출만 소비로 센다. 전체 구조 분해는 필드의 토큰 번호를 바인딩으로 옮긴다. 예제 5에서는 아핀 상자가 버퍼를 대신한다. `Transfer { buf }`에는 토큰 필드가 없어 필드 이동 금지가 지키는 의무는 레코드 전체를 명시적으로 처리하는 것이다. 이 루트에도 토큰을 발급한다고 해석하면 허용되는 전체 구조 분해조차 `consume`을 한 번도 호출하지 않는다.
- 선형 CFG는 기존 문장의 저장, 읽기, 구조 분해와 스코프 정리를 같은 연산으로 내린다. `loop` 본문의 끝과 `continue`는 머리로 돌아가고 `break`는 가장 안쪽 루프의 출구로 간다. `while`은 조건의 두 가지 결과를 본문과 `break`로 나누는 루프로 나타낸다. 같은 소스 지역 번호를 쓰는 서로 다른 바인딩에는 별도 CFG 지역을 준다.
- 각 블록 입구에서 도달 여부, 장소별 이동과 미초기화, 가능한 소유 의무를 합집합으로 합친다. 두 사유가 모두 들어오면 `deadAt`은 미초기화를 돌려준다. 아직 값을 받지 않은 지역과 스코프 정리가 끝난 지역은 비어 있다고 본다. 초기화와 도달 여부는 공통 표로 계산하고 도달한 블록을 소유 의무 표의 시작점으로 쓴다. 각 단계는 현재 표에 전이 규칙을 적용하고 새로 도출된 사실을 추가한다. 계속 전파할 때마다 남은 블록과 사실의 쌍이 줄어든다. 실제 실행의 토큰 번호는 이 유한 집합에 들어가지 않는다.
- 소비 반복은 배열 리터럴을 받거나 기존 배열을 통째로 이동한다. `Next`의 본문 간선은 앞선 원소가 모두 비었고 현재 원소가 남았을 때 그 원소를 바인딩으로 옮긴다. 반복자 헤더는 자기 의무가 없고 원소 슬롯이 남아 있을 수 있는 동안만 `live`에 남는다. `break`와 `return`의 정리 경로는 `DropRest`로 남은 원소를 해제한다. `abort`는 정리를 실행하지 않는다.
- 토큰 판정은 블록 입구에 있을 수 있는 셀의 위치를 저장하고 실행은 각 토큰의 번호를 보존한다. 루트 판정은 같은 선형 지역에 속한 위치를 하나의 `live` 항목으로 합친다. 구현의 소스 위치는 진단에만 쓰이므로 생략한다. 합쳐진 항목에서 검사할 때에는 그 루트의 어느 성분이든 남아 있을 수 있다고 본다. 아핀 지역에는 선형 의무를 만들지 않는다. 두 판정 모두 선형 루트에서 비복사 필드 하나를 이동하는 연산을 거부한다. `roots_conservative`는 이 표현으로 계산한 고정점과 토큰 표현으로 계산한 고정점의 판정을 비교한다.

호출 전수 검색은 장소 4개, 슬롯 1개 또는 2개, 상대 경로 3개로 길이 2 이하의 본문을 생성한다. 프로그램 11,992,316개 중 6,495,552개에 이동이 있고 5,859,584개가 `wellFormed`를 만족한다. 세 판정 정리의 반례는 없다. 복구 검사를 통과한 프로그램에서 이동만 `R`로 세어 실행 위반을 놓친 사례는 0개다. 복구 검사를 통과한 프로그램에서 슬롯 전체의 `W` 때문에 거부한 사례는 3,400개다.

복구 검색은 슬롯 2개, 상대 경로 3개, 접근 4종으로 길이 3 이하의 본문을 만든다. 정상 반환과 중단, 가능한 두 출처를 조합한 실행 57,700건 중 9,348건을 허용했고 미초기화 읽기는 없었다. 마지막 사용 검사를 빼면 678건에서 빈 자리를 읽었다. 같은 소유자를 가리키는 두 슬롯의 인라인 본문 585개에서도 허용 뒤 미초기화 읽기는 없었다.

단계별 호출 검색은 인자 배치 4종, 호출 뒤 문장열 3종, 초기 이동 집합 4종을 쓴다. 본문과 인자 평가의 길이는 각각 2 이하다. 같은 필드와 형제 필드의 이동을 포함해 호출 1,240,464건을 검사했다. 인자 평가 뒤 조건 2·3·4에서 판정이 갈린 사례는 없었다. 조건 3을 빼면 인라인이 허용하고 호출이 거부한 사례가 10,362건이다. 각 초기 이동 집합의 모든 부분집합을 실제 미초기화 상태로 둔 실행 2,791,044건에서 건전성 반례는 없었다.

메타와 해결 타입 2,160쌍 중 clamp 전 Affine에서 Linear로 풀린 경우는 30쌍이다. 캡처 또는 clamp 뒤의 등급 상한에는 반례가 없다. 미해결 성분에 제약을 넘긴 뒤 가능한 최종 등급 배정 10,292건에서도 상한이 보존됐다.

자료 선언 두 개로 만든 9,216개 집합을 양쪽 순서로 검사했다. 승격 단계는 15,360회 성공하고 3,072회 실패했다. 가능한 네 가지 Linear 집합을 직접 대입한 결과와 모두 일치했다.

선형 의무 전수 검색은 지역 3개와 기본 문장 12개로 길이 3 이하의 문장열과 분기 앞뒤 및 양쪽 가지에 한 문장씩 둔 조합을 생성한다. 두 CFG 판정 모두 프로그램 22,621개 중 4,238개를 허용했고 그 실행 4,583개에서 반례는 없었다.

루프 검색은 본문 원자 7개에서 두 개를 골라 순서대로 실행하거나 분기하고, 일반 루프와 소비 반복 세 종류로 감싼 392개를 검사했다. 소비 반복은 선형 원소 1개 또는 2개와 아핀 원소 2개를 쓴다. 토큰 판정과 루트 판정 모두 152개를 허용했다. 토큰 판정이 허용한 프로그램에서 최대 18개 간선을 따른 종료 경로와 접두부 542개에 안전성 반례는 없었다. 건전성 정리에는 간선 수 제한이 없다.

단일 원소를 소비한 뒤 `break`하거나 `return`하는 프로그램은 남은 토큰이 없고 두 판정 모두 허용한다. 구현도 길이 1 배열에서는 본문 간선에서 반복자를 `live`에서 뺀다. 원소가 두 개일 때 남은 원소 검사를 끄면 조기 탈출에서 실제로 둘째 토큰이 해제된다.

## 모델에 없는 것

- 호출 모델에는 호출이 하나뿐이고 분기와 루프가 없다. 선형 CFG는 분기와 중첩 루프를 다룬다. 조건식은 가능한 양쪽 간선으로 나타내고 소비 배열의 원소는 선형 토큰 또는 아핀 상자로 둔다. 빌린 배열의 반복, 범위 산술, 재귀와 무한 실행의 종료성은 다루지 않는다. Rust 내림과 Lean 내림 사이의 번역 정리도 범위 밖이다.
- 인자 재대여만 모델링한다. 본문 안의 추가 재대여와 지역 뷰는 없다. 그래서 명세 §5의 "호출이 더 관대한" 방향은 다루지 않는다.
- 복구 정리는 여러 출처 중 하나를 택하는 뷰를 다룬다. 호출 대출 추적에서는 뷰 인자의 출처가 하나다. 반환 뷰의 출처 집합 추론, 뷰 구조체, CFG에서 마지막 사용과 분기별 구멍을 구하는 과정은 모델에 없다.
- 실행 비교는 배타 인자의 슬롯과 인자 식의 소유자 읽기·쓰기·이동을 입력으로 받는다. 중첩 호출이나 수신자 자동 빌림을 소스에서 CFG로 내리는 과정은 증명하지 않았다.
- 호출 진입 검사와 조건 3은 명세의 경로별 `use`를 따른다. 현재 Rust 구현은 로드맵 5b 전이라 인자 전체를 검사한다. `p.a`를 이동한 뒤 `p.b`를 직접 읽으면 허용하지만, `p.b`만 읽는 함수에 `&p`를 넘기면 현재 구현은 거부한다.
