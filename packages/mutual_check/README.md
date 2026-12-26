# mutual_check

`NirModule`에 대해 함수 요약 고정점 계산, 4단계 대입·별칭 검사, 사후 정교화를 수행해 인증된 `CheckedNirModule`을 생성하는 핵심 검증 패키지입니다.

## 역할 및 동작
- **SCC 고정점 요약(`summary_driver`)**: 호출 그래프 SCC를 피호출자부터 순회하며 비공개 함수의 상향 `may`(`ret`, `flow`)와 하향 `must`(`init`) 고정점을 구하고, `pub fn`·트레이트 메서드·`extern fn`은 선언된 `from` 계약만 경계에 노출합니다.
- **함수 내 4단계 검사**:
  - `init`: 전방 `must-init`/`may-init` 분석으로 이동 후 사용, 선형 값 미소비·덮어쓰기, `&mut`/`&out` 반환 미초기화를 검사하고 아핀 드롭 전략(`static_drop`/`noop`/`drop_flag`)을 결정합니다.
  - `origin`: 흐름 비민감 제약 그래프를 SCC로 축약해 `O[v]` 출처 비트 행렬과 튜플 성분별 출처, `from disjoint` 분할 계약을 계산합니다.
  - `liveness`: 역 RPO 워크리스트로 뷰 변수 활성을 계산합니다.
  - `conflict`: 블록을 역순으로 걸으며 alias-xor-mutation 충돌, 2단계 대출, `from` / `from disjoint` 반환 상한을 검사합니다.
- **사후 정교화**: 정적 셀 재사용(`box_unbox` → `box_new`) 탐지를 수행해 `CheckedNirModule`을 생성합니다.
