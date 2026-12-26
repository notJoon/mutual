# mutual_codegen

`MonoModule`을 입력받아 실행·컴파일 가능한 LLVM IR(`.ll`) 텍스트를 생성하는 코드 생성 백엔드 패키지입니다.

## 역할 및 동작
- **검증 기반 LLVM 속성 방출(`emitLlvmIr`)**: 배타 뷰 인자에 `noalias`, 모든 함수에 `nounwind`(패닉=중단), 정적 메모리 효과 분석에 따라 `memory(none)`/`memory(read)`를 부여합니다.
- **시스템 기능 낮추기**: 표준 폭 정수(`i8`/`i16`/`i32`/`i64`), 래핑/포화 산술(`@llvm.uadd.sat` 등), 휘발성 MMIO 로드/스토어(`load/store volatile`), 보장된 꼬리 호출(`musttail call`), ZST 인자/슬롯 소거, 셀 재사용 주석 및 `dyn` 증인 전역 상수를 방출합니다.
