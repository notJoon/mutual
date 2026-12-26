# mutual_base

`mutual` 컴파일러 전 계층이 공유하는 기반 자료구조와 그래프 알고리즘 패키지입니다.

## 역할 및 동작
- **소스 위치·심볼·진단**: `Span`/`SourceMap`으로 파일·줄·열을 추적하고, `Interner`로 식별자를 `SymbolId`로 인터닝하며, `DiagnosticBag`으로 단계별 오류를 수집·포맷합니다.
- **비트셋·행렬**: 대입 검사기용 64비트 워드 기반 `BitSet`과 `DenseBitMatrix`를 제공합니다.
- **그래프·CSR**: `Csr(T)`로 희소 그래프를 표현하고, `tarjanScc`(하향/상향 위상 순서 SCC 분해)와 `computeRpo`(역후위 순서 블록 정렬)를 수행합니다.
