# mutual

## 시작하기

```sh
cargo build --offline -p mutual
cargo run --offline -p mutual -- run examples/hello.mt
```

출력
```text
true
42
()
```

## 코드 검사

세 크레이트는 루트 `Cargo.toml`의 Clippy 규칙을 공유합니다. CI와 같은 포맷 검사, 린트, 테스트를 실행하려면 다음 명령을 사용하세요.

```sh
cargo +stable fmt --all -- --check
cargo +stable clippy --locked --workspace --all-targets --all-features -- -D warnings
cargo +stable test --locked --workspace --all-features
```
