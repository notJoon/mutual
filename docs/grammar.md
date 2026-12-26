# mutual 문법 (v0.1.0)

이 문서는 mutual v0.1.0의 전체 구문과, 구문만으로는 드러나지 않아 파서 다음 단계에서 검사하는 규칙을 담는다.

## 구문

```
(* mutual v0.1.0 문법
   LOWER = 소문자나 밑줄로 시작하는 이름, UPPER = 대문자로 시작하는 이름
   NL    = 줄바꿈 또는 ";" (엄격한 ASI 및 렉서 규칙은 파일 끝 참고) *)

(* 최상위 *)
file        ::= (item (NL item)*)?
item        ::= "pub"? decl
decl        ::= use | type_def | alias | trait_def | instance | func | extern_fn | const | static
use         ::= "use" name ("." name)*
alias       ::= "alias" UPPER type_params? "=" type
const       ::= name ":" type "=" expr
static      ::= "static" UPPER ":" type "=" expr
name        ::= LOWER | UPPER

(* 함수 *)
func        ::= "fn" (signature body | where_sig NL block)
extern_fn   ::= "extern" "fn" signature
signature   ::= LOWER type_params? "(" params? ")" ("->" type)? from? where?
where_sig   ::= LOWER type_params? "(" params? ")" ("->" type)? from? where
body        ::= "=" expr | block
params      ::= param ("," param)* ","?
param       ::= "mut"? LOWER ":" type
from        ::= "from" from_item ("," from_item)*
from_item   ::= "disjoint"? "*"? LOWER ("." LOWER)*
where       ::= "where" constraint ("," constraint)*
constraint  ::= LOWER ":" bounds
bounds      ::= bound ("+" bound)*
bound       ::= "?"? UPPER type_args? | arrow | "(" arrow ")"

(* 타입 *)
type        ::= arrow | view_type
arrow       ::= ("mut" | "once")? view_type "->" type
view_type   ::= ("&" ("mut" | "out")? | "*" "mut"?) view_type
              | ("dyn" | "fn") erased
              | atom_type
erased      ::= UPPER type_args?
              | "(" arrow ")"
              | "(" bound ("+" bound)+ ")"
atom_type   ::= (name ".")* name type_args?
              | "[" type (";" type_arg)? "]"
              | "(" (type ("," type)*)? ")"
type_args   ::= "<" type_arg ("," type_arg)* ">"
type_arg    ::= type | INT

type_def    ::= type_mod* "type" UPPER type_params? (fields | "=" "|"? variant ("|" variant)*)
type_mod    ::= "copy" | "linear" | "view" | "extern" | "pinned"
type_params ::= "<" type_param ("," type_param)* ">"
type_param  ::= LOWER (":" bounds)?
variant     ::= UPPER fields?
fields      ::= "(" field ("," field)* ","? ")"
field       ::= "pub"? (LOWER ":")? type

trait_def   ::= "trait" UPPER type_params? "{" (trait_item (NL trait_item)*)? "}"
trait_item  ::= "fn" signature body? | "type" UPPER (":" bounds)?
instance    ::= "instance" type_params? UPPER type_args where? "{" (inst_item (NL inst_item)*)? "}"
inst_item   ::= func | "type" UPPER "=" type

(* 문장 *)
block       ::= "{" (stmt (NL stmt)*)? "}"
stmt        ::= func | binding | assign | expr
binding     ::= pattern (":" type)? "=" expr
assign      ::= unary (":=" | "+=" | "-=" | "*=" | "/=" | "%=") expr

(* 식 *)
expr        ::= lambda | jump | cond
lambda      ::= "move"? (LOWER | "_" | "(" (lparam ("," lparam)*)? ")") "->" expr
lparam      ::= pattern (":" type)?
jump        ::= "return" expr? | "break" expr? | "continue" | "become" expr
cond        ::= and_expr ("or" and_expr)*
and_expr    ::= not_expr ("and" not_expr)*
not_expr    ::= "not" not_expr | compare
compare     ::= range (("==" | "!=" | "<" | "<=" | ">" | ">=") range)?
range       ::= bits (".." bits)?
bits        ::= shift ("&" shift)*
              | shift ("|" shift)*
              | shift ("^" shift)*
shift       ::= sum (("<<" | ">>") sum)*
sum         ::= product (("+" | "-" | "+%" | "-%" | "+|" | "-|") product)*
product     ::= unary (("*" | "/" | "%" | "*%") unary)*
unary       ::= ("-" | "&" | "*") unary | "&" ("mut" | "out") "*"* place | postfix

postfix     ::= callable | postfix "." name
callable    ::= primary
              | postfix "[" expr "]"
              | postfix "?"
              | postfix turbofish
              | callable "(" args? ")"
              | postfix "." name turbofish? "(" args? ")"
turbofish   ::= "::" type_args
place       ::= name | "(" expr ")" | place "." name | place "[" expr "]"
args        ::= expr ("," expr)* ","?
ctor        ::= (name ".")* UPPER turbofish? "(" ctor_args? ")"
ctor_args   ::= ctor_arg ("," ctor_arg)* ","?
ctor_arg    ::= (LOWER ":")? expr

primary     ::= literal | ctor | name | block | "unsafe" block
              | "(" ")" | "(" expr ("," expr)* ")" | "[" args? "]"
              | "if" cond block ("else" (block | else_if))?
              | "match" cond "{" arm (NL arm)* "}"
              | "for" pattern "in" cond block
              | "while" cond block
              | "loop" block
else_if     ::= "if" cond block ("else" (block | else_if))?
arm         ::= pattern ("if" cond)? "->" expr
literal     ::= INT | FLOAT | STRING | CHAR | "true" | "false"

(* 패턴 *)
pattern     ::= pat ("|" pat)*
pat         ::= "_" | "mut"? LOWER | literal | "&" "mut"? LOWER
              | (name ".")* UPPER ("(" pat_field ("," pat_field)* ")")?
              | "(" pat ("," pat)* ")"
pat_field   ::= (LOWER ":")? pattern | ".."

(* 렉서 및 엄격한 ASI 규칙
   1. 가장 안쪽에 열린 괄호가 "(" 또는 "["이면 줄바꿈을 무시한다.
   2. 앞 토큰이 문장을 끝낼 수 없거나 (연산자, "," "=" "->" "{" 등),
      다음 토큰이 문장을 시작할 수 없으면 ("." "->" "|" "else" "where" "from" "}" 등)
      줄바꿈을 무시한다.
   3. 엄격한 ASI: 앞 토큰이 식을 끝낼 수 있는 토큰이고 줄바꿈 바로 뒤에
      애매한 단항·후위 토큰("-" "*" "&" "(" "[")이 오면 조용히 두 문장으로
      나누지 않고 구문 오류로 거부한다.
   4. "return" 바로 뒤의 줄바꿈 다음에 식이 이어지는 경우에도 조용히 빈 return과
      고아 식으로 나누지 않고 구문 오류로 거부한다(빈 return 뒤 문장을 이어 쓰려면
      ";"를 쓰거나 블록을 닫는다).
   5. 남은 줄바꿈과 "[" 밖의 ";"는 NL이다. 연속한 NL은 하나로 합친다.
   6. 주석은 "--"부터 줄 끝까지다. *)
```

## 검사 규칙

아래 규칙은 구문으로는 드러나지 않아 파서 다음 단계에서 검사한다.

### 뷰와 빌림

1. `mut x`는 가변 바인딩에만 쓴다. 배타적 뷰는 타입, 식, 패턴 모두 `&mut`이다.
2. 선언된 매개변수나 반환 타입의 맨 바깥이 `&`일 때만 공유 빌림을 암시적으로 넣는다. 값의 타입이 이미 `&`이면 그대로 넘기고, `&mut`이면 공유로 재대여하고, 그 밖의 장소는 빌린다. 맨 바깥 타입이 아직 미정이면 표기를 요구한다.
3. 일반 함수 호출에서 매개변수가 `&mut`이면 인자에도 `&mut`을 써야 한다(`push(&mut v, 7)`). 변수가 이미 배타적 뷰여도 같으며, 이때 `&mut p`는 `&mut *p`와 같은 재대여다.
4. `.`의 필드 접근은 장소 투영이며 뷰와 `Box`를 통과한다. 원시 포인터는 통과하지 않는다. **메서드 수신자**가 `&mut`을 요구할 때, 수신자가 `mut` 바인딩이거나 `&mut` 뷰이면 배타적 빌림을 자동으로 취한다(`v.push(7)`, `u.write_byte(*b)`).
5. 비교 연산자는 피연산자를 소비하지 않고 공유 뷰로 읽는다.
6. `from *p`는 `p: &mut V`일 때 안전 코드에서 공유 뷰(`&T`)를 반환하거나 내부 소유값을 이동·교체해 돌려줄 때만 허용한다. 단순 배타 재대여(`&mut *p.r`)는 부모 뷰 `p`의 배타성도 잠그므로 출처에 `p`가 포함된다. `from disjoint *p`는 `unsafe` 구현을 가진 표준 라이브러리 분할 연산(`split_at_mut`, `IterMut::next` 등)에만 허용하며, 반환된 조각은 `p`와 충돌하되 서로 다른 조각끼리는 충돌하지 않는다.

### 패턴

7. 바인더 `x`는 이동 또는 복사, `&x`는 공유 뷰, `&mut x`는 배타적 뷰, `mut x`는 이동한 값의 가변 바인딩이다. `_`는 이동하지 않는다.
8. 공유 뷰 너머의 장소에서는 `x`로 복사만 할 수 있다. 배타적 뷰 너머에서는 이동할 수 있지만, 반환 전에 다시 채워야 한다.
9. 가드 안에서 바인더는 읽기만 할 수 있고, 이동은 가드가 성공한 뒤 확정한다.

### 바인딩과 저장

10. `=`와 `:=`가 완전히 구분되므로 **지역 이름의 섀도잉을 허용한다**(`s = step(s)` 같은 상태 전이·선형 파이프라인에 사용한다). 모듈 수준의 이름도 가릴 수 있다.
11. `:=`는 오른쪽을 먼저 평가한 뒤 옛값을 소멸시키고 저장한다. 옛값이 살아 있는 선형 값이면 오류다. 이미 이동한 자리에는 다시 저장할 수 있다.
12. `_ = 식`은 값을 버린다. 선형 값에는 쓸 수 없다.

### 타입, 제네릭, 산술

13. 제네릭 타입 매개변수와 타입 인자는 `<T>`를 쓰고, 식에서 명시적 타입 인자는 `::<T>`를 쓴다(`f::<&mut u32>(x)`, `x.collect::<Vec<u8>>()`). `[T]`와 `[T; N]`은 슬라이스·배열 타입 전용이고 `arr[i]`는 인덱싱 전용이다.
14. 표시 없는 타입은 아핀이다. `copy type`은 모든 필드가 `Copy`여야 한다. 선형 필드를 가진 타입은 `linear`로, `pinned` 필드를 가진 타입은 `pinned`로 선언해야 한다.
15. 정수는 표준 폭(`u8`, `u16`, `u32`, `u64`, `usize`, `i8`, `i16`, `i32`, `i64`, `isize`)만 지원한다. `+`, `-`, `*`는 디버그 빌드에서 트랩, 릴리스 빌드에서 랩이며 컴파일 시간 상수 평가에서 오버플로가 나면 컴파일 오류다. `+%`, `-%`, `*%`는 모든 빌드에서 랩, `+|`, `-|`는 모든 빌드에서 포화다.
16. 서로 다른 비트 연산자(`&`, `|`, `^`)를 괄호 없이 섞으면 구문 오류다(`a | b & c` 거부). 같은 연산자의 연쇄(`a | b | c`)는 허용한다.
17. `->` 바로 왼쪽의 괄호는 인자 목록이다. 튜플 인자 하나는 괄호를 두 번 쓴다.
18. `unbox`는 내장 연산이다. 비운 셀은 같은 레이아웃의 `box`가 재사용할 수 있다. `pinned` 타입에는 쓸 수 없다.

### 함수 값과 고차 함수

19. 함수 타입은 호출에 필요한 접근으로 나뉜다. `a -> b`는 공유 접근, `mut a -> b`는 배타적 접근, `once a -> b`는 소유권이 필요하다.
20. 공유 호출과 `once` 호출은 `f(x)`다(`once`는 `f`를 소비한다). **배타 호출(`mut a -> b`)도 `f`가 `mut` 바인딩이거나 `&mut` 뷰이면 `f(x)`로 호출하며 배타적 빌림을 자동으로 취한다.**
21. 람다의 종류는 본문이 정한다. 캡처를 읽기만 하면 공유, 캡처에 `&mut`이나 `:=`를 쓰면 배타, 캡처한 값을 이동하면 `once`다. 공유 람다는 세 자리 모두에, 배타 람다는 `mut`과 `once` 자리에 맞는다.
22. 불변 `Copy` 바인딩은 복사로 캡처한다. 그 밖의 바인딩은 본문이 쓰는 가장 약한 접근(공유 뷰, 배타적 뷰, 이동)으로 캡처한다. `move` 람다는 모두 값으로 캡처한다.
23. 다형 클로저를 단형화로 받는 고차 함수는 `<a, f: mut &a -> ()>`처럼 타입 변수를 명시적으로 양화한다. 매개변수의 맨 화살표 타입을 암묵적 불투명 제네릭으로 변환하지 않는다. 화살표 경계를 `+`로 다른 경계와 결합할 때는 괄호로 감싼다(`(once &mut t -> r) + Send`).
24. `fn (a -> b)`는 캡처 없는 코드 포인터이고 `Copy`, `Escape`다. `dyn (a -> b)`는 뷰나 `Box` 뒤에서 쓰는 동적 호출 대상이다. 둘 다 서명에 적힌 `from` 계약이 요약의 상한이다.

### 선언과 공개 경계

25. 모든 함수 선언(최상위, `pub`, `extern`, 트레이트 메서드, 인스턴스, 지역 함수)은 `fn` 키워드를 반드시 쓴다.
26. 이름 붙은 인자(`Point(x: 1, y: 2)`)는 구조체·배리언트 생성자에서만 허용하고 일반 함수 호출에서는 거부한다.
27. `static`은 불변 전역만 허용하며 타입은 `Share`여야 하고 초기화 식이 필수다. 공유 가변 상태는 `IrqLock<T>`, `Mutex<T>`, `Atomic<T>`으로 감싼다.
28. `extern fn`은 본문 없는 C ABI 함수이고 호출은 `unsafe`다.
29. **공개 경계 단일 규칙:** 비공개 함수는 본문에서 3성분 요약(`ret`, `flow`, `init`)을 정밀 추론한다. 반면 `pub fn`, `trait` 메서드, `dyn`, `fn` 포인터, `extern fn`은 호출자에게 서명에 선언된 `from` 계약만 노출하며, `from`을 생략하면 관련된 모든 뷰 슬롯이라는 보수적 상한을 적용한다. `pub fn` 본문은 선언된 `from` 상한을 넘길 수 없고, `pub fn`의 `from` 절은 비공개 구조체 필드를 참조할 수 없다.

### v0.2.0+ 연기 항목

다음 구문은 v0.1.0 문법에 포함하지 않는다.

- 구조적 동시성, 취소, 세션 타입(`suspend`, `wait`, `join`, `scope`, `parallel scope`, `spawn`, `race`, `all`, `on cancel`, `Session`, `Protocol`, `Dual`) — v0.2.0 로드맵([concurrent.md](concurrent.md))
- 임의 랭크 다형성(`for a. T`)과 스콜렘화
- `defer`와 `errdefer`
- `static mut`, `late static`, `uses`, 고정 효과 비트와 `@no(...)`·`@interrupt(...)`
- 임의 폭 정수(`u3`, `i12`)와 `packed` 비트필드
