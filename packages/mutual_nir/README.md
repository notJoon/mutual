# mutual_nir

`TypedModule`(TIR)을 백엔드 독립적인 제어 흐름 그래프 IR인 `NirModule`로 낮추는 패키지입니다.

## 역할 및 동작
- **RPO CFG 및 CSR 구성**: 블록을 역후위 순서(RPO)로 재배열하고 후속/선행 간선을 두 벌의 CSR로, 모듈 호출 그래프를 CSR로 구성합니다.
- **명시적 제어·수명 하강**: `?`, 스코프 끝(`scope_end`), 루프 탈출(`break`/`continue`), 반환·꼬리 호출(`return`/`become`), 소멸자 호출(`drop`), 2단계 대출 예약/활성화, 암시적 공유 대출, `Box` 해체(`box_unbox`)를 명시적 문장과 간선으로 펼칩니다.
- **장소·출처 모델**: 인덱스를 `[*]`로 접은 `Place`(접두사 겹침 판별 `overlaps`)와 뷰 지역 변수·튜플 성분별 SSA 출처 변수(`OriginVarId`)를 생성합니다.
