# mutual_check

`NirModule`에 대해 함수 요약 고정점 계산, 4단계 대입·별칭 검사, 사후 정교화를 수행해 인증된 `CheckedNirModule`을 생성하는 핵심 검증 패키지입니다.

## 역할 및 동작
- **SCC 고정점 요약(`summary_driver`)**: 호출 그래프 SCC를 피호출자부터 순회하며 상향 `may`(`ret`, `flow`, `rd`, `wr`, `fx`, `calls`)와 하향 `must`(`init`) 고정점을 구하고 디버그 빌드에서 안정성을 단언합니다.
- **함수 내 4단계 검사**:
  - `init`: 전방 `must-init`/`may-init` 분석으로 이동 후 사용, 선형 값 미소비, `&mut`/`&out` 반환 미초기화를 검사하고 아핀 드롭 전략(`static_drop`/`noop`/`drop_flag`)을 결정합니다.
  - `origin`: 흐름 비민감 제약 그래프를 SCC로 축약해 `O[v]` 출처 비트 행렬을 계산합니다.
  - `liveness`: 역 RPO 워크리스트로 뷰 변수 활성을 계산합니다.
  - `conflict`: 블록을 역순으로 걸으며 alias-xor-mutation 충돌, 2단계 대출, `from(...)` 반환 상한, `static mut` 전역 간섭을 검사합니다.
- **사후 정교화 및 API 잠금**: `#[interrupt]` 효과(`!block && !alloc`)·`uses(...)` 검증, 정적 셀 재사용(`box_unbox` → `box_new`) 탐지, `.mti` 인터페이스 출력 및 API 잠금 대조를 수행합니다.
