# mutual_interp

`NirModule`을 직접 실행하며 런타임에 동적 별칭·소유권 위반을 감시하는 참조 인터프리터 패키지입니다.

## 역할 및 동작
- **NIR 직접 실행(`Interpreter`)**: 스택 프레임, 전역 `static`, 힙 `Box` 슬롯과 연료 한도(`fuel`)를 두고 NIR 문장·분기·호출·꼬리 호출을 실행합니다.
- **동적 안전성 검증**: 실행 중 활성 공유/배타 대출 태그를 추적해 `DynamicAliasViolation`, `DynamicUseAfterFree`, `DynamicUninitializedRead`, `DynamicLinearLeak`을 검출합니다. 정적 검사(`mutual_check`)를 통과한 프로그램의 건전성 검증에 사용됩니다.
