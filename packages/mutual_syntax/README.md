# mutual_syntax

`.mt` 소스 코드를 토큰화하고 구문 분석해 `Ast`를 생성하는 프론트엔드 패키지입니다.

## 역할 및 동작
- **렉서(`Lexer`)**: 키워드(`view`, `linear`, `pinned`, `extern`, `packed`, `late`, `from`, `uses`, `defer`, `errdefer`, `become` 등)와 연산자(`+%`, `+|`, `-%`, `-|`, `*%`, `?` 등), 주석·리터럴을 토큰 스트림으로 변환합니다.
- **파서(`parseSource`)**: 재귀 하강 + 우선순위 클라이밍으로 선언·타입 표현식(`impl/dyn for<T>`, `&out T`, `for<T> fn` 등)·표현식·패턴을 파싱해 인덱스 기반 `Ast`를 만듭니다.
