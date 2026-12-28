# mutual 문법 (v0.1.0)

이 문서는 mutual v0.1.0의 전체 구문과, 구문만으로는 드러나지 않아 파서 다음 단계에서 검사하는 규칙을 담는다.

## 구문

```
(* mutual v0.1.0 문법
   LOWER = 소문자나 밑줄로 시작하는 이름, UPPER = 대문자로 시작하는 이름
   NL    = 줄바꿈 또는 ";" (엄격한 ASI 및 렉서 규칙은 파일 끝 참고) *)

(* 최상위 *)
file        ::= (item (NL item)*)?
item        ::= "pub"? decl | inherent_impl
inherent_impl ::= "impl" type_params? UPPER type_args? where? "{" (impl_item (NL impl_item)*)? "}"
impl_item   ::= "pub"? func
decl        ::= struct_def | enum_def | alias | trait_def | trait_impl | func | extern_fn | const | static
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
params      ::= receiver ("," param)* ","? | param ("," param)* ","?
receiver    ::= "&" "mut"? "self" | "mut"? "self"
param       ::= "mut"? LOWER ":" ("&" "out")? type
from        ::= "from" from_item ("," from_item)*
from_item   ::= "disjoint"? "*"? ("self" | LOWER) ("." LOWER)*
where       ::= "where" constraint ("," constraint)*
constraint  ::= (LOWER | "Self") ":" bounds
bounds      ::= bound ("+" bound)*
bound       ::= "?"? UPPER type_args? | arrow | "(" arrow ")"
arrow       ::= ("mut" | "once")? (aparam | "(" (aparam ("," aparam)*)? ")") "->" type
aparam      ::= ("&" "out")? type

(* 타입 *)
type        ::= ("&" "mut"? | "*" "mut"?) type
              | ("dyn" | "fn") erased
              | atom_type
erased      ::= "(" arrow ")"
              | "(" bound ("+" bound)+ ")"
atom_type   ::= name type_args? | "Self"
              | "[" type (";" type_arg)? "]"
              | "(" (type ("," type)*)? ")"
type_args   ::= "<" type_arg ("," type_arg)* ">"
type_arg    ::= type | INT

struct_def  ::= type_mod* "struct" UPPER type_params? "{" (sfield (sep sfield)* sep?)? "}"
sfield      ::= "pub"? LOWER ":" type
enum_def    ::= type_mod* "enum" UPPER type_params? "{" variant (sep variant)* sep? "}"
variant     ::= UPPER ("(" vfield ("," vfield)* ","? ")")?
vfield      ::= (LOWER ":")? type
sep         ::= "," | NL    (* 여기서 NL은 줄바꿈만 허용한다 *)
type_mod    ::= "copy" | "linear" | "view" | "extern"
type_params ::= "<" type_param ("," type_param)* ">"
type_param  ::= LOWER (":" bounds)?

trait_def   ::= "trait" UPPER type_params? where? "{" (trait_item (NL trait_item)*)? "}"
trait_item  ::= "fn" signature body?
trait_impl  ::= "impl" type_params? UPPER type_args? "for" type where? "{" (func (NL func)*)? "}"

(* 문장 *)
block       ::= "{" (stmt (NL stmt)*)? "}"
stmt        ::= func | binding | assign | expr
binding     ::= pattern (":" type)? "=" expr
              | "mut" LOWER ":" type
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
place       ::= name | "self" | "(" expr ")" | place "." name | place "[" expr "]"
args        ::= expr ("," expr)* ","?
ctor        ::= ((name ".")* UPPER | "Self" ("." UPPER)?) turbofish? "(" ctor_args? ")"
ctor_args   ::= ctor_arg ("," ctor_arg)* ","?
ctor_arg    ::= (LOWER ":")? expr

primary     ::= literal | ctor | name | "self" | "Self" "." LOWER | block | "unsafe" block
              | "(" ")" | "(" expr ("," expr)* ")" | "[" args? "]"
              | "[" expr ";" INT "]"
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
pat         ::= "_" | "mut"? LOWER | "-"? literal | "&" "mut"? LOWER
              | ((name ".")* UPPER | "Self" ("." UPPER)?) ("(" pat_field ("," pat_field)* ")")?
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
3. 일반 함수 호출에서 매개변수가 `&mut`이면 인자에도 `&mut`을 써야 한다(`push(&mut v, 7)`). 변수가 이미 배타적 뷰여도 같다. 이때 `&mut p`는 매개변수 타입이 `&mut T`이면 재대여 `&mut *p`이고, `&mut &mut T`이면 `p` 자체의 배타 빌림이다. 타입 변수 자리에서는 재대여가 기본이다.
4. `.`의 필드 접근은 장소 투영이며 뷰와 `Box`를 통과한다(`b.f`와 `(*b).f`는 같은 장소다). 원시 포인터는 통과하지 않는다. 경로 호출 `T.f(..)`는 규칙 3을 따른다. 명시한 타입 인자는 블록 매개변수 다음에 함수 매개변수 순서로 쓴다. 값 인자와 명시한 타입 인자가 없는 `x.len()`은 수신자의 정적 타입에서 `&`, `&mut`, `Box`를 모두 벗긴 결과가 배열, 슬라이스, `str`이면 어느 단계의 `impl T` 항목이나 트레이트 메서드보다 내장 길이 연산이 우선한다. 결과는 `usize`이며 배열과 슬라이스는 원소 수, `str`은 UTF-8 바이트 수다. 제네릭 본문을 검사할 때의 선택은 단형화 뒤에도 유지한다. 그 밖의 점 호출 `x.f(..)`은 수신자가 있는 `impl T` 항목과 인스턴스나 경계가 있는 트레이트 메서드를 찾는다. 일반 함수는 제외한다. 수신자 타입에서 시작해 뷰와 `Box`를 한 겹씩 벗기며 전체 인자와 경계가 맞는 첫 단계에서 고른다. 여럿이면 오류이며 `T.f(..)`나 `f(..)`로 구별한다. 값 수신자는 뷰를 벗기면 `Copy`여야 하고 `Box`를 벗길 수 없다. `&self`와 `&mut self`에는 자동 빌림을 넣으며 배타 빌림에는 쓰기 가능한 장소가 필요하다. 두 단계 빌림은 자동으로 빌린 수신자에만 적용한다.
5. 인자는 왼쪽에서 오른쪽으로 평가하고 값 인자는 그 자리에서 이동한다. 인자로 넘긴 뷰는 호출 시점의 접근이다.
6. 임시값은 문장 끝에서 생성 역순으로 소멸한다. `if`/`while` 조건의 임시값은 본문에 들어가기 전에 끝나고, `match` 대상과 `for` 반복 대상의 임시값은 그 구문이 끝날 때까지 산다.
7. `from p`는 `p`가 가리키는 장소를, `from *p`는 `p`가 가리키는 값이 품은 뷰들의 내용만을 뜻한다. `p: &mut V`에서 배타 재대여(`&mut **p`)는 `p`도 잠그므로 `from *p`만으로는 반환할 수 없다.
8. `from disjoint p`는 `p`가 가리키는 장소를 겹치지 않는 조각으로 나눈다(`split_at_mut`). 조각끼리는 충돌하지 않고 부모와는 충돌한다. `from disjoint *p`는 호출자에게 `from *p`와 같고, 본문이 내용에서 겹치지 않는 배타 조각을 떼어 낸다는 신뢰 계약이다(`IterMut::next`). 둘 다 `unsafe` 구현을 가진 함수에만 쓴다. 인스턴스의 `from`은 트레이트의 `from`보다 좁을 수만 있고 `disjoint`를 뗄 수 없다.
9. `static`에 뿌리를 둔 공유 빌림은 대출을 만들지 않으며 어떤 `from` 계약에서도 반환할 수 있다.

### 패턴

10. 바인더 `x`는 이동 또는 복사, `&x`는 공유 뷰, `&mut x`는 배타적 뷰, `mut x`는 이동한 값의 가변 바인딩이다. `_`는 이동하지 않는다.
11. 어떤 갈래에 `Copy`가 아닌 이동 바인더가 있으면 그 `match`나 구조 분해는 대상 전체를 소비한다. 묶이지 않은 성분은 `Discard`이면 소멸하고 아니면 오류다. 이동 바인더와 `&`/`&mut` 바인더를 한 패턴에 섞을 수 없다.
12. 공유 뷰 너머와 인덱스 너머에서는 `x`로 복사만 할 수 있다. 이동은 다시 대입되지 않는 `&mut` 매개변수 바로 아래의 필드 경로에서만 되고, 반환과 `become` 전에 다시 채워야 한다.
13. 가드 안에서 바인더는 읽기만 할 수 있고, 이동은 가드가 성공한 뒤 확정한다.
14. `=`의 패턴과 `for`·람다 매개변수의 패턴은 반박 불가여야 한다. `match`는 빠짐없어야 하고, 가드가 붙은 갈래는 아무것도 덮지 않으며, 정수와 `char`는 `_`가 필요하다.
15. `|` 패턴의 모든 대안은 같은 이름을 같은 타입, 같은 가변성, 같은 바인딩 방식으로 묶어야 한다.
16. 구조체와 배리언트의 생성자 식과 패턴은 괄호를 쓴다. 이름형(`T(f: e)`, `T(f: p)`)과 위치형(`T(e)`, `T(p)`)을 한 식이나 패턴에 섞을 수 없다. 필드 이름 축약은 없다. `linear` 타입과 비공개 필드가 있는 타입의 생성자 식과 패턴은 정의 모듈 안에서만 쓴다.

### 바인딩과 저장

17. `=`와 `:=`가 완전히 구분되므로 **지역 이름의 섀도잉을 허용한다**(`s = step(s)` 같은 상태 전이·선형 파이프라인에 사용한다). 모듈 수준의 이름도 가릴 수 있다.
18. `:=`는 오른쪽을 먼저 평가한 뒤 옛값을 소멸시키고 저장한다. 옛값이 살아 있는 선형 값이면 오류다. 이미 이동한 자리에는 다시 저장할 수 있다.
19. `_ = 식`에서 식이 장소이면 아무 일도 하지 않고, 계산 결과이면 임시값이 문장 끝에서 소멸한다. 선형 값은 이것으로 버릴 수 없다.
20. `mut x: T`는 초기화하지 않은 자리를 만든다. `:=`나 `&out`으로 채우기 전에는 쓸 수 없다.
21. `&out self`는 없다. 초기화 함수는 `fn init(dst: &out Self)`로 선언하고 `T.init(&out x)`로 호출한다. `&out`은 타입이 아니라 매개변수 방식이다. 함수·람다·화살표 경계의 매개변수 맨 바깥에만 쓴다. 호출부 `f(&out π)`의 `π`에는 인덱스가 없어야 한다. `π`가 이미 값을 쥐고 있으면 호출 직전에 소멸시키고, 그 값이 선형이거나 경로에 따라 초기화 여부가 갈리면 오류다. `&out` 매개변수는 묶거나 반환하거나 캡처할 수 없고 반환 전에 완전히 초기화해야 한다.

### 타입, 제네릭, 산술

22. 제네릭 타입 매개변수와 타입 인자는 `<T>`를 쓰고, 식에서 명시적 타입 인자는 `::<T>`를 쓴다(`f::<u32>(x)`, `x.collect::<Box<u8>>()`). `[T]`와 `[T; N]`은 슬라이스·배열 타입 전용이고 `arr[i]`는 인덱싱 전용이다.
23. 곱 타입은 `struct`, 합 타입은 `enum`으로 선언한다. 구조체는 필드마다 이름을 붙이고 빈 구조체(`struct Tok {}`)도 허용한다. 열거형에는 배리언트가 하나 이상 있어야 한다. 한 배리언트의 필드는 모두 이름형이거나 모두 위치형이며 `pub`을 붙일 수 없다. `extern`은 구조체에만 붙인다. 표시 없는 타입은 아핀이다. `copy struct`와 `copy enum`은 모든 필드가 `Copy`여야 한다. 타입 인자가 모두 그 속성을 가진다고 가정해도 필드가 `Discard`/`Escape`가 아니면 각각 `linear`/`view`로 선언해야 한다. `copy linear`와 수식어의 반복은 오류다.
24. 타입 변수의 기본 경계는 `Discard + Escape`이고 `?Discard`, `?Escape`로 푼다. 화살표 경계가 걸린 변수와 `dyn`의 기본은 `Discard`이고 저장하려면 `+ Escape`를 적는다. `Copy`는 적어야 가진다.
25. 같은 파일에서 타입, 배리언트, `static`의 대문자 이름은 서로 중복될 수 없다. `[T]`, `str`, `dyn`은 `&`, `&mut`, `Box`, 원시 포인터 뒤에서만 쓴다. 타입이 자기 자신을 값으로 품으면 오류다. 문자열 리터럴은 `static` UTF-8 바이트를 가리키는 `&str`이다. `str`은 인덱싱할 수 없고, `s.len()`은 바이트 길이, `bytes(s)`는 같은 바이트를 `&[u8]`로 본다.
26. 정수는 표준 폭(`u8`, `u16`, `u32`, `u64`, `usize`, `i8`, `i16`, `i32`, `i64`, `isize`)만 지원한다. 리터럴의 타입은 단일화로 정해지고 기본 타입이 없다. 리터럴만으로 초기화한 바인딩은 이후 사용이 타입을 정할 수 있고, 함수 끝까지 정해지지 않으면 주석을 요구하는 오류다. 암묵적 변환과 캐스트가 없다. 정수 사이의 변환은 내장 함수로만 한다: `widen(x)`는 모든 대상에서 값을 잃지 않을 때만 허용하고(`usize`/`isize`는 32~64비트로 본다), `narrow(x)`는 범위를 검사해 `Option`을 돌려주고, `wrap(x)`는 대상 폭으로 잘라 재해석한다. 결과 타입은 단일화로 정해지며, 정해지지 않으면 오류다. 같은 이름의 항목을 정의하면 내장 함수를 가린다. 내장 길이 연산(규칙 4)에는 독립된 이름이 없으므로 `len(x)`로 호출할 수 없다. 정수 토큰 바로 앞의 `-`는 음수 리터럴이고, 그 밖의 단항 `-`는 부호 있는 타입에만 쓴다. `+`, `-`, `*`는 디버그 빌드에서 트랩, 릴리스 빌드에서 랩이며 컴파일 시간 상수 평가에서 오버플로가 나면 컴파일 오류다. `+%`, `-%`, `*%`는 모든 빌드에서 랩, `+|`, `-|`는 모든 빌드에서 포화다.
27. 산술·비트·시프트 연산자는 두 피연산자가 같은 정수 타입이어야 하고 타입 변수에는 쓸 수 없다. `==`, `!=`는 `Eq`, `<`, `<=`, `>`, `>=`는 `Ord`의 메서드 호출이며 피연산자를 소비하지 않고 공유 뷰로 읽는다. `Ord`는 `Eq`를 포함한다. 지금 두 경계는 정수, `bool`, `char`에만 성립하고(`Eq`는 `()`와 원시 포인터도), 사용자 정의 트레이트 구현은 세지 않는다.
28. 서로 다른 비트 연산자(`&`, `|`, `^`)를 괄호 없이 섞으면 구문 오류다(`a | b & c` 거부). 같은 연산자의 연쇄(`a | b | c`)는 허용한다.
29. `unbox`는 내장 연산이다. 비운 셀은 같은 레이아웃의 `box`가 재사용할 수 있다. `*b`로는 `Copy` 읽기, 쓰기, 빌림만 할 수 있고 내용을 이동할 수 없다.
30. `loop`의 타입은 `break`가 넘기는 값의 타입이다. `break 식`은 `loop` 안에서만 쓴다. 루프 밖의 `break`/`continue`는 오류이고, 람다 안에서 바깥 루프를 벗어날 수 없다. `return`과 `?`는 가장 안쪽의 함수나 람다를 대상으로 한다. `?`는 `Some(x)`와 `Ok(x)`에서 `x`를 꺼내고, `None`과 `Err(e)`에서는 각각 `None`과 `Err(e)`를 즉시 반환한다. 반환형은 같은 종류의 `Option` 또는 `Result`여야 하고 오류 타입은 같아야 한다. 성공 타입은 달라도 된다.
31. `for`는 `&[T]`, `&[T; N]`(원소 `&T`), 그 `&mut` 꼴(원소 `&mut T`), 같은 정수 타입의 반열린 범위 `a..b`만 돈다. 반복 대상이나 양 끝은 한 번만 평가하며 암시적 빌림을 넣지 않는다. 패턴은 반박 불가여야 하고 본문은 `()`으로 검사한다. `[x; N]`은 `x`를 한 번 평가해 `N`칸에 복사한다. `x`는 `Copy`여야 하고 `N`은 정수 리터럴이다.

### 함수 값과 고차 함수

32. 화살표는 경계다. 타입 자리에 맨 화살표를 쓸 수 없다. `a -> b`는 공유 접근, `mut a -> b`는 배타적 접근, `once a -> b`는 소유권이 필요하다. `->` 바로 왼쪽의 괄호는 인자 목록이고, 튜플 인자 하나는 괄호를 두 번 쓴다.
33. 공유 호출과 `once` 호출은 `f(x)`다(`once`는 `f`를 소비한다). **배타 호출(`mut a -> b`)도 `f`가 `mut` 바인딩이거나 `&mut` 뷰이면 `f(x)`로 호출하며 배타적 빌림을 자동으로 취한다.**
34. 람다의 종류는 본문이 정한다. 캡처를 읽기만 하면 공유, 캡처에 `&mut`이나 `:=`를 쓰면 배타, 캡처한 값을 이동하면 `once`다. 공유 람다는 세 자리 모두에, 배타 람다는 `mut`과 `once` 자리에 맞는다.
35. 불변 `Copy` 바인딩은 복사로 캡처한다. 그 밖의 바인딩은 본문이 쓰는 가장 약한 접근(공유 뷰, 배타적 뷰, 이동)으로 캡처한다. `move` 람다는 모두 값으로 캡처한다.
36. `Discard`가 아닌 값을 캡처한 람다는 `once`이고 본문이 모든 정상 탈출에서 그 캡처를 소비해야 한다. 그런 람다는 `?Discard`를 푼 경계로만 넘길 수 있고 `dyn`에 담을 수 없다.
37. 람다는 뷰 종류 변수를 `&mut`로 캡처할 수 없고, 캡처한 뷰 종류 변수에 저장할 수 없으며, 쓰기 가능한 뷰 내용을 가진 값을 캡처할 수 없다. 화살표 경계·`dyn`·`fn` 자리에 놓이는 람다에서는 매개변수에서 나온 대출이 본문 밖에서 선언된 것에 닿을 수 없고, 반환값이 환경 자체의 저장소를 빌릴 수 없다.
38. 다형 클로저를 단형화로 받는 고차 함수는 `<a, f: mut &a -> ()>`처럼 타입 변수를 명시적으로 양화한다. 화살표 경계를 `+`로 다른 경계와 결합할 때는 괄호로 감싼다(`(once &mut t -> r) + Escape`).
39. `fn (a -> b)`는 캡처 없는 코드 포인터이고 `Copy`, `Escape`다. `T.f`를 포함한 이름 있는 함수를 값으로 쓰면 이 타입이다. `dyn (a -> b)`는 뷰나 `Box` 뒤에서 쓰는 동적 호출 대상이다. 여러 경계를 적은 `dyn`에도 화살표 경계가 있어야 한다. 둘을 통한 호출은 불투명 호출 규칙을 따른다.
40. 점 호출의 자동 수신자 빌림도 인자로 센다. `become`의 대상은 정적으로 정해진 함수나 `fn` 포인터다. 반환 타입이 같아야 하고, 인자가 지역 값이나 임시값을 빌릴 수 없으며, 선형 지역 값이 남아 있으면 안 된다.

### 구현 블록과 트레이트

- `impl T`는 같은 파일에서 정의한 구조체와 열거형에만 붙인다. 별칭과 기본 타입은 허용하지 않는다. 여러 블록을 둘 수 있고 타입별로 항목 이름이 유일해야 한다. `impl<t> W<t>`의 인자는 서로 다른 타입 변수여야 한다. 블록의 `where`는 모든 항목에 적용한다. 공개 여부는 항목마다 정한다.
- `Self`는 블록의 타입, 트레이트의 주체 또는 인스턴스의 `for` 뒤 타입이다. 값으로 쓸 수 없다. 구조체는 `Self(..)`, 열거형은 `Self.V(..)`로 만들거나 분해한다. 블록 안에서도 항목은 `Self.f`나 `self.f(..)`로 부른다.
- 수신자는 구현 블록·트레이트·인스턴스의 직접 항목에서 첫 매개변수로만 쓴다. `self`, `mut self`, `&self`, `&mut self`는 각각 값, 가변 값, 공유 뷰, 배타 뷰다. `self: T`와 재바인딩은 금지한다. `mut self`에는 저장할 수 있다. 캡처는 규칙 35–37을 따른다.

41. 트레이트 구현은 `impl Trait for T`로 쓴다. 블록에만 `pub`을 붙일 수 있다. 트레이트의 주체는 암시적 `Self`이고 명시한 매개변수는 추가 인자다. `a: T<b>`는 `T(a, b)`다. 기본 경계는 규칙 24를 따르며 `where Self: ?Discard`나 `?Escape`로 완화한다. `impl T<b> for a`에서 `a`가 크기 없는 `[t]`나 `str`이면 값 수신자를 쓸 수 없다.
42. 한 파일이 한 모듈이다. 최상위 함수·상수와 트레이트 메서드는 값 이름공간을 공유한다. 중복은 오류다. `impl T` 항목은 타입 아래에만 있다. 내장 길이 연산에는 독립된 이름이 없다. `len(x)`는 사용자 정의 값만 찾으며 없으면 이름 해석 오류다.
43. 두 인스턴스의 머리가 경계를 무시하고 단일화되면 겹침 오류다. 인스턴스는 트레이트나 `for` 뒤 타입의 머리가 같은 패키지에서 선언됐을 때만 쓸 수 있다.
44. `Copy`, `Discard`, `Escape`와 화살표 경계는 `impl`로 구현할 수 없다.
45. 인스턴스의 메서드 서명은 트레이트의 `Self`와 타입 매개변수를 치환한 결과와 수신자 형태까지 같아야 한다. 기본 구현이 없는 메서드는 모두 정의하고 선언에 없는 메서드는 추가할 수 없다. 본문의 `ret`과 `flow`는 선언 계약 안에 있어야 하며, 선언에 없는 자기 저장소에서 자기 내용으로의 흐름도 금지한다.
46. 연관 타입 선언·정의, `a.Item`, `where a.Item: Escape`는 v0.2로 미룬다.

### 선언과 공개 경계

47. 모든 함수 선언(최상위, `pub`, `extern`, `impl T` 항목, 트레이트 메서드, 인스턴스, 지역 함수)은 `fn` 키워드를 반드시 쓴다.
48. 이름 붙은 인자(`Point(x: 1, y: 2)`)는 구조체·배리언트 생성자에서만 허용하고 일반 함수 호출에서는 거부한다.
49. `static`은 불변이며 정수(음수 포함) 또는 불리언 리터럴로 초기화한다. `static`에서 이동하거나 `&mut`로 빌리거나 저장할 수 없다.
50. `extern fn`은 본문 없는 C ABI 함수이고 호출은 `unsafe`다. 원시 포인터에서 만든 뷰를 반환하는 함수는 `from` 절이 필수다.
51. **공개 경계 단일 규칙:** 비공개 함수는 본문에서 2성분 요약(`ret`, `flow`)을 정밀 추론한다. `impl` 안팎의 `pub fn`, 모든 호출 방식의 `trait` 메서드, `dyn`, `fn` 포인터, `extern fn`은 호출자에게 서명만 노출한다. `from`을 생략하면 뷰 종류 매개변수의 모든 슬롯이 상한이고, `flow`는 서로 다른 매개변수 사이의 흐름만 기본값에 있다(자기 흐름 제외). 공개 경계의 본문은 이 계약을 넘길 수 없다. `impl T` 안의 `pub fn`은 `from` 경로에서 필드의 소유자가 `T`인 단계에 비공개 필드를 쓸 수 있다. 그 이름은 공개 계약에 포함된다. 그 밖의 단계와 `impl` 밖의 `pub fn`은 `pub` 타입의 `pub` 필드만 가리킬 수 있다.

**V1. 필드 가시성.** 표시가 없는 필드는 비공개이며 같은 파일에서 보인다. `pub` 필드는 v0.2부터 다른 모듈에서도 보인다. v0.1은 공개 함수의 `from`에서만 필드 가시성을 검사한다.

### v0.2.0+ 연기 항목

다음 구문은 v0.1.0 문법에 포함하지 않는다. 아래 첫 세 항목은 `unsupported_feature`로 진단한다.

- `Send`, `Share`, `IrqLock`, `Mutex`, `Atomic`, `UnsafeCell`, `pinned`, `Move`, `?Move`, `Mmio`, `Reg`
- `Allocator`, `Box<T, A>`, 모든 `Vec` 타입, 리터럴 이외의 전역 초기화
- 호출할 수 없는 `dyn Trait`, 연관 타입, `use`, 여러 모듈
- 다른 모듈 타입과 기본 타입에 대한 `impl T`, `self: Box<Self>`, 튜플형 구조체
- 구조적 동시성, 취소, 세션 타입(`suspend`, `wait`, `join`, `scope`, `parallel scope`, `spawn`, `race`, `all`, `on cancel`, `Session`, `Protocol`, `Dual`) — v0.2.0 로드맵([concurrent.md](concurrent.md))
- 임의 랭크 다형성(`for a. T`)과 스콜렘화
- `defer`와 `errdefer`, 사용자 정의 소멸자
- 불투명 반환 타입(`-> impl ...`), 화살표 경계의 `from`/`flow` 계약
- 값으로 도는 `for`와 사용자 반복자의 `for`, 범위·문자열 패턴
- `static mut`, `late static`, `uses`, 고정 효과 비트와 `@no(...)`·`@interrupt(...)`
- 임의 폭 정수(`u3`, `i12`)와 `packed` 비트필드
