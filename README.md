# mutual

## 시작하기

실행 방법

```sh
cargo run -p mutual -- run examples/hello.mt
```

REPL 실행

```sh
cargo run -p mutual -- repl
```

코드 포맷 (`rustfmt` 스타일: 4칸 들여쓰기, 100자 너비)

```sh
cargo run -p mutual -- fmt examples/hello.mt
cargo run -p mutual -- fmt --check examples/hello.mt
```

[REPL 사용법](mutual/src/repl/README.md)
[소유권과 이동](docs/ownership.md) · [소유권 규칙 참조](docs/ownership-reference.md)
[예제 프로그램](examples/)
[언어 명세](docs/spec.md)
[Tree-sitter 문법과 구문 강조](tree-sitter-mutual/README.md)

라이브러리 API 문서(`mutual`, `infer`, `syntax`)

```sh
cargo doc --workspace --no-deps --open
```

## 개발 환경 검사

```sh
cargo +stable fmt --all -- --check
cargo +stable clippy --locked --workspace --all-targets --all-features -- -D warnings
cargo +stable test --locked --workspace --all-features
```
