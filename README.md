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

[REPL 사용법](mutual/src/repl/README.md)
[예제 프로그램](examples/)
[언어 명세](docs/spec.md)
[Tree-sitter 문법과 구문 강조](tree-sitter-mutual/README.md)

## 개발 환경 검사

```sh
cargo +stable fmt --all -- --check
cargo +stable clippy --locked --workspace --all-targets --all-features -- -D warnings
cargo +stable test --locked --workspace --all-features
```
