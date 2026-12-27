-- program: diff
-- expect: 6065842034433838019
-- Line diff over arrays of line ids: LCS dynamic programming in a flat table,
-- backtracking to an edit script, replaying the script to verify it, hunk
-- counting, and Myers' O(ND) greedy distance as a cross-check.
-- Expected value computed by /private/tmp/claude-501/s/047856940559/scratchpad/programs/diff/diff.py, a Python version
-- of the same algorithms (LCS there is a memoised recursion, not a table).

-- limits: each file has at most 12 lines, a script at most 24 ops
copy enum Op { Keep(id: u32), Insert(id: u32), Delete(id: u32) }

struct Script { ops: [Op; 24], len: usize }

struct Table { cells: [u32; 169], rows: usize, width: usize }

struct Stats { distance: u32, inserts: u32, deletes: u32, keeps: u32, hunks: u32 }

fn new_table() -> Table {
    Table(cells: [
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0
    ], rows: 0, width: 1)
}

fn new_script() -> Script {
    Script(ops: [
        Keep(0), Keep(0), Keep(0), Keep(0), Keep(0), Keep(0), Keep(0), Keep(0),
        Keep(0), Keep(0), Keep(0), Keep(0), Keep(0), Keep(0), Keep(0), Keep(0),
        Keep(0), Keep(0), Keep(0), Keep(0), Keep(0), Keep(0), Keep(0), Keep(0)
    ], len: 0)
}

fn cell(t: &Table, i: usize, j: usize) -> u32 {
    t.cells[i * t.width + j]
}

fn set_cell(t: &mut Table, i: usize, j: usize, v: u32) {
    k = i * t.width + j
    t.cells[k] := v
}

fn max_u32(x: u32, y: u32) -> u32 {
    if x > y { x } else { y }
}

-- cell (i, j) is the LCS length of the suffixes a[i..] and b[j..]
fn fill_table(a: &[u32], b: &[u32], t: &mut Table) {
    n = a.len()
    m = b.len()
    t.rows := n + 1
    t.width := m + 1
    mut i = n + 1
    while i > 0 {
        i -= 1
        mut j = m + 1
        while j > 0 {
            j -= 1
            if i == n or j == m {
                set_cell(&mut *t, i, j, 0)
            } else if a[i] == b[j] {
                v = cell(t, i + 1, j + 1) + 1
                set_cell(&mut *t, i, j, v)
            } else {
                v = max_u32(cell(t, i + 1, j), cell(t, i, j + 1))
                set_cell(&mut *t, i, j, v)
            }
        }
    }
}

fn push_op(s: &mut Script, op: Op) {
    s.ops[s.len] := op
    s.len += 1
}

-- walk the suffix table forwards; on ties delete before insert
fn backtrack(a: &[u32], b: &[u32], t: &Table, s: &mut Script) {
    s.len := 0
    mut i: usize = 0
    mut j: usize = 0
    while i < a.len() or j < b.len() {
        if i < a.len() and j < b.len() and a[i] == b[j] {
            push_op(&mut *s, Keep(a[i]))
            i += 1
            j += 1
        } else if j == b.len() or (i < a.len() and cell(t, i + 1, j) >= cell(t, i, j + 1)) {
            push_op(&mut *s, Delete(a[i]))
            i += 1
        } else {
            push_op(&mut *s, Insert(b[j]))
            j += 1
        }
    }
}

-- replay the script on `a`; true when it consumes all of `a` and produces `b`
fn verify(a: &[u32], b: &[u32], s: &Script) -> bool {
    mut i: usize = 0
    mut j: usize = 0
    mut k: usize = 0
    while k < s.len {
        match s.ops[k] {
            Keep(id) -> {
                if i >= a.len() or j >= b.len() {
                    return false
                }
                if a[i] != id or b[j] != id {
                    return false
                }
                i += 1
                j += 1
            }
            Delete(id) -> {
                if i >= a.len() {
                    return false
                }
                if a[i] != id {
                    return false
                }
                i += 1
            }
            Insert(id) -> {
                if j >= b.len() {
                    return false
                }
                if b[j] != id {
                    return false
                }
                j += 1
            }
        }
        k += 1
    }
    i == a.len() and j == b.len()
}

fn summarize(s: &Script, st: &out Stats) {
    *st := Stats(distance: 0, inserts: 0, deletes: 0, keeps: 0, hunks: 0)
    mut in_hunk = false
    mut k: usize = 0
    while k < s.len {
        changed = match s.ops[k] {
            Keep(_) -> {
                st.keeps += 1
                false
            }
            Insert(_) -> {
                st.inserts += 1
                true
            }
            Delete(_) -> {
                st.deletes += 1
                true
            }
        }
        if changed and not in_hunk {
            st.hunks += 1
        }
        in_hunk := changed
        k += 1
    }
    st.distance := st.inserts + st.deletes
}

-- furthest x reached on each diagonal; diagonal k lives at index k + 24
fn snake(a: &[u32], b: &[u32], start: usize, ki: usize) -> usize {
    mut x = start
    while x < a.len() and x + 24 - ki < b.len() {
        if a[x] != b[x + 24 - ki] {
            break
        }
        x += 1
    }
    x
}

fn myers(a: &[u32], b: &[u32]) -> u32 {
    -- the first element is typed: see bugs/diff_1.mt
    zero: usize = 0
    mut v: [usize; 50] = [
        zero, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0
    ]
    off: usize = 24
    limit = a.len() + b.len()
    mut d: usize = 0
    mut dist: u32 = 0
    while d <= limit {
        mut ki = off - d
        while ki <= off + d {
            down = ki == off - d or (ki != off + d and v[ki - 1] < v[ki + 1])
            -- annotation needed: see bugs/diff_3.mt
            start: usize = if d == 0 { 0 } else if down { v[ki + 1] } else { v[ki - 1] + 1 }
            x = snake(a, b, start, ki)
            v[ki] := x
            if x >= a.len() and x + off - ki >= b.len() {
                return dist
            }
            ki += 2
        }
        d += 1
        dist += 1
    }
    dist
}

fn mix(h: u64, v: u64) -> u64 {
    h *% 1000003 +% v
}

fn widen(x: u32) -> u64 {
    mut r: u64 = 0
    mut i: u32 = 0
    while i < x {
        r += 1
        i += 1
    }
    r
}

fn hash_script(s: &Script, seed: u64) -> u64 {
    mut h = seed
    mut k: usize = 0
    while k < s.len {
        h := match s.ops[k] {
            Keep(id) -> mix(mix(h, 1), widen(id))
            Insert(id) -> mix(mix(h, 2), widen(id))
            Delete(id) -> mix(mix(h, 3), widen(id))
        }
        k += 1
    }
    h
}

fn run_case(a: &[u32], b: &[u32], h: u64) -> u64 {
    mut t = new_table()
    mut s = new_script()
    fill_table(a, b, &mut t)
    backtrack(a, b, &t, &mut s)
    mut st = Stats(distance: 0, inserts: 0, deletes: 0, keeps: 0, hunks: 0)
    summarize(&s, &out st)
    lcs = cell(&t, 0, 0)
    mut r = hash_script(&s, h)
    r := mix(r, widen(st.distance))
    r := mix(r, widen(st.inserts))
    r := mix(r, widen(st.deletes))
    r := mix(r, widen(st.hunks))
    r := mix(r, widen(lcs))
    r := mix(r, if st.keeps == lcs { 1 } else { 0 })
    r := mix(r, if verify(a, b, &s) { 1 } else { 0 })
    mix(r, if myers(a, b) == st.distance { 1 } else { 0 })
}

fn main() -> u64 {
    none: [u32; 0] = []
    base = [1, 2, 3, 4, 5]
    other = [6, 7, 8, 9]
    old = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]
    new = [1, 20, 3, 4, 21, 22, 6, 8, 9, 23, 11, 12]
    abc = [1, 2, 3, 1, 2, 2, 1]
    cba = [3, 2, 1, 2, 1, 3]
    reps = [5, 5, 5, 5, 5, 5]
    alt = [7, 5, 7, 5, 7, 5, 7]
    mut h: u64 = 17
    h := run_case(&none, &none, h)
    h := run_case(&none, &base, h)
    h := run_case(&base, &none, h)
    h := run_case(&base, &base, h)
    h := run_case(&base, &other, h)
    h := run_case(&old, &new, h)
    h := run_case(&new, &old, h)
    h := run_case(&abc, &cba, h)
    h := run_case(&reps, &alt, h)
    h
}
