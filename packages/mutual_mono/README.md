# mutual_mono

검증 완료된 `CheckedNirModule`을 받아 단형화, 메모리 레이아웃 계산, `dyn` 증인 테이블 생성을 수행해 `MonoModule`을 만드는 패키지입니다.

## 역할 및 동작
- **타입 레이아웃 계산**: 일반 `struct`(정렬 내림차순 필드 재배치), `extern struct`(C ABI 순서 유지), `packed struct(uN)`(비트 오프셋·폭 계산), 크기 0 능력 토큰(`is_zst`)을 계산합니다.
- **단형화 및 ABI 메타데이터**: `CheckedNirModule`의 요약으로부터 배타 뷰 인자의 `noalias` 여부, 순수/읽기 전용 속성, ZST 소거 대상, 셀 재사용 지점을 `MonoFn`에 기록합니다.
- **증인 테이블**: `dyn for<T>` 및 다형 함수 포인터용 `(size, align, move, drop)` 증인 테이블을 생성합니다.
