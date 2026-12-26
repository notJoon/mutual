-- program: json
-- expect: 535520970
-- Recursive-descent JSON parser over [u8; N] ASCII input into a Box-linked tree, followed by
-- tree statistics and a key path lookup. The checksum mixes, per document, the node count,
-- number sums, depth, a preorder content hash and the lookup result, or the error kind and position.
-- Input is bytes, not [char; N]: the execution target cannot compare or match `char` (bugs/json_2.mt). `check` takes about 30 s (bugs/json_1.mt).
-- expect was computed by scratchpad/programs/json/gen.py (values from Python's json module,
-- error kinds and positions counted by hand).

copy type Range(start: usize, end: usize)
copy type ErrKind = Eof | BadChar | BadNumber | Trailing | NoColon | NoComma | NoKey
copy type Err(kind: ErrKind, pos: usize)
type Res<t> = Good(t) | Bad(Err)

-- First-child / next-sibling tree. `key` is only meaningful for members of an object.
-- One type with two boxes: three or more make `mutualc check` blow up (bugs/json_1.mt).
copy type Val = Null | Bool(bool) | Num(bool, u64) | Str(Range) | Arr | Obj
type Json = Nil | Node(Val, Range, Box<Json>, Box<Json>)

view type Step = Field(&[u8]) | Index(usize)
type Found = Hit(Json) | Miss(usize)

type Stats(nodes: u64, pos_sum: u64, neg_sum: u64, max_depth: u64, hash: u64)

-- ---------- lexing ----------

fn peek(src: &[u8], i: usize) -> u8 {
    if i < src.len() { src[i] } else { 0 }
}

fn skip_ws(src: &[u8], pos: &mut usize) {
    loop {
        c = peek(src, *pos)
        if c == 32 or c == 10 or c == 9 or c == 13 {
            *pos := *pos + 1
        } else {
            break
        }
    }
}

-- Error at the cursor: running off the end is always Eof.
fn fail_kind(src: &[u8], i: usize, kind: ErrKind) -> Err {
    if i >= src.len() { Err(kind: Eof, pos: i) } else { Err(kind: kind, pos: i) }
}

fn digit(c: u8) -> u64 {
    match c {
        48 -> 0
        49 -> 1
        50 -> 2
        51 -> 3
        52 -> 4
        53 -> 5
        54 -> 6
        55 -> 7
        56 -> 8
        57 -> 9
        _ -> 10
    }
}

-- Reads at least one digit into `n`. ponytail: leading zeros accepted, overflow traps.
fn scan_digits(src: &[u8], pos: &mut usize, n: &out u64) -> bool {
    *n := 0
    start = *pos
    loop {
        d = digit(peek(src, *pos))
        if d == 10 { break }
        *n := *n * 10 + d
        *pos := *pos + 1
    }
    *pos > start
}

-- The cursor is on the opening quote. Escapes are skipped, not decoded.
fn scan_string(src: &[u8], pos: &mut usize) -> Res<Range> {
    *pos := *pos + 1
    start = *pos
    while *pos < src.len() {
        c = src[*pos]
        if c == 34 {
            end = *pos
            *pos := *pos + 1
            return Good(Range(start: start, end: end))
        }
        if c == 92 { *pos := *pos + 2 } else { *pos := *pos + 1 }
    }
    Bad(Err(kind: Eof, pos: src.len()))
}

-- ---------- parsing ----------

fn leaf(v: Val) -> Res<Json> = Good(Node(v, Range(start: 0, end: 0), box(Nil), box(Nil)))

fn keyword(src: &[u8], pos: &mut usize, word: &[u8], value: Val) -> Res<Json> {
    mut i: usize = 0
    while i < word.len() {
        if peek(src, *pos) != word[i] {
            return Bad(fail_kind(src, *pos, BadChar))
        }
        *pos := *pos + 1
        i := i + 1
    }
    leaf(value)
}

fn container(v: Val, children: Res<Json>) -> Res<Json> {
    match children {
        Good(c) -> Good(Node(v, Range(start: 0, end: 0), box(c), box(Nil)))
        Bad(e) -> Bad(e)
    }
}

-- Gives a freshly parsed node (no siblings yet) its key and its siblings.
fn link(node: Json, key: Range, rest: Json) -> Json {
    match node {
        Nil -> rest
        Node(v, _, child, _) -> Node(v, key, child, box(rest))
    }
}

fn parse_value(src: &[u8], pos: &mut usize) -> Res<Json> {
    skip_ws(src, &mut pos)
    c = peek(src, *pos)
    if c == 34 {
        match scan_string(src, &mut pos) {
            Good(r) -> leaf(Str(r))
            Bad(e) -> Bad(e)
        }
    } else if c == 91 {
        *pos := *pos + 1
        skip_ws(src, &mut pos)
        if peek(src, *pos) == 93 {
            *pos := *pos + 1
            leaf(Arr)
        } else {
            container(Arr, parse_items(src, &mut pos))
        }
    } else if c == 123 {
        *pos := *pos + 1
        skip_ws(src, &mut pos)
        if peek(src, *pos) == 125 {
            *pos := *pos + 1
            leaf(Obj)
        } else {
            container(Obj, parse_members(src, &mut pos))
        }
    } else if c == 110 {
        word: [u8; 4] = [110, 117, 108, 108]
        keyword(src, &mut pos, &word, Null)
    } else if c == 116 {
        word: [u8; 4] = [116, 114, 117, 101]
        keyword(src, &mut pos, &word, Bool(true))
    } else if c == 102 {
        word: [u8; 5] = [102, 97, 108, 115, 101]
        keyword(src, &mut pos, &word, Bool(false))
    } else {
        parse_number(src, &mut pos)
    }
}

fn parse_number(src: &[u8], pos: &mut usize) -> Res<Json> {
    neg = peek(src, *pos) == 45
    if neg { *pos := *pos + 1 }
    mut n: u64 = 0
    if scan_digits(src, &mut pos, &out n) {
        leaf(Num(neg, n))
    } else if neg {
        Bad(fail_kind(src, *pos, BadNumber))
    } else {
        Bad(fail_kind(src, *pos, BadChar))
    }
}

-- One or more comma-separated values followed by `]`.
fn parse_items(src: &[u8], pos: &mut usize) -> Res<Json> {
    match parse_value(src, &mut pos) {
        Bad(e) -> Bad(e)
        Good(v) -> {
            key = Range(start: 0, end: 0)
            skip_ws(src, &mut pos)
            c = peek(src, *pos)
            if c == 93 {
                *pos := *pos + 1
                Good(link(v, key, Nil))
            } else if c == 44 {
                *pos := *pos + 1
                match parse_items(src, &mut pos) {
                    Good(rest) -> Good(link(v, key, rest))
                    Bad(e) -> Bad(e)
                }
            } else {
                Bad(fail_kind(src, *pos, NoComma))
            }
        }
    }
}

-- One or more `"key": value` pairs followed by `}`.
fn parse_members(src: &[u8], pos: &mut usize) -> Res<Json> {
    skip_ws(src, &mut pos)
    if peek(src, *pos) != 34 { return Bad(fail_kind(src, *pos, NoKey)) }
    match scan_string(src, &mut pos) {
        Bad(e) -> Bad(e)
        Good(key) -> {
            skip_ws(src, &mut pos)
            if peek(src, *pos) != 58 { return Bad(fail_kind(src, *pos, NoColon)) }
            *pos := *pos + 1
            match parse_value(src, &mut pos) {
                Bad(e) -> Bad(e)
                Good(v) -> {
                    skip_ws(src, &mut pos)
                    c = peek(src, *pos)
                    if c == 125 {
                        *pos := *pos + 1
                        Good(link(v, key, Nil))
                    } else if c == 44 {
                        *pos := *pos + 1
                        match parse_members(src, &mut pos) {
                            Good(rest) -> Good(link(v, key, rest))
                            Bad(e) -> Bad(e)
                        }
                    } else {
                        Bad(fail_kind(src, *pos, NoComma))
                    }
                }
            }
        }
    }
}

fn parse(src: &[u8]) -> Res<Json> {
    mut pos: usize = 0
    match parse_value(src, &mut pos) {
        Bad(e) -> Bad(e)
        Good(v) -> {
            skip_ws(src, &mut pos)
            if pos < src.len() { Bad(Err(kind: Trailing, pos: pos)) } else { Good(v) }
        }
    }
}

-- ---------- tree walks ----------
-- ponytail: the walks consume the tree and the lookup re-parses, because `&x` payload binders do
-- not execute. This moves out of Box with `*b` (see bugs/json_4.mt); borrow instead once they do.

fn mix(h: u64, v: u64) -> u64 = (h * 31 + v) % 1000000007

-- No casts in the language, so indices are converted by counting.
fn wide(n: usize) -> u64 {
    mut i: usize = 0
    mut r: u64 = 0
    while i < n { i := i + 1; r := r + 1 }
    r
}

fn byte_value(c: u8) -> u64 {
    mut i: u8 = 0
    mut r: u64 = 0
    while i < c { i := i + 1; r := r + 1 }
    r
}

fn hash_text(src: &[u8], r: Range, st: &mut Stats) {
    st.hash := mix(st.hash, wide(r.end - r.start))
    mut i = r.start
    while i < r.end {
        st.hash := mix(st.hash, byte_value(src[i]))
        i := i + 1
    }
}

-- Visits a node, its children, then its siblings (preorder).
fn walk(j: Json, src: &[u8], in_obj: bool, depth: u64, st: &mut Stats) {
    match j {
        Nil -> {}
        Node(v, key, child, next) -> {
            if in_obj { hash_text(src, key, &mut st) }
            st.nodes := st.nodes + 1
            if depth > st.max_depth { st.max_depth := depth }
            mut object = false
            match v {
                Null -> { st.hash := mix(st.hash, 10) }
                Bool(b) -> {
                    st.hash := mix(st.hash, 11)
                    st.hash := mix(st.hash, if b { 1 } else { 0 })
                }
                Num(neg, n) -> {
                    st.hash := mix(st.hash, 12)
                    if neg {
                        st.neg_sum := st.neg_sum + n
                        st.hash := mix(st.hash, 1)
                    } else {
                        st.pos_sum := st.pos_sum + n
                        st.hash := mix(st.hash, 0)
                    }
                    st.hash := mix(st.hash, n)
                }
                Str(r) -> {
                    st.hash := mix(st.hash, 13)
                    hash_text(src, r, &mut st)
                }
                Arr -> { st.hash := mix(st.hash, 14) }
                Obj -> {
                    st.hash := mix(st.hash, 15)
                    object := true
                }
            }
            walk(unbox(child), src, object, depth + 1, &mut st)
            walk(unbox(next), src, in_obj, depth, &mut st)
        }
    }
}

-- ---------- key path lookup ----------

fn key_is(src: &[u8], r: Range, name: &[u8]) -> bool {
    if r.end - r.start != name.len() { return false }
    mut i: usize = 0
    while i < name.len() {
        if src[r.start + i] != name[i] { return false }
        i := i + 1
    }
    true
}

-- The found node is detached from its siblings.
fn member(m: Json, src: &[u8], name: &[u8]) -> Found {
    match m {
        Nil -> Miss(0)
        Node(v, key, child, next) -> {
            if key_is(src, key, name) { Hit(Node(v, key, child, box(Nil))) } else { member(unbox(next), src, name) }
        }
    }
}

fn nth(l: Json, n: usize) -> Found {
    match l {
        Nil -> Miss(0)
        Node(v, key, child, next) -> {
            if n == 0 { Hit(Node(v, key, child, box(Nil))) } else { nth(unbox(next), n - 1) }
        }
    }
}

fn step(j: Json, src: &[u8], s: &Step) -> Found {
    match j {
        Nil -> Miss(0)
        Node(v, _, child, _) -> match *s {
            Field(name) -> match v {
                Obj -> member(unbox(child), src, name)
                _ -> Miss(0)
            }
            Index(n) -> match v {
                Arr -> nth(unbox(child), n)
                _ -> Miss(0)
            }
        }
    }
}

-- Miss carries the number of the step that failed.
fn lookup(j: Json, src: &[u8], path: &[Step]) -> Found {
    mut cur: Json = j
    mut i: usize = 0
    while i < path.len() {
        match step(cur, src, &path[i]) {
            Hit(next) -> { cur := next }
            Miss(_) -> { return Miss(i) }
        }
        i := i + 1
    }
    Hit(cur)
}

-- ---------- driver ----------

fn kind_code(k: ErrKind) -> u64 {
    match k {
        Eof -> 1
        BadChar -> 2
        BadNumber -> 3
        Trailing -> 4
        NoColon -> 5
        NoComma -> 6
        NoKey -> 7
    }
}

fn summarize(j: Json, src: &[u8], h: u64) -> u64 {
    mut st = Stats(nodes: 0, pos_sum: 0, neg_sum: 0, max_depth: 0, hash: 0)
    walk(j, src, false, 1, &mut st)
    mut r = mix(h, st.nodes)
    r := mix(r, st.pos_sum)
    r := mix(r, st.neg_sum)
    r := mix(r, st.max_depth)
    mix(r, st.hash)
}

-- Looks up "a" -> 1 -> "b" and mixes what is there, or where the path broke.
fn query(j: Json, src: &[u8], h: u64) -> u64 {
    a: [u8; 1] = [97]
    b: [u8; 1] = [98]
    path: [Step; 3] = [Field(&a), Index(1), Field(&b)]
    match lookup(j, src, &path) {
        Hit(v) -> summarize(v, src, mix(h, 100))
        Miss(at) -> mix(mix(h, 200), wide(at))
    }
}

fn run(src: &[u8], h: u64) -> u64 {
    match parse(src) {
        Good(doc) -> {
            r = summarize(doc, src, mix(h, 2))
            -- summarize consumed the tree, so build it again for the lookup.
            match parse(src) {
                Good(again) -> query(again, src, r)
                Bad(_) -> 0
            }
        }
        Bad(e) -> mix(mix(mix(h, 1), kind_code(e.kind)), wide(e.pos))
    }
}

fn main() -> u64 {
    mut h: u64 = 7
    -- "{\"a\": [10, {\"b\": 42, \"c\": -7}], \"d\": null}"
    d0: [u8; 42] = [123, 34, 97, 34, 58, 32, 91, 49, 48, 44, 32, 123, 34, 98, 34, 58, 32, 52, 50, 44, 32, 34, 99, 34, 58, 32, 45, 55, 125, 93, 44, 32, 34, 100, 34, 58, 32, 110, 117, 108, 108, 125]
    h := run(&d0, h)
    -- "  [ 1 ,\n\t[ 2 , [ 3 , [ ] ] ] , { } , true , false ]  "
    d1: [u8; 53] = [32, 32, 91, 32, 49, 32, 44, 10, 9, 91, 32, 50, 32, 44, 32, 91, 32, 51, 32, 44, 32, 91, 32, 93, 32, 93, 32, 93, 32, 44, 32, 123, 32, 125, 32, 44, 32, 116, 114, 117, 101, 32, 44, 32, 102, 97, 108, 115, 101, 32, 93, 32, 32]
    h := run(&d1, h)
    -- "{\"name\":\"mu\\\"t\",\"a\":[0,{\"b\":[-5,100,\"x\"]}]}"
    d2: [u8; 43] = [123, 34, 110, 97, 109, 101, 34, 58, 34, 109, 117, 92, 34, 116, 34, 44, 34, 97, 34, 58, 91, 48, 44, 123, 34, 98, 34, 58, 91, 45, 53, 44, 49, 48, 48, 44, 34, 120, 34, 93, 125, 93, 125]
    h := run(&d2, h)
    -- "-123"
    d3: [u8; 4] = [45, 49, 50, 51]
    h := run(&d3, h)
    -- "{\"a\":[1],\"b\":2}"
    d4: [u8; 15] = [123, 34, 97, 34, 58, 91, 49, 93, 44, 34, 98, 34, 58, 50, 125]
    h := run(&d4, h)
    -- "{\"x\":{\"a\":[null,{\"bb\":1}]}}"
    d5: [u8; 27] = [123, 34, 120, 34, 58, 123, 34, 97, 34, 58, 91, 110, 117, 108, 108, 44, 123, 34, 98, 98, 34, 58, 49, 125, 93, 125, 125]
    h := run(&d5, h)
    -- "{\"a\" 1}"
    d6: [u8; 7] = [123, 34, 97, 34, 32, 49, 125]
    h := run(&d6, h)
    -- "[1, 2, ]"
    d7: [u8; 8] = [91, 49, 44, 32, 50, 44, 32, 93]
    h := run(&d7, h)
    -- "[-]"
    d8: [u8; 3] = [91, 45, 93]
    h := run(&d8, h)
    -- "{\"a\":1} x"
    d9: [u8; 9] = [123, 34, 97, 34, 58, 49, 125, 32, 120]
    h := run(&d9, h)
    -- "\"abc"
    d10: [u8; 4] = [34, 97, 98, 99]
    h := run(&d10, h)
    -- "[1 2]"
    d11: [u8; 5] = [91, 49, 32, 50, 93]
    h := run(&d11, h)
    -- "{1:2}"
    d12: [u8; 5] = [123, 49, 58, 50, 125]
    h := run(&d12, h)
    -- "[tru]"
    d13: [u8; 5] = [91, 116, 114, 117, 93]
    h := run(&d13, h)
    h
}
