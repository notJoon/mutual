# mutual_link

링크 시점에 실행 문맥 루트 간의 전역 상태 배타성과 초기화 규칙을 검증하는 패키지입니다.

## 역할 및 동작
- **문맥 루트 데이터 경쟁 검사(`checkContextRoots`)**: `main`, `#[interrupt]` 처리기, 스레드 진입 함수의 전이적 `rd`/`wr` 집합을 비교해 서로 선점·병렬 실행되는 루트가 같은 `static mut`에 쓰기 포함으로 접근하면 오류를 보고합니다.
- **전역 불변성·지연 초기화 검사**: 불변 `static`의 `Share` 만족 여부를 검사하고, `main`의 모든 `irq_enable()` 호출 지점에서 인터럽트 처리기가 읽는 `late static`이 `must-init`인지 확인해 `LinkedProgram`을 반환합니다.
