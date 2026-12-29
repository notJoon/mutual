# tree-sitter-mutual

Mutual의 REPL과 `.mt` 파일 구문 강조에 쓰이는 [문법](grammar.js)과 [하이라이트 쿼리](queries/highlights.scm)입니다. 편집기에서는 언어 이름 `mutual`에 파일 확장자 `mt`를 연결하세요.

저장소 루트에서 다음 명령으로 터미널의 구문 강조를 확인할 수 있습니다. `NO_COLOR=1`을 설정하거나 출력을 파이프로 보내면 원문을 출력합니다.

```sh
cargo run -p mutual -- highlight examples/point.mt
```

생성된 C 파서는 저장소에 포함되어 있습니다. 문법을 수정한 뒤에는 이 디렉터리에서 Tree-sitter CLI 0.25.10으로 파서를 재생성하고 테스트하세요.

```sh
tree-sitter generate
tree-sitter test
```
