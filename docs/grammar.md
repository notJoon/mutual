# mutual 문법

이 탭은 mutual의 전체 구문과, 구문만으로는 드러나지 않아 파서 다음 단계에서 검사하는 규칙을 담는다.

## 구문

```
(* mutual 문법
   LOWER = 소문자나 밑줄로 시작하는 이름, UPPER = 대문자로 시작하는 이름
   NL    = 줄바꿈 또는 ";" (렉서 규칙은 파일 끝 참고) *)

(* 최상위 *)
file        ::= (item (NL item)*)?
item        ::= (attr NL?)* "pub"? decl
attr        ::= "@" LOWER ("(" attr_arg ("," attr_arg)* ")")?
attr_arg    ::= expr | "suspend"
decl        ::= use | type_def | alias | trait_def | instance | func | extern_fn | const | static
use         ::= "use" name ("." name)*
alias       ::= "alias" UPPER type_params? "=" type
const       ::= name ":" type "=" expr
static      ::= "late"? "static" "mut"? UPPER ":" type ("=" expr)?
name        ::= LOWER | UPPER

(* 함수 *)
func        ::= "suspend"? (signature body | where_sig NL block)
extern_fn   ::= "extern" signature
signature   ::= LOWER type_params? "(" params? ")" ("->" type)? from? uses? where?
where_sig   ::= LOWER type_params? "(" params? ")" ("->" type)? from? uses? where
body        ::= "=" expr | block
params      ::= param ("," param)* ","?
param       ::= "mut"? LOWER ":" type
from        ::= "from" slot ("," slot)*
slot        ::= "*"? LOWER
uses        ::= "uses" UPPER ("," UPPER)*
where       ::= "where" constraint ("," constraint)*
constraint  ::= LOWER ":" bounds
bounds      ::= bound ("+" bound)*
bound       ::= "?"? UPPER type_args? | "(" sig_type uses? ")"

(* 타입 *)
type        ::= sig_type | view_type
sig_type    ::= "for" LOWER+ "." type | arrow
arrow       ::= ("mut" | "once")? "suspend"? view_type "->" type
view_type   ::= ("&" ("mut" | "out")? | "*" "mut"?) view_type
              | ("dyn" | "fn") erased
              | atom_type
erased      ::= UPPER type_args?
              | "(" sig_type uses? ")"
              | "(" bound ("+" bound)+ ")"
atom_type   ::= (name ".")* name type_args?
              | "[" type (";" type_arg)? "]"
              | "(" (type ("," type)*)? ")"
type_args   ::= "[" type_arg ("," type_arg)* "]"
type_arg    ::= type | INT

type_def    ::= type_mod* "type" UPPER type_params? (fields | "=" "|"? variant ("|" variant)*)
type_mod    ::= "copy" | "linear" | "view" | "extern" | "pinned" | "packed" "[" type "]"
type_params ::= "[" type_param ("," type_param)* "]"
type_param  ::= LOWER (":" bounds)?
variant     ::= UPPER fields?
fields      ::= "(" field ("," field)* ","? ")"
field       ::= (LOWER ":")? type

trait_def   ::= "trait" UPPER type_params? "{" (trait_item (NL trait_item)*)? "}"
trait_item  ::= (attr NL?)* "suspend"? signature body? | "type" UPPER (":" bounds)?
instance    ::= "instance" type_params? UPPER type_args where? "{" (inst_item (NL inst_item)*)? "}"
inst_item   ::= func | "type" UPPER "=" type

(* 문장 *)
block       ::= "{" (stmt (NL stmt)*)? "}"
stmt        ::= func | binding | assign | ("defer" | "errdefer") expr | "on" "cancel" block | expr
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
bits        ::= shift (("&" | "|" | "^") shift)*
shift       ::= sum (("<<" | ">>") sum)*
sum         ::= product (("+" | "-" | "+%" | "-%" | "+|" | "-|") product)*
product     ::= unary (("*" | "/" | "%" | "*%") unary)*
unary       ::= ("-" | "&" | "*") unary | ("wait" | "join") unary | "&" ("mut" | "out") "*"* place | postfix

postfix     ::= callable | postfix "." name
callable    ::= primary
              | postfix "[" args "]"
              | postfix "?"
              | callable "(" args? ")"
              | postfix "." name "(" args? ")"
place       ::= name | "(" expr ")" | place "." name | place "[" args "]"
args        ::= arg ("," arg)* ","?
arg         ::= (LOWER ":")? expr

primary     ::= literal | name | block | "unsafe" block
              | "(" ")" | "(" expr ("," expr)* ")" | "[" args? "]"
              | "if" cond block ("else" (block | else_if))?
              | "match" cond "{" arm (NL arm)* "}"
              | "for" pattern "in" cond block
              | "while" cond block
              | "loop" block
              | "parallel"? "scope" block
              | ("race" | "all") "{" expr (NL expr)* "}"
              | "spawn" ("(" expr ")")? path type_args? "(" args? ")"
path        ::= name ("." name)*
else_if     ::= "if" cond block ("else" (block | else_if))?
arm         ::= pattern ("if" cond)? "->" expr
literal     ::= INT | FLOAT | STRING | CHAR | "true" | "false"

(* 패턴 *)
pattern     ::= pat ("|" pat)*
pat         ::= "_" | "mut"? LOWER | literal | "&" "mut"? LOWER
              | (name ".")* UPPER ("(" pat_field ("," pat_field)* ")")?
              | "(" pat ("," pat)* ")"
pat_field   ::= (LOWER ":")? pattern | ".."

(* 렉서 규칙
   1. 가장 안쪽에 열린 괄호가 "(" 또는 "["이면 줄바꿈을 무시한다.
   2. 앞 토큰이 문장을 끝낼 수 없거나 (연산자, "," "=" "->" "{" 등),
      다음 토큰이 문장을 시작할 수 없으면 ("." "->" "|" "else" "where" "from" "uses" "}" 등)
      줄바꿈을 무시한다.
   3. 남은 줄바꿈과 "[" 밖의 ";"는 NL이다. 연속한 NL은 하나로 합친다.
   4. 주석은 "--"부터 줄 끝까지다.
   5. "all", "on", "cancel"은 문맥 키워드다. 그 자리가 아니면 이름으로 쓸 수 있다. *)
```

## 검사 규칙

아래 규칙은 구문으로는 드러나지 않아 파서 다음 단계에서 검사한다.

### 뷰와 빌림

1. `mut x`는 가변 바인딩에만 쓴다. 배타적 뷰는 타입, 식, 패턴 모두 `&mut`이다.
2. 선언된 매개변수나 반환 타입의 맨 바깥이 `&`일 때만 공유 빌림을 넣는다. 값의 타입이 이미 `&`이면 그대로 넘기고, `&mut`이면 공유로 재대여하고, 그 밖의 장소는 빌린다. 맨 바깥 타입이 아직 미정이면 표기를 요구한다.
3. 매개변수가 `&mut`이면 인자에도 `&mut`을 써야 한다. 변수가 이미 배타적 뷰여도 같으며, 이때 `&mut p`는 `&mut *p`와 같은 재대여다.
4. `.`의 필드 접근은 장소 투영이며 뷰와 `Box`를 통과한다. 원시 포인터는 통과하지 않는다. 메서드 수신자는 규칙 2, 3 말고는 자동으로 바꾸지 않는다.
5. 비교 연산자는 피연산자를 소비하지 않고 공유 뷰로 읽는다.

### 패턴

6. 바인더 `x`는 이동 또는 복사, `&x`는 공유 뷰, `&mut x`는 배타적 뷰, `mut x`는 이동한 값의 가변 바인딩이다. `_`는 이동하지 않는다.
7. 공유 뷰 너머의 장소에서는 `x`로 복사만 할 수 있다. 배타적 뷰 너머에서는 이동할 수 있지만, 반환과 취소 관찰 지점 전에 다시 채워야 한다.
8. 가드 안에서 바인더는 읽기만 할 수 있고, 이동은 가드가 성공한 뒤 확정한다.

### 바인딩과 저장

9. 지역 이름끼리는 섀도잉할 수 없다. 모듈 수준의 이름은 가릴 수 있다.
10. `:=`는 오른쪽을 먼저 평가한 뒤 옛값을 소멸시키고 저장한다. 옛값이 살아 있는 선형 값이면 오류다. 이미 이동한 자리에는 다시 저장할 수 있다.
11. `_ = 식`은 값을 버린다. 선형 값에는 쓸 수 없다.

### 타입

12. 표시 없는 타입은 아핀이다. `copy type`은 모든 필드가 `Copy`여야 한다. 선형 필드를 가진 타입은 `linear`로, `pinned` 필드를 가진 타입은 `pinned`로 선언해야 한다.
13. `->` 바로 왼쪽의 괄호는 인자 목록이다. 튜플 인자 하나는 괄호를 두 번 쓴다.
14. `unbox`는 내장 연산이다. 비운 셀은 같은 레이아웃의 `box`가 재사용할 수 있다. `pinned` 타입에는 쓸 수 없다.

### 함수 값

15. 함수 타입은 호출에 필요한 접근으로 나뉜다. `a -> b`는 공유 접근, `mut a -> b`는 배타적 접근, `once a -> b`는 소유권이 필요하다.
16. 공유 호출은 `f(x)`다. 배타 호출은 `(&mut f)(x)`이고 `f`가 가변 바인딩이거나 배타적 뷰여야 한다. once 호출은 `f(x)`이고 `f`를 소비한다.
17. 람다의 종류는 본문이 정한다. 캡처를 읽기만 하면 공유, 캡처에 `&mut`이나 `:=`를 쓰면 배타, 캡처한 값을 이동하면 once다. 공유 람다는 세 자리 모두에, 배타 람다는 `mut`과 `once` 자리에 맞는다.
18. 불변 `Copy` 바인딩은 복사로 캡처한다. 그 밖의 바인딩은 본문이 쓰는 가장 약한 접근(공유 뷰, 배타적 뷰, 이동)으로 캡처한다. `move` 람다는 모두 값으로 캡처한다.
19. 매개변수와 반환 자리의 함수 타입은 불투명 타입이다. 값마다 구체 타입이 다르고 단형화된다. 효과 조건이 필요하면 타입 변수에 이름을 붙여 경계로 쓴다: `[f: (once &mut t -> r) + NoBlock]`.
20. `fn (a -> b)`는 캡처 없는 코드 포인터이고 `Copy`, `Escape`다. `dyn (a -> b)`는 뷰나 `Box` 뒤에서 쓰는 동적 호출 대상이다. 둘 다 서명에 적힌 것이 요약의 상한이다.

### 선언

21. `extern` 선언은 본문 없는 C ABI 함수이고 호출은 `unsafe`다.
22. 선언에 붙인 `@no(block, alloc, panic)`은 효과의 상한이다. 본문이 넘으면 오류다.

### 동시성

23. `wait`, `join`, `race`, `all`은 `suspend` 함수 안에서만 쓴다. `suspend` 함수는 `wait f(x)`나 `spawn f(x)`로만 부른다. 본문에 `wait`가 있는 람다는 `suspend` 종류다.
24. 취소 관찰 지점은 `wait`, `join`, `race`, `all`, 그리고 스코프의 닫는 중괄호다.
25. `suspend`가 아닌 함수 안의 스코프는 자식이 끝날 때까지 현재 스레드를 쓰고 `block` 비트를 켠다.
26. `spawn f(x)`는 프레임을 부모 프레임 안에 둔다. 스코프에 한 번 들어올 때 많아야 한 번 실행되는 자리에만 쓴다. 반복문과 람다 안은 오류다. `spawn(a) f(x)`는 할당자 `a`에서 프레임을 얻고 `Result[Task[r], AllocError]`를 낸다. 프레임을 먼저 확보한 뒤 인자를 평가하므로, 실패하면 인자는 평가되지 않는다.
27. `Task[r]`는 선형이고 `Escape`가 아니다. `join`만 소비한다. `spawn`한 스코프의 끝에 살아 있는 핸들은 결과가 `Discard`일 때 컴파일러가 `join`한다. 문장 자리의 `Task` 값은 숨은 변수에 바인딩한 것으로 본다.
28. `spawn`은 인자의 출처를 핸들에 묶는다. 그 대출은 `join`까지 산다.
29. 취소로 나갈 때 `&mut` 매개변수가 가리키는 곳은 초기화되어 있고 `&out` 매개변수는 비어 있어야 한다. 모든 취소 관찰 지점에서 검사한다.
30. 취소 관찰 지점에 살아 있는 선형 값은 `on cancel` 등록이나 `Abandon` 인스턴스로 처리되어야 한다. 둘 다 있으면 `on cancel`이 이긴다. 인자 슬롯, 결과 슬롯, 랑데부 슬롯의 값은 `Abandon`으로만 처리한다.
31. `defer`는 취소를 포함한 모든 탈출에서, `errdefer`는 오류 반환에서, `on cancel`은 취소에서만 돈다. 취소 경로에서 도는 본문은 `suspend`가 아니고 `block` 비트가 없어야 한다.
32. 타입 선언에 붙인 `@no(suspend, block)`은 그 타입의 값이 살아 있는 동안 해당 효과를 금지한다.
33. 중단 지점에 `static mut` 대출이 살아 있으면 오류다. `parallel scope`의 `spawn`은 자식 요약의 `rd`와 `wr`를 핸들이 쥔 공유 대출과 배타 대출로 만든다.
34. `parallel scope`의 `spawn`은 자식 프레임이 `Send`일 것을 요구한다. 프레임에는 인자와, 중단 지점을 넘어 살아 있는 값이 들어간다.
35. `session[p]()`는 내장 연산이고 규칙 26의 자리 제한을 따른다. 엔드포인트의 출처는 둘러싼 스코프다. `Session[p]`는 선형이고 `Escape`와 `CrossRegion`이 아니다.
36. `race`의 각 분기는 독립된 취소 영역이다. 분기가 밖에서 캡처하거나 옮겨 오는 값은 `CrossRegion`이어야 한다.
37. `Dual`은 닫힌 종류 `Protocol` 위의 대합이다. `Dual[?a] = P`는 `?a := Dual[P]`로 푼다.
38. `suspend` 호출의 순환은 `spawn(a)`를 지나야 한다. `wait`만으로는 재귀할 수 없다.

### 확인 범위

이 구문은 그대로 파서로 변환해 예제 58개 항목과 추가 입력 38개가 한 가지로만 해석되는 것을 확인했다. 예전 표기와 잘못된 입력 19개는 모두 거부됐다. 검사 규칙은 글로만 정했고 구현해서 검증하지 않았다.
