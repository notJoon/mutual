# 변경 이력

이 문서는 [Keep a Changelog 1.1.0](https://keepachangelog.com/ko/1.1.0/) 형식을 따르며, 버전은 [Semantic Versioning](https://semver.org/lang/ko/)을 따릅니다.

## [Unreleased]

### Added

#### 언어와 실행

- `syntax` 파서는 공백과 주석을 포함한 원문을 구문 트리에 보존합니다.
- `infer`는 임의 랭크 다형성을 지원하는 양방향 타입 추론기로, `forall` 함수를 인자로 받는 코드도 검사합니다.
- 부호 있는 정수와 부호 없는 정수에 대해 오버플로를 검사하며, 순환 연산과 포화 연산도 지원합니다.
- `struct`, 튜플, `enum`으로 값을 구성하고, `impl`로 메서드를 정의하고, `Box`로 재귀 타입을 표현합니다.
- `match`는 중첩 패턴과 가드를 지원하며, 빠진 경우가 있으면 패턴 예시를 표시합니다.
- `while`과 `loop` 반복문, 재귀 호출, 주변 변수를 캡처하는 람다 클로저를 지원합니다.
- 타입 검사를 마친 코드를 레지스터 바이트코드로 컴파일해 가상 머신에서 실행합니다.

#### 명령줄과 REPL

- `mutual check`는 파일의 구문과 타입을 검사합니다. `mutual run`은 검사 후 `main`을 실행합니다.
- `mutual highlight`는 터미널에서 파일의 구문을 강조합니다. `mutual repl`은 대화형 세션을 시작합니다.
- REPL은 여러 줄 입력, 자동 들여쓰기, 구문 강조를 지원합니다. `:cancel`로 작성 중인 입력을 취소합니다.
- `:load`로 파일을 전환하면 첫 파일을 불러오기 전의 상태를 유지하고 이전 파일에서 작업한 내용을 교체합니다.
- `clear`는 바인딩을 유지한 채 화면을 지웁니다. `exit`와 `:quit`은 세션을 종료합니다.
- 선언은 한 번만 검사합니다. VM은 바인딩과 값을 유지하며 새 문장만 실행합니다. 입력이 실패하면 직전 세션 상태를 유지합니다.
- 오류 위치는 입력이나 파일을 기준으로 표시합니다. 줄과 열, 해당 소스 줄과 밑줄로 오류 범위를 보여 줍니다.

#### 라이브러리 API

- `mutual::check`로 소스를 검사하고 `mutual::eval`로 검사한 프로그램을 실행합니다.
- `mutual::eval_submission`은 주어진 선언을 바탕으로 문장을 실행합니다. 실패하면 원문과 진단을 담은 `mutual::Rejected`를 반환합니다.
- `mutual::ReplSession`은 단일 스레드에서 대화형 세션을 유지합니다. `infer::Session`은 선언과 문장을 증분 검사합니다.
- `syntax::parse_file`, `syntax::parse_submission`, `syntax::parse_statements`로 파일, REPL 입력, 문장 목록을 파싱합니다. `syntax::rebase`로 구문 트리의 시작 위치를 조정합니다.

#### 도구와 문서

- `tree-sitter-mutual`은 편집기와 REPL이 공유하는 문법과 구문 강조 쿼리를 제공합니다.
- `formal/`의 Lean 4 모델은 뷰의 접근 모드를 반영하고, 접근 범위(footprint) 요약을 이용한 호출 판정의 건전성을 증명합니다.
- `tools/rankn-oracle/`의 차등 테스트는 생성한 항을 논문 프로토타입([출처](tools/rankn-oracle/CITATION.md))과 mutual에 함께 넣어 타입 판정을 비교합니다.
- [언어 명세](docs/spec.md), [잠정 문법](docs/grammar.md), [REPL 사용법](mutual/src/repl/README.md), [예제 프로그램](examples/)을 제공합니다.

### Changed

- `mutual run`은 파이프와 파일에도 `print`를 호출할 때마다 한 줄씩 출력하며, 끊긴 파이프를 포함한 쓰기 오류를 해당 `print` 위치에서 보고하고 종료 코드 3으로 끝납니다.
- 불변 바인딩은 선언된 `forall` 타입을 그대로 보존하고, 변수를 사용할 때 인스턴스화합니다. 블록의 꼬리 식을 거쳐도 보존되고, `if`·`match`는 모든 분기가 다형일 때만 보존합니다. 그 밖에는 분기들을 단형으로 합치며, 판정은 분기 순서와 무관합니다.
- `mut` 바인딩은 첫 값의 타입을 단형으로 고정합니다. 다형 칸이 필요하면 `mut x: forall a. a -> a`처럼 선언하거나 `mut x = (e : forall a. a -> a)`처럼 초기값에 주석을 붙입니다.
- 타입 변수는 단형 타입으로만 인스턴스화합니다. 다형 타입으로 채우는 impredicative 인스턴스화는 하지 않습니다.
- 명목 타입의 타입 인자에는 `forall`을 쓸 수 없습니다. 생성자의 필드와 페이로드에는 계속 쓸 수 있습니다.

### Fixed

- 안쪽 `forall`이 묶은 타입 변수까지 치환해, 잘못된 타입의 값이 검사를 통과하던 문제를 고쳤습니다.
- 튜플을 거쳐 타입 변수가 다형 타입으로 채워지고, 판정이 인자 순서에 따라 달라지던 문제를 고쳤습니다.
- `forall` 주석이 붙은 블록 안의 `return`으로 타입 변수가 범위를 벗어나던 문제를 고쳤습니다.
- 추론 위치의 튜플에 고계 함수를 담으면 거부되던 문제를 고쳤습니다.

[Unreleased]: https://github.com/notJoon/mutual/commits/main
