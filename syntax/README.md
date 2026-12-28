오류 위치와 도움말을 출력한다.
```rust
fn main() {
    let src = "fn f()\n{}";
    let index = syntax::LineIndex::new(src);
    for e in syntax::parse_file(src).errors { let (l, c) = index.line_col(e.span.start()); eprintln!("{l}:{c}: {e}"); if let Some(help) = e.help() { eprintln!("help: {help}"); } }
}
```
파일의 함수 이름을 선언 순서대로 출력한다.
```rust
fn main() {
    let file = syntax::ast::SourceFile::cast(syntax::parse_file("fn f() {}\npub fn g() {}").into_result().unwrap()).unwrap();
    for item in file.items() { if let syntax::ast::Item::Fn(f) = item { println!("{}", f.name().unwrap()); } }
}
```
