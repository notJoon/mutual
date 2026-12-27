-- program: json
-- expect: 535520970
-- Parse each document once. The checksum combines tree statistics and a path
-- lookup on success, or the error kind and byte offset on failure.

copy type Range(start: usize, end: usize)
copy type ErrKind = Eof | BadChar | BadNumber | Trailing | NoColon | NoComma | NoKey
copy type Err(kind: ErrKind, pos: usize)
type Res<t> = Good(t) | Bad(Err)

-- First-child / next-sibling tree. `key` is only meaningful for members of an object.
copy type Val = Null | Bool(bool) | Num(bool, u64) | Str(Range) | Arr | Obj
type Json = Nil | Node(Val, Range, Box<Json>, Box<Json>)

view type Step = Field(&[u8]) | Index(usize)
view type Found = Hit(&Json) | Miss(usize)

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

-- Leading zeros are accepted. A missing digit leaves the cursor unchanged.
fn scan_digits(src: &[u8], pos: &mut usize) -> Option<u64> {
    start = *pos
    mut n: u64 = 0
    loop {
        c = peek(src, *pos)
        if c < 48 or c > 57 { break }
        n := n * 10 + widen(c - 48)
        *pos := *pos + 1
    }
    if *pos == start { None } else { Some(n) }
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
        keyword(src, &mut pos, bytes("null"), Null)
    } else if c == 116 {
        keyword(src, &mut pos, bytes("true"), Bool(true))
    } else if c == 102 {
        keyword(src, &mut pos, bytes("false"), Bool(false))
    } else {
        parse_number(src, &mut pos)
    }
}

fn parse_number(src: &[u8], pos: &mut usize) -> Res<Json> {
    neg = peek(src, *pos) == 45
    if neg { *pos := *pos + 1 }
    match scan_digits(src, &mut pos) {
        Some(n) -> leaf(Num(neg, n))
        None -> Bad(fail_kind(src, *pos, if neg { BadNumber } else { BadChar }))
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

view type Parser(src: &[u8], pos: usize)

fn source(p: &Parser) -> &[u8] = p.src

fn parse(input: &[u8]) -> Res<Json> {
    mut p = Parser(src: input, pos: 0)
    -- The source view stays live while only the cursor is borrowed exclusively.
    src = source(&p)
    match parse_value(src, &mut p.pos) {
        Bad(e) -> Bad(e)
        Good(v) -> {
            skip_ws(src, &mut p.pos)
            if p.pos < src.len() { Bad(Err(kind: Trailing, pos: p.pos)) } else { Good(v) }
        }
    }
}

-- ---------- tree walks ----------

fn mix(h: u64, v: u64) -> u64 = (h * 31 + v) % 1000000007

fn hash_text(src: &[u8], r: Range, st: &mut Stats) {
    st.hash := mix(st.hash, widen(r.end - r.start))
    mut i = r.start
    while i < r.end {
        st.hash := mix(st.hash, widen(src[i]))
        i := i + 1
    }
}

-- Preorder within one subtree. Only descendants include their siblings.
fn walk(j: &Json, src: &[u8], in_obj: bool, depth: u64, st: &mut Stats) {
    match *j {
        Nil -> {}
        Node(v, key, &child, &next) -> {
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
            walk(&**child, src, object, depth + 1, &mut st)
            if depth > 1 { walk(&**next, src, in_obj, depth, &mut st) }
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

fn member(j: &Json, src: &[u8], name: &[u8]) -> Found {
    match *j {
        Nil -> Miss(0)
        Node(_, key, _, &next) -> {
            if key_is(src, key, name) { Hit(j) } else { member(&**next, src, name) }
        }
    }
}

fn nth(j: &Json, n: usize) -> Found {
    match *j {
        Nil -> Miss(0)
        Node(_, _, _, &next) -> {
            if n == 0 { Hit(j) } else { nth(&**next, n - 1) }
        }
    }
}

fn step(j: &Json, src: &[u8], s: &Step) -> Found {
    match *j {
        Nil -> Miss(0)
        Node(v, _, &child, _) -> match *s {
            Field(name) -> match v {
                Obj -> member(&**child, src, name)
                _ -> Miss(0)
            }
            Index(n) -> match v {
                Arr -> nth(&**child, n)
                _ -> Miss(0)
            }
        }
    }
}

-- Miss carries the number of the step that failed.
pub fn lookup(j: &Json, src: &[u8], path: &[Step]) -> Found from j {
    mut cur = j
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

fn collect_stats(j: &Json, src: &[u8], st: &out Stats) {
    mut stats = Stats(nodes: 0, pos_sum: 0, neg_sum: 0, max_depth: 0, hash: 0)
    match *j {
        Nil -> {
            *st := stats
            return
        }
        Node(_, _, _, _) -> walk(j, src, false, 1, &mut stats)
    }
    *st := stats
}

fn summarize(j: &Json, src: &[u8], h: u64) -> u64 {
    mut st: Stats
    collect_stats(j, src, &out st)
    mut r = mix(h, st.nodes)
    r := mix(r, st.pos_sum)
    r := mix(r, st.neg_sum)
    r := mix(r, st.max_depth)
    mix(r, st.hash)
}

-- Looks up "a" -> 1 -> "b" and mixes what is there, or where the path broke.
fn query(j: &Json, src: &[u8], h: u64) -> u64 {
    path: [Step; 3] = [Field(bytes("a")), Index(1), Field(bytes("b"))]
    match lookup(j, src, &path) {
        Hit(v) -> summarize(v, src, mix(h, 100))
        Miss(at) -> mix(mix(h, 200), widen(at))
    }
}

fn run(src: &[u8], h: u64) -> u64 {
    match parse(src) {
        Good(doc) -> {
            r = summarize(&doc, src, mix(h, 2))
            query(&doc, src, r)
        }
        Bad(e) -> mix(mix(mix(h, 1), kind_code(e.kind)), widen(e.pos))
    }
}

fn main() -> u64 {
    mut h: u64 = 7
    h := run(bytes("{\"a\": [10, {\"b\": 42, \"c\": -7}], \"d\": null}"), h)
    h := run(bytes("  [ 1 ,\n\t[ 2 , [ 3 , [ ] ] ] , { } , true , false ]  "), h)
    h := run(bytes("{\"name\":\"mu\\\"t\",\"a\":[0,{\"b\":[-5,100,\"x\"]}]}"), h)
    h := run(bytes("-123"), h)
    h := run(bytes("{\"a\":[1],\"b\":2}"), h)
    h := run(bytes("{\"x\":{\"a\":[null,{\"bb\":1}]}}"), h)
    h := run(bytes("{\"a\" 1}"), h)
    h := run(bytes("[1, 2, ]"), h)
    h := run(bytes("[-]"), h)
    h := run(bytes("{\"a\":1} x"), h)
    h := run(bytes("\"abc"), h)
    h := run(bytes("[1 2]"), h)
    h := run(bytes("{1:2}"), h)
    h := run(bytes("[tru]"), h)
    h
}
