const std = @import("std");
const pipeline = @import("pipeline.zig");
const base = pipeline.base;
const types = pipeline.types;
const check = pipeline.check;

test "E2E: private longest infers ret = {a, b} and head enforces from v" {
    const gpa = std.testing.allocator;
    const ok_src =
        \\fn longest(a: &str, b: &str) -> &str {
        \\    if a.len() >= b.len() { a } else { b }
        \\}
        \\pub fn head<t>(v: &[t], log: &mut [u32]) -> &t from v {
        \\    log[0] := 1
        \\    &v[0]
        \\}
    ;
    var cu = try pipeline.CompileUnit.init(gpa);
    defer cu.deinit(gpa);
    try cu.compileAll(gpa, "views.mt", ok_src);
    try std.testing.expect(!cu.diags.hasErrors());

    // Private `longest` infers ret = {param(0), param(1)}
    const longest_sum = cu.checked.?.summaryOf(@fromBackingInt(@intCast(0)));
    try std.testing.expect(longest_sum.containsRet(.{ .param = 0 }));
    try std.testing.expect(longest_sum.containsRet(.{ .param = 1 }));

    // Violating `from v` by returning `&log[0]` MUST fail with `.origin_bound_violation`!
    const bad_from_src =
        \\fn bad_head(v: &[u32], log: &mut [u32]) -> &u32 from v {
        \\    &log[0]
        \\}
    ;
    var bad_cu = try pipeline.CompileUnit.init(gpa);
    defer bad_cu.deinit(gpa);
    try bad_cu.compileAll(gpa, "bad_from.mt", bad_from_src);
    try std.testing.expect(bad_cu.diags.hasCode(.origin_bound_violation));
}

test "E2E: dangling() and stale() rejected, two-phase v.push(v.len()) accepted" {
    const gpa = std.testing.allocator;

    const dangling_src =
        \\fn dangling() -> &u32 {
        \\    x = 1
        \\    &x
        \\}
    ;
    var cu1 = try pipeline.CompileUnit.init(gpa);
    defer cu1.deinit(gpa);
    try cu1.compileAll(gpa, "dangling.mt", dangling_src);
    try std.testing.expect(cu1.diags.hasCode(.dangling_return_view));

    const stale_src =
        \\fn stale(v: &mut [u32]) -> u32 {
        \\    first = &v[0]
        \\    v[0] := 7
        \\    *first
        \\}
    ;
    var cu2 = try pipeline.CompileUnit.init(gpa);
    defer cu2.deinit(gpa);
    try cu2.compileAll(gpa, "stale.mt", stale_src);
    try std.testing.expect(cu2.diags.hasCode(.borrow_conflict));

    // Two-phase borrow: `v.push(v.len())` MUST pass!
    const two_phase_src =
        \\trait Push { fn push(&mut self, n: usize) }
        \\impl Push for [usize] { fn push(&mut self, n: usize) { self[0] := n } }
        \\fn push_len(v: &mut [usize]) {
        \\    v.push(v.len())
        \\}
    ;
    var cu3 = try pipeline.CompileUnit.init(gpa);
    defer cu3.deinit(gpa);
    try cu3.compileAll(gpa, "two_phase.mt", two_phase_src);
    try std.testing.expect(!cu3.diags.hasErrors());
}

test "E2E: linear struct IrqOff enforces exact-once consumption" {
    const gpa = std.testing.allocator;

    const good_src =
        \\linear struct IrqOff { saved: usize }
        \\fn irq_save() -> IrqOff { IrqOff(saved: 0) }
        \\fn irq_restore(t: IrqOff) { IrqOff(saved: saved) = t }
        \\fn bump(counter: &mut u64) {
        \\    t = irq_save()
        \\    *counter += 1
        \\    irq_restore(t)
        \\}
    ;
    var good = try pipeline.CompileUnit.init(gpa);
    defer good.deinit(gpa);
    try good.compileAll(gpa, "linear_ok.mt", good_src);
    try std.testing.expect(!good.diags.hasErrors());

    const bad_src =
        \\linear struct IrqOff { saved: usize }
        \\fn irq_save() -> IrqOff { IrqOff(saved: 0) }
        \\fn bump(counter: &mut u64) {
        \\    t = irq_save()
        \\    *counter += 1
        \\}
    ;
    var bad = try pipeline.CompileUnit.init(gpa);
    defer bad.deinit(gpa);
    try bad.compileAll(gpa, "linear_leak.mt", bad_src);
    try std.testing.expect(bad.diags.hasCode(.linear_not_consumed));
}

test "E2E: Tree insert static cell reuse, NIR interp, and LLVM IR output" {
    const gpa = std.testing.allocator;

    const prog_src =
        \\enum Tree<t> { Leaf, Node(Box<Tree<t>>, t, Box<Tree<t>>) }
        \\fn insert<t: Ord>(t: Box<Tree<t>>, x: t) -> Box<Tree<t>> {
        \\    match unbox(t) {
        \\        Leaf -> box(Node(box(Leaf), x, box(Leaf)))
        \\        Node(l, v, r) ->
        \\            if x < v { box(Node(insert(l, x), v, r)) }
        \\            else { box(Node(l, v, insert(r, x))) }
        \\    }
        \\}
        \\pub fn add_pure(a: u64, b: u64) -> u64 {
        \\    a +% b
        \\}
        \\fn main() -> u64 {
        \\    add_pure(19, 23)
        \\}
    ;

    var cu = try pipeline.CompileUnit.init(gpa);
    defer cu.deinit(gpa);
    try cu.compileAll(gpa, "full.mt", prog_src);
    if (cu.diags.hasErrors()) {
        const msg = try cu.diags.formatAll(gpa, &cu.source_map);
        defer gpa.free(msg);
        std.debug.print("Unexpected errors:\n{s}\n", .{msg});
    }
    try std.testing.expect(!cu.diags.hasErrors());

    // 1. Verify Stage 6 detected static cell reuse in `insert`
    try std.testing.expect(cu.checked.?.cell_reuses.len >= 1);

    // 2. Verify `add_pure` emits LLVM `memory(none)`
    const llvm_text = cu.llvm_art.?.ir_text;
    try std.testing.expect(std.mem.indexOf(u8, llvm_text, "define i64 @.mutual.fn.add_pure(i64 %p0, i64 %p1) nounwind memory(none)") != null);

    // 3. Verify NIR dynamic-aliasing interpreter executes `main()` == 42
    const main_val = try cu.runMainInterp(gpa, 10000);
    try std.testing.expectEqual(@as(u64, 42), main_val.int);
}

test "impl visibility depends on the presence of a trait" {
    try expectDiagnostic(
        \\trait Read { fn read(&self) -> u32 }
        \\struct S { x: u32 }
        \\pub impl Read for S { fn read(&self) -> u32 = self.x }
        \\fn instance(type: &S) -> u32 = type.read()
    , null);
    try expectDiagnostic("struct S {}\npub impl S {}", .syntax_error);
}

fn expectDiagnostic(source: []const u8, expected: ?base.DiagCode) !void {
    const gpa = std.testing.allocator;
    var cu = try pipeline.CompileUnit.init(gpa);
    defer cu.deinit(gpa);
    try cu.compileAll(gpa, "regression.mt", source);
    if (if (expected) |code| !cu.diags.hasCode(code) else cu.diags.hasErrors()) {
        const message = try cu.diags.formatAll(gpa, &cu.source_map);
        defer gpa.free(message);
        std.debug.print("Unexpected diagnostics for {s}\n{s}\n", .{ source, message });
        return error.TestUnexpectedResult;
    }
}

// -----------------------------------------------------------------------------
// v0.1.0 Design Decision Regression Tests
// -----------------------------------------------------------------------------

test "v0.1.0: pub boundary uses declared from contract (conservative when omitted)" {
    const defs =
        \\pub struct Header { pub title: u32, secret: u32 }
        \\pub struct Document { pub header: Header, pub body: u32 }
        \\
    ;
    // Private helper infers field path `d.header.title` without `from`:
    try expectDiagnostic(defs ++
        \\fn priv_title(d: &Document) -> &u32 { &d.header.title }
        \\fn ok(d: &mut Document) -> u32 { t = priv_title(&*d); d.body := 0; *t }
    , null);

    // `pub fn` WITHOUT `from` is conservative (borrows all of `d`), so modifying `d.body` conflicts!
    try expectDiagnostic(defs ++
        \\pub fn pub_title_unannotated(d: &Document) -> &u32 { &d.header.title }
        \\fn fail(d: &mut Document) -> u32 { t = pub_title_unannotated(&*d); d.body := 0; *t }
    , .borrow_conflict);

    // `pub fn` WITH explicit `from d.header.title` allows sibling mutation:
    try expectDiagnostic(defs ++
        \\pub fn pub_title_declared(d: &Document) -> &u32 from d.header.title { &d.header.title }
        \\fn ok(d: &mut Document) -> u32 { t = pub_title_declared(&*d); d.body := 0; *t }
    , null);

    // A free public function cannot expose Header.secret.
    try expectDiagnostic(defs ++
        \\pub fn bad_secret(d: &Document) -> &u32 from d.header.secret { &d.header.secret }
    , .private_field_in_from);
}

test "v0.1.0: disjoint split allows simultaneous mutation of pieces while blocking parent access" {
    const defs =
        \\extern fn split_pair(s: &mut u32) -> (&mut u32, &mut u32) from disjoint s
        \\
    ;
    // Simultaneous mutation of disjoint components `a` and `b` MUST PASS!
    try expectDiagnostic(defs ++
        \\fn ok(x: &mut u32) -> u32 {
        \\    (a, b) = unsafe { split_pair(&mut *x) }
        \\    *a := 1
        \\    *b := 2
        \\    *a + *b
        \\}
    , null);

    // Mutating parent `x` while disjoint piece `b` is still live MUST REJECT!
    try expectDiagnostic(defs ++
        \\fn bad_parent(x: &mut u32) -> u32 {
        \\    (a, b) = unsafe { split_pair(&mut *x) }
        \\    *a := 1
        \\    *x := 9
        \\    *b
        \\}
    , .borrow_conflict);

    // Safe function cannot declare `from disjoint` without `unsafe`:
    try expectDiagnostic(
        \\fn bad_safe(x: &mut u32) -> (&mut u32, &mut u32) from disjoint x { (x, x) }
    , .unsafe_required);

    // `from disjoint *it` splits contents of a view-kind pointee (`IterMut`):
    try expectDiagnostic(
        \\view struct IterMut { rest: &mut [u32] }
        \\extern fn next_mut(it: &mut IterMut) -> Option<&mut u32> from disjoint *it
        \\fn ok_iter(it: &mut IterMut) -> u32 {
        \\    a = unsafe { next_mut(&mut *it) }
        \\    b = unsafe { next_mut(&mut *it) }
        \\    match (a, b) {
        \\        (Some(p), Some(q)) -> { *p := 1; *q := 2; *p + *q }
        \\        _ -> 0
        \\    }
        \\}
    , null);
}

test "v0.1.0: safe exclusive reborrow through &mut cannot escape with from *b" {
    // Returning `&mut **b` locks `b` itself; claiming `from *b` would allow safe `&mut` aliasing!
    try expectDiagnostic(
        \\fn dup_bad(b: &mut &mut u32) -> &mut u32 from *b { &mut **b }
    , .origin_bound_violation);

    // Returning `&**b` (shared view) with `from *b` is sound and allowed!
    try expectDiagnostic(
        \\fn read_ok(b: &mut &u32) -> &u32 from *b { *b }
    , null);
}

test "v0.1.0: tuple returns preserve per-component origins" {
    const defs =
        \\struct Pair { a: u32, b: u32 }
        \\fn both(p: &Pair) -> (&u32, &u32) { (&p.a, &p.b) }
        \\
    ;
    // After `b` is dead, mutating `p.b` while `a` is still live MUST PASS because origins are per-component!
    try expectDiagnostic(defs ++
        \\fn ok(p: &mut Pair) -> u32 {
        \\    (a, b) = both(&*p)
        \\    n = *b
        \\    p.b := 9
        \\    *a + n
        \\}
    , null);

    // Mutating `p.a` while `a` is live MUST STILL REJECT!
    try expectDiagnostic(defs ++
        \\fn bad(p: &mut Pair) -> u32 {
        \\    (a, b) = both(&*p)
        \\    n = *b
        \\    p.a := 9
        \\    *a + n
        \\}
    , .borrow_conflict);
}

test "v0.1.0: local shadowing enables clean linear state transitions" {
    const gpa = std.testing.allocator;
    const src =
        \\linear struct State { v: u32 }
        \\fn step(s: State, delta: u32) -> State {
        \\    State(v: cur) = s
        \\    State(v: cur + delta)
        \\}
        \\fn finish(s: State) -> u32 {
        \\    State(v: cur) = s
        \\    cur
        \\}
        \\fn main() -> u32 {
        \\    s = State(v: 10)
        \\    s = step(s, 20)
        \\    s = step(s, 12)
        \\    finish(s)
        \\}
    ;
    var cu = try pipeline.CompileUnit.init(gpa);
    defer cu.deinit(gpa);
    try cu.compileAll(gpa, "shadow.mt", src);
    try std.testing.expect(!cu.diags.hasErrors());
}

test "v0.1.0: method receivers and mutable closures auto-borrow; named args restricted to constructors" {
    const gpa = std.testing.allocator;
    const method_src =
        \\struct Body { n: u32 }
        \\struct Document { title: u32, body: Body }
        \\impl Body { fn normalize(&mut self) { self.n := 0 } }
        \\fn show(t: &u32) -> u32 { *t }
        \\fn example(d: &mut Document) -> u32 {
        \\    t = &d.title
        \\    d.body.normalize()
        \\    show(t)
        \\}
        \\fn main() -> u32 {
        \\    mut doc = Document(title: 42, body: Body(n: 9))
        \\    example(&mut doc)
        \\}
    ;
    var cu = try pipeline.CompileUnit.init(gpa);
    defer cu.deinit(gpa);
    try cu.compileAll(gpa, "method_auto.mt", method_src);
    try std.testing.expect(!cu.diags.hasErrors());
    try std.testing.expectEqual(@as(u64, 42), (try cu.runMainInterp(gpa, 10000)).int);

    // Calling mutating method on immutable binding MUST fail
    try expectDiagnostic(
        \\struct Body { n: u32 }
        \\impl Body { fn normalize(&mut self) { self.n := 0 } }
        \\fn bad() { b = Body(n: 1); b.normalize() }
    , .borrow_conflict);

    // Mutable closure call `f(x)` works on `mut f`, rejected on immutable `f`
    try expectDiagnostic(
        \\fn apply<g: mut u32 -> u32>(mut f: g, x: u32) -> u32 = f(x)
    , null);
    try expectDiagnostic(
        \\fn apply_bad<g: mut u32 -> u32>(f: g, x: u32) -> u32 = f(x)
    , .borrow_conflict);

    // Explicit turbofish `::<&mut u32>` works seamlessly
    try expectDiagnostic(
        \\fn id<t: ?Escape>(x: t) -> t = x
        \\fn use_id(x: &mut u32) -> &mut u32 = id::<&mut u32>(x)
    , null);

    // Named args rejected on regular functions, allowed on constructors
    try expectDiagnostic(
        \\fn add(a: u32, b: u32) -> u32 = a + b
        \\fn bad() -> u32 = add(a: 1, b: 2)
    , .invalid_named_argument);
}

test "view permissions, heap escape and generic bounds hold at call sites" {
    try expectDiagnostic("fn f() -> Box<&u32> { x=42; box(&x) }", .escape_violation);
    try expectDiagnostic("fn f(x:&u32) { *x:=42 }", .borrow_conflict);
    try expectDiagnostic("fn f(x:& &mut u32) { **x:=42 }", .borrow_conflict);
    try expectDiagnostic("fn f(x:&u32) -> &mut u32 { &mut *x }", .borrow_conflict);
    try expectDiagnostic("fn f() { x=1; x:=2 }", .borrow_conflict);
    try expectDiagnostic("fn f() { mut x: u32 =1; x:=2 }", null);
    try expectDiagnostic("linear struct Token { x:u32 }; fn drop_it<t>(x:t) {}; fn f(t:Token) { drop_it(t) }", .trait_not_implemented);
    try expectDiagnostic("fn store<t: ?Escape>(x:t) -> Box<t> { box(x) }", .escape_violation);
    try expectDiagnostic("fn keep<t: ?Escape>(x:t) -> t { x }; fn f(p:&u32) { _ = keep(p) }", null);
}

test "calls enforce argument types, arity and unsafe capability" {
    try expectDiagnostic("fn f(op:fn (u32 -> u32)) -> u32 { op(false) }", .type_mismatch);
    try expectDiagnostic("fn f(op:fn (u32 -> u32)) -> u32 { op(12) }", null);
    try expectDiagnostic("fn id(x:u32)->u32{x}; fn f()->u32{id()}", .type_mismatch);
    try expectDiagnostic("extern fn op()->u32\nfn f()->u32 { g=op; g() }", .unsafe_required);
    try expectDiagnostic("extern fn op()->u32\nfn f()->u32 { g=op; unsafe { g() } }", null);
}

test "reserved v0.2 features produce a scope diagnostic" {
    for ([_][]const u8{
        "fn f<t: Send>() {}",       "fn f<t: Share>() {}",     "fn f<t: Move>() {}",      "fn f<t: ?Move>() {}",
        "fn f(x: IrqLock<u32>) {}", "fn f(x: Mutex<u32>) {}",  "fn f(x: Atomic<u32>) {}", "fn f(x: UnsafeCell<u32>) {}",
        "fn f(x: Mmio<u32>) {}",    "fn f(x: Reg<u8, RO>) {}", "fn f(x: Box<u32, A>) {}", "fn f(x: Vec<u32, A>) {}",
        "fn f<t: Allocator>() {}",  "fn f(x: &dyn (Show)) {}", "fn f<t>(x: t.Item) {}",   "fn f<t>() where t.Item: Escape {}",
        "use a.b",                  "module a; module b",
    }) |src| try expectDiagnostic(src, .unsupported_feature);
}

test "field move paths distinguish siblings and reinitialization" {
    const defs = "struct T { n:u32 }; struct P { a:T,b:T }; fn take(x:T) {}; ";
    try expectDiagnostic(defs ++ "fn f(p:P){ take(p.a); take(p.a) }", .use_of_moved_value);
    try expectDiagnostic(defs ++ "fn f(p:P){ take(p.a); take(p.b) }", null);
    try expectDiagnostic(defs ++ "fn f(x:P){ mut p=x; take(p.a); p.a:=T(n:2); take(p.a) }", null);
    try expectDiagnostic(defs ++ "fn all(x:P) {}; fn f(x:P){ mut p=x; all(p); p.a:=T(n:2); take(p.b) }", .use_of_moved_value);
    try expectDiagnostic(defs ++ "fn all(x:P) {}; fn f(x:P){ mut p=x; all(p); p.a:=T(n:2); p.b:=T(n:3); all(p) }", null);
    try expectDiagnostic("fn init(p:&out u32){ *p:=42 }", null);
    try expectDiagnostic("fn init(p:&out u32){}", .out_param_uninit);
}

test "immutable static requires a compatible literal" {
    try expectDiagnostic("static VAL: u32 = 42", null);
    try expectDiagnostic("static BAD_PTR: *u32 = 0", .type_mismatch);
}

test "scalar match, dereference and monomorphization retain concrete operand types" {
    const gpa = std.testing.allocator;
    var cu = try pipeline.CompileUnit.init(gpa);
    defer cu.deinit(gpa);
    try cu.compileAll(gpa, "values.mt",
        \\fn id<t>(x:t)->t{x}
        \\fn init(p:&out u32){*p:=7}
        \\fn get(p:&u32)->u32{*p}
        \\fn main()->u32{mut x:u32=0; init(&out x); if id(true) { match id(get(&x)) {7 if false->10;7->11;_->22} } else {33}}
    );
    try std.testing.expect(!cu.diags.hasErrors());
    try std.testing.expectEqual(@as(u64, 11), (try cu.runMainInterp(gpa, 10000)).int);
    const ir = cu.llvm_art.?.ir_text;
    for ([_][]const u8{ "switch i32", "load ptr, ptr %slot_0", "define i32 @.mutual.fn.id.inst.", "define i1 @.mutual.fn.id.inst." }) |literal|
        try std.testing.expect(std.mem.indexOf(u8, ir, literal) != null);
}

test "mutable parameters and stores run through NIR" {
    const gpa = std.testing.allocator;
    var cu = try pipeline.CompileUnit.init(gpa);
    defer cu.deinit(gpa);
    const source =
        \\fn reduce(mut n: u32) -> u32 {
        \\    n %= 10
        \\    n
        \\}
        \\fn main() -> u32 {
        \\    mut result = reduce(37)
        \\    result := result + 35
        \\    result
        \\}
    ;
    try cu.compileAll(gpa, "surface.mt", source);
    try std.testing.expect(!cu.diags.hasErrors());
    try std.testing.expectEqual(@as(u64, 42), (try cu.runMainInterp(gpa, 10000)).int);
}

fn expectDesignExample(comptime file: []const u8) !void {
    const source = @embedFile("testdata/design/" ++ file);
    const header = source[0..std.mem.indexOfScalar(u8, source, '\n').?];
    const gpa = std.testing.allocator;
    var cu = try pipeline.CompileUnit.init(gpa);
    defer cu.deinit(gpa);
    try cu.compileAll(gpa, file, source);

    if (std.mem.startsWith(u8, header, "-- rejects ")) {
        const code = std.meta.stringToEnum(base.DiagCode, header["-- rejects ".len..]) orelse
            return error.UnknownExpectedDiagnostic;
        for (cu.diags.items.items) |diag| {
            if (diag.severity == .@"error") {
                try std.testing.expectEqual(code, diag.code);
                return;
            }
        }
        return error.ExpectedRejection;
    }
    if (cu.diags.hasErrors()) {
        const message = try cu.diags.formatAll(gpa, &cu.source_map);
        defer gpa.free(message);
        std.debug.print("{s}", .{message});
        return error.ExpectedSuccessfulCompilation;
    }
    if (std.mem.eql(u8, header, "-- accepts")) return;
    try std.testing.expect(std.mem.startsWith(u8, header, "-- returns "));
    const expected = try std.fmt.parseInt(u64, header["-- returns ".len..], 10);
    const actual = try cu.runMainInterp(gpa, 10000);
    try std.testing.expect(actual == .int);
    try std.testing.expectEqual(expected, actual.int);
}

test "design: dangling ok" {
    try expectDesignExample("dangling_ok.mt");
}

test "design: dangling reject" {
    try expectDesignExample("dangling_reject.mt");
}

test "design: linear token ok" {
    try expectDesignExample("linear_token_ok.mt");
}

test "design: linear token reject" {
    try expectDesignExample("linear_token_reject.mt");
}

test "design: out init ok" {
    try expectDesignExample("out_init_ok.mt");
}

test "design: out init reject" {
    try expectDesignExample("out_init_reject.mt");
}

test "design: return origin ok" {
    try expectDesignExample("return_origin_ok.mt");
}

test "design: return origin reject" {
    try expectDesignExample("return_origin_reject.mt");
}

test "design: view write ok" {
    try expectDesignExample("view_write_ok.mt");
}

test "design: view write reject" {
    try expectDesignExample("view_write_reject.mt");
}

test "scalar programs reject invalid operand types, guards, patterns and literals" {
    for ([_][]const u8{
        "fn main() -> bool = true == 0",
        "fn main() -> bool = not 7",
        "fn main() -> bool = 1 and 2",
        "fn main() -> bool = true + false",
        "fn main() -> u32 = match 1 { true -> 1; _ -> 0 }",
        "fn f(x: u32) -> u32 = match x { 1 if 7 -> 1; _ -> 0 }",
        "fn small(x: u8) -> bool = match x { 256 -> true; _ -> false }",
        "fn main() -> u8 = 256",
        "fn main() -> i8 = -129",
    }) |source| try expectDiagnostic(source, .type_mismatch);
    try expectDiagnostic("fn main() -> u64 = 18446744073709551616", .syntax_error);
}

test "execution targets diagnose unsupported syntax before lowering" {
    const gpa = std.testing.allocator;
    for ([_][]const u8{
        "fn main(n: u32) -> u32 = n",
        "extern fn get() -> u32; fn main() -> u32 = unsafe { get() }",
    }) |source| {
        var cu = try pipeline.CompileUnit.init(gpa);
        defer cu.deinit(gpa);
        try cu.compile(gpa, "execution.mt", source, .standalone);
        try std.testing.expect(cu.diags.hasCode(.unsupported_feature));
        try std.testing.expect(cu.nir_mod == null);
    }
}

test "design: a1 direct" {
    try expectDesignExample("a1_direct.mt");
}

test "design: a2 direct" {
    try expectDesignExample("a2_direct.mt");
}

test "design: a3 direct" {
    try expectDesignExample("a3_direct.mt");
}

test "design: b1 direct" {
    try expectDesignExample("b1_direct.mt");
}

test "design: a1 extracted" {
    try expectDesignExample("a1_extracted.mt");
}

test "design: a2 extracted" {
    try expectDesignExample("a2_extracted.mt");
}

test "design: a3 extracted" {
    try expectDesignExample("a3_extracted.mt");
}

test "design: b1 extracted" {
    try expectDesignExample("b1_extracted.mt");
}

test "design: a1 composed" {
    try expectDesignExample("a1_composed.mt");
}

test "design: a2 composed" {
    try expectDesignExample("a2_composed.mt");
}

test "design: a3 composed" {
    try expectDesignExample("a3_composed.mt");
}

test "design: b2 narrow" {
    try expectDesignExample("b2_narrow.mt");
}

test "design: c1 sibling direct" {
    try expectDesignExample("c1_sibling_direct.mt");
}

test "design: c1 whole direct" {
    try expectDesignExample("c1_whole_direct.mt");
}

test "design: c2 reinit direct" {
    try expectDesignExample("c2_reinit_direct.mt");
}

test "design: e1 direct a" {
    try expectDesignExample("e1_direct_a.mt");
}

test "design: e1 direct b" {
    try expectDesignExample("e1_direct_b.mt");
}

test "design: c1 sibling extracted" {
    try expectDesignExample("c1_sibling_extracted.mt");
}

test "design: c1 whole extracted" {
    try expectDesignExample("c1_whole_extracted.mt");
}

test "design: c2 reinit extracted" {
    try expectDesignExample("c2_reinit_extracted.mt");
}

test "design: e1 extracted a" {
    try expectDesignExample("e1_extracted_a.mt");
}

test "design: e1 extracted b" {
    try expectDesignExample("e1_extracted_b.mt");
}

test "design: d1 out" {
    try expectDesignExample("d1_out.mt");
}

test "design: d2 out" {
    try expectDesignExample("d2_out.mt");
}

test "from paths constrain implementations and bodyless calls" {
    const defs = "struct H { a:u32,b:u32 }; ";
    try expectDiagnostic(defs ++ "fn get(h:&H)->&u32 from h.b { &h.a }", .origin_bound_violation);
    try expectDiagnostic(defs ++ "fn get(h:&H)->&u32 from h.x { &h.a }", .unresolved_name);
    const external = defs ++ "extern fn get(h:&H)->&u32 from h.b; fn f(h:&mut H)->u32 { v=unsafe { get(&*h) }; ";
    try expectDesignExample("from_bodyless.mt");
    try expectDiagnostic(external ++ "h.b:=0; *v }", .borrow_conflict);
}

test "a local view reborrow retains only the returned field" {
    const defs = "struct H { a:u32,b:u32 }; fn get(h:&H)->&u32{&h.b}; fn f(x:H)->u32 { mut h=x; r=&mut h; v=get(&*r); ";
    try expectDiagnostic(defs ++ "r.a:=0; *v }", null);
    try expectDiagnostic(defs ++ "r.b:=0; *v }", .borrow_conflict);
    try expectDiagnostic(defs ++ "h.b:=0; *v }", .borrow_conflict);
}

test "an index widens the origin even across another field accessor" {
    const defs = "struct H { a:u32,b:u32 }; struct Doc { items:[H; 2],n:u32 }; fn first(d:&Doc)->&H{&d.items[0]}; fn field(h:&H)->&u32{&h.b}; fn f(d:&mut Doc)->u32{v=field(first(&*d)); ";
    try expectDiagnostic(defs ++ "d.n:=3; *v}", null);
    try expectDiagnostic(defs ++ "d.items[0].b:=3; *v}", .borrow_conflict);
}

test "reborrows across 32 branch joins share derived loans" {
    const gpa = std.testing.allocator;
    var source: std.ArrayList(u8) = .empty;
    defer source.deinit(gpa);
    try source.appendSlice(gpa, "pub fn f(x:&u32,b:bool)->&u32 from x { r0=x;\n");
    for (0..32) |i| {
        try source.print(gpa, "r{d}=if b {{ &*r{d} }} else {{ &*r{d} }};\n", .{ i + 1, i, i });
    }
    try source.appendSlice(gpa, "r32 }");
    try expectDiagnostic(source.items, null);
}

test "design: view content reject" {
    try expectDesignExample("view_content_reject.mt");
}

test "design: view content ok" {
    try expectDesignExample("view_content_ok.mt");
}

test "design: view local reject" {
    try expectDesignExample("view_local_reject.mt");
}

test "design: view local ok" {
    try expectDesignExample("view_local_ok.mt");
}

test "design: view local direct reject" {
    try expectDesignExample("view_local_direct_reject.mt");
}

test "design: view local direct ok" {
    try expectDesignExample("view_local_direct_ok.mt");
}

test "design: view parent reject" {
    try expectDesignExample("view_parent_reject.mt");
}

test "design: view parent ok" {
    try expectDesignExample("view_parent_ok.mt");
}

test "design: view reassign reject" {
    try expectDesignExample("view_reassign_reject.mt");
}

test "design: view reassign ok" {
    try expectDesignExample("view_reassign_ok.mt");
}

test "design: constructor named" {
    try expectDesignExample("constructor_named.mt");
}

test "design: constructor order" {
    try expectDesignExample("constructor_order.mt");
}

test "design: view content through a local" {
    try expectDesignExample("view_content_local_reject.mt");
}

test "named constructor fields must match the declaration" {
    const defs = "struct D { a:u32,b:u32 }; fn main()->u32{x=";
    try expectDiagnostic(defs ++ "D(a:1,a:2); x.a}", .type_mismatch);
    try expectDiagnostic(defs ++ "D(b:2); x.a}", .type_mismatch);
}

test "design: hold local reject" {
    try expectDesignExample("hold_local_reject.mt");
}

test "design: hold write reject" {
    try expectDesignExample("hold_write_reject.mt");
}

test "design: hold ok" {
    try expectDesignExample("hold_ok.mt");
}

test "design: holder field reject" {
    try expectDesignExample("holder_field_reject.mt");
}

test "design: holder bound reject" {
    try expectDesignExample("holder_bound_reject.mt");
}

test "design: holder bound ok" {
    try expectDesignExample("holder_bound_ok.mt");
}

test "design: holder content reject" {
    try expectDesignExample("holder_content_reject.mt");
}

test "design: shared content reject" {
    try expectDesignExample("shared_content_reject.mt");
}

test "design: extern implicit reject" {
    try expectDesignExample("extern_implicit_reject.mt");
}

test "design: extern wide reject" {
    try expectDesignExample("extern_wide_reject.mt");
}

test "design: extern field reject" {
    try expectDesignExample("extern_field_reject.mt");
}

test "design: extern field ok" {
    try expectDesignExample("extern_field_ok.mt");
}

test "design: tail result reject" {
    try expectDesignExample("tail_result_reject.mt");
}

test "design: tail result ok" {
    try expectDesignExample("tail_result_ok.mt");
}

test "design: branch dead" {
    try expectDesignExample("branch_dead.mt");
}

test "design: branch live" {
    try expectDesignExample("branch_live.mt");
}

test "design: content composed" {
    try expectDesignExample("content_composed.mt");
}

test "regression #1: pub fn tuple return and tuple param origins reject UAF" {
    try expectDiagnostic(
        \\pub fn pair(x: &u32, y: &u32) -> (&u32, &u32) { (x, y) }
        \\fn bad(y: &u32) -> &u32 {
        \\    x: u32 = 1
        \\    (a, _) = pair(&x, y)
        \\    a
        \\}
    , .dangling_return_view);

    try expectDiagnostic(
        \\fn fst(t: (&u32, &u32)) -> &u32 {
        \\    (a, _) = t
        \\    a
        \\}
        \\fn bad(y: &u32) -> &u32 {
        \\    x: u32 = 1
        \\    fst((&x, y))
        \\}
    , .dangling_return_view);
}

test "regression #2: implicit shared borrow tracks origin and rejects UAF and aliasing" {
    try expectDiagnostic(
        \\fn uaf() -> &u32 {
        \\    x: u32 = 42
        \\    x
        \\}
    , .dangling_return_view);

    try expectDiagnostic(
        \\fn alias_err() -> u32 {
        \\    mut x: u32 = 1
        \\    r: &u32 = x
        \\    x := 2
        \\    *r
        \\}
    , .borrow_conflict);

    try expectDiagnostic(
        \\fn read(p: &u32) -> u32 { *p }
        \\fn main() -> u32 {
        \\    x: u32 = 7
        \\    read(x)
        \\}
    , null);
}

test "regression #3: become tail-call enforces from bounds, linear moves, and out init" {
    try expectDiagnostic(
        \\fn id_ref(x: &u32) -> &u32 { x }
        \\pub fn bad_from(a: &u32, b: &u32) -> &u32 from a {
        \\    become id_ref(b)
        \\}
    , .origin_bound_violation);

    try expectDiagnostic(
        \\linear struct Tok {}
        \\fn take2(a: Tok, b: Tok) {}
        \\fn bad(t: Tok) {
        \\    become take2(t, t)
        \\}
    , .use_of_moved_value);

    try expectDiagnostic(
        \\fn noop() {}
        \\fn bad(x: &out u32) {
        \\    become noop()
        \\}
    , .out_param_uninit);
}

test "an early return during become releases the staged Box" {
    const gpa = std.testing.allocator;
    var cu = try pipeline.CompileUnit.init(gpa);
    defer cu.deinit(gpa);
    try cu.compileAll(gpa, "tail_drop.mt",
        \\fn go() -> Option<u32> { o: Option<u32> = None; become take(box(3), o?) }
        \\fn take(t: Box<u32>, x: u32) -> Option<u32> = Some(x + unbox(t))
    );
    try std.testing.expect(!cu.diags.hasErrors());
    var vm = try pipeline.interp.Interpreter.init(gpa, &cu.nir_mod.?, 1000);
    defer vm.deinit();
    _ = try vm.runFunction(@fromBackingInt(0), &.{});
    try std.testing.expectEqualSlices(bool, &.{true}, vm.freed.items);
}

test "regression #4: struct pattern destructuring preserves view origins and runtime values" {
    try expectDiagnostic(
        \\view struct Hold { r: &u32 }
        \\fn bad() -> &u32 {
        \\    x: u32 = 1
        \\    h = Hold(r: &x)
        \\    Hold(r: p) = h
        \\    p
        \\}
    , .dangling_return_view);

    const gpa = std.testing.allocator;
    var cu = try pipeline.CompileUnit.init(gpa);
    defer cu.deinit(gpa);
    try cu.compileAll(gpa, "struct_pat_val.mt",
        \\struct Pair { a: u32, b: u32 }
        \\fn main() -> u32 {
        \\    p = Pair(a: 10, b: 32)
        \\    Pair(a: x, b: y) = p
        \\    x + y
        \\}
    );
    try std.testing.expect(!cu.diags.hasErrors());
    const val = try cu.runMainInterp(gpa, 10000);
    try std.testing.expectEqual(@as(u64, 42), val.int);
}

test "regression #5: indirect and extern calls conservatively flow view args into &mut V" {
    try expectDiagnostic(
        \\fn bad(f: fn ((&mut &u32, &u32) -> ()), dst: &mut &u32) {
        \\    x: u32 = 1
        \\    f(&mut dst, &x)
        \\}
    , .dangling_return_view);

    try expectDiagnostic(
        \\extern fn ext_store(dst: &mut &u32, src: &u32)
        \\fn bad(dst: &mut &u32) {
        \\    x: u32 = 1
        \\    unsafe { ext_store(&mut dst, &x) }
        \\}
    , .dangling_return_view);

    try expectDiagnostic(
        \\fn bad_local(f: fn ((&mut &u32, &u32) -> ())) -> u32 {
        \\    mut x: u32 = 1
        \\    y: u32 = 2
        \\    mut v: &u32 = &y
        \\    f(&mut v, &x)
        \\    x := 9
        \\    *v
        \\}
    , .borrow_conflict);
}

test "regression #6: linear leaks caught on return, loop break, unbound temp, and overwrite" {
    try expectDiagnostic(
        \\linear struct Tok {}
        \\fn mk() -> Tok { Tok() }
        \\fn bad_ret(t: Tok) {
        \\    return
        \\}
    , .linear_not_consumed);

    try expectDiagnostic(
        \\linear struct Tok {}
        \\fn mk() -> Tok { Tok() }
        \\fn bad_loop() {
        \\    loop {
        \\        t = mk()
        \\        break
        \\    }
        \\}
    , .linear_not_consumed);

    try expectDiagnostic(
        \\linear struct Tok {}
        \\fn mk() -> Tok { Tok() }
        \\fn bad_temp() {
        \\    mk()
        \\    ()
        \\}
    , .linear_not_consumed);

    try expectDiagnostic(
        \\linear struct Tok {}
        \\fn mk() -> Tok { Tok() }
        \\fn bad_overwrite(p: &mut Tok) {
        \\    *p := mk()
        \\}
    , .linear_not_consumed);

    try expectDiagnostic(
        \\linear struct Tok {}
        \\fn mk() -> Tok { Tok() }
        \\fn consume(t: Tok) { Tok() = t }
        \\fn ok_swap(p: &mut Tok) {
        \\    old = *p
        \\    *p := mk()
        \\    consume(old)
        \\}
    , null);
}

test "regression #7: capturing or mut/once closures cannot unify with fn pointer" {
    try expectDiagnostic(
        \\fn apply(f: fn (u32 -> u32), x: u32) -> u32 { f(x) }
        \\fn bad() -> u32 {
        \\    k: u32 = 5
        \\    apply(x -> x + k, 1)
        \\}
    , .closure_capture_error);

    try expectDiagnostic(
        \\fn apply(f: fn (u32 -> u32), x: u32) -> u32 { f(x) }
        \\fn bad() -> u32 {
        \\    mut k: u32 = 5
        \\    apply(x -> { k += x; k }, 1)
        \\}
    , .closure_capture_error);
}

test "regression #9: non-move mutating closure captures view and prevents escape or aliasing" {
    try expectDiagnostic(
        \\fn bad() -> Box<dyn ((mut u32 -> u32) + Escape)> {
        \\    mut n: u32 = 0
        \\    box(x -> { n += x; n })
        \\}
    , .escape_violation);

    try expectDiagnostic(
        \\fn bad() -> u32 {
        \\    mut n: u32 = 0
        \\    mut f = (x: u32) -> { n += x; n }
        \\    n := 5
        \\    f(1)
        \\}
    , .borrow_conflict);
}

test "regression #10-#12: nested generic >> ASI, callable bounds, dyn generics, enum copy, strict ASI" {
    try expectDiagnostic(
        \\enum Tree<t> { Leaf, Node(t) }
        \\alias T = Box<Tree<u32>>
        \\fn main() -> u32 { 0 }
    , null);

    try expectDiagnostic(
        \\fn for_each<a, f: mut &a -> ()>(x: &a, mut cb: f) { cb(x) }
        \\fn main() -> u32 { 0 }
    , null);

    try expectDiagnostic(
        \\fn take_dyn(x: &dyn (Iterator<u32> + Escape)) {}
    , .unsupported_feature);

    try expectDiagnostic(
        \\fn bad_fnptr(f: fn (mut u32 -> u32)) {}
    , .syntax_error);

    try expectDiagnostic(
        \\copy enum Color { Red, Green }
        \\fn dup(c: Color) -> (Color, Color) { (c, c) }
    , null);

    try expectDiagnostic(
        \\fn bad_break() {
        \\    loop {
        \\        break
        \\        1
        \\    }
        \\}
    , .syntax_error);
}

test "regression #13-#16: pub from visibility, nested disjoint split, modifiers, unbox pinned, mut reborrow" {
    try expectDiagnostic(
        \\struct Priv { pub x: u32 }
        \\pub fn leak_priv(p: &Priv) -> &u32 from p.x { &p.x }
    , .private_field_in_from);

    try expectDiagnostic(
        \\pub struct PubStruct { x: u32 }
        \\pub fn leak_field(p: &PubStruct) -> &u32 from p.x { &p.x }
    , .private_field_in_from);

    try expectDiagnostic(
        \\extern fn split(s: &mut [u32]) -> (&mut [u32], &mut [u32]) from disjoint s
        \\fn ok_nested(s: &mut [u32]) {
        \\    (a, b) = unsafe { split(&mut s) }
        \\    (a1, a2) = unsafe { split(&mut a) }
        \\    a1[0] := 1
        \\    a2[0] := 2
        \\    b[0] := 3
        \\}
    , null);

    try expectDiagnostic(
        \\extern fn split(s: &mut [u32]) -> (&mut [u32], &mut [u32]) from disjoint s
        \\fn bad_nested(s: &mut [u32]) {
        \\    (a, b) = unsafe { split(&mut s) }
        \\    (a1, a2) = unsafe { split(&mut a) }
        \\    a[0] := 9
        \\    a1[0] := 1
        \\    a2[0] := 2
        \\    b[0] := 3
        \\}
    , .borrow_conflict);

    try expectDiagnostic(
        \\copy struct BadCopy { b: Box<u32> }
    , .trait_not_implemented);

    try expectDiagnostic(
        \\pinned struct PinVal { x: u32 }
        \\fn bad_unbox(b: Box<PinVal>) -> PinVal { unbox(b) }
    , .unsupported_feature);

    try expectDiagnostic(
        \\fn touch(x: &mut u32) { *x += 1 }
        \\fn ok_reborrow(p: &mut u32) {
        \\    touch(&mut p)
        \\    touch(&mut p)
        \\}
    , null);
}

test "invariants: mutual recursion SCC summary, polymorphic recursion, coherence, exhaustiveness" {
    // Mutually recursive private functions converge in SCC fixpoint and propagate origin
    try expectDiagnostic(
        \\fn f(a: &u32, b: &u32, n: u32) -> &u32 {
        \\    if n == 0 { a } else { g(a, b, n - 1) }
        \\}
        \\fn g(a: &u32, b: &u32, n: u32) -> &u32 {
        \\    if n == 0 { b } else { f(a, b, n - 1) }
        \\}
        \\fn caller(a: &u32) -> &u32 {
        \\    local: u32 = 9
        \\    f(a, &local, 1)
        \\}
    , .dangling_return_view);

    // Polymorphic recursion rejected in Stage 7 mono
    try expectDiagnostic(
        \\fn poly_rec<t>(x: t) -> u32 { poly_rec(box(x)) }
        \\fn main() -> u32 { x: u32 = 1; poly_rec(x) }
    , .polymorphic_recursion_requires_dyn);

    // Overlapping trait instance rejected
    try expectDiagnostic(
        \\trait Show { fn show(&self) -> u32 }
        \\struct Foo { x: u32 }
        \\impl Show for Foo { fn show(&self) -> u32 { self.x } }
        \\impl Show for Foo { fn show(&self) -> u32 { 0 } }
    , .overlapping_impl);

    // Match exhaustiveness on enum and bool
    try expectDiagnostic(
        \\enum Color { Red, Green, Blue }
        \\fn bad(c: Color) -> u32 { match c { Red -> 1; Green -> 2 } }
    , .non_exhaustive_match);
    try expectDiagnostic(
        \\fn bad_bool(b: bool) -> u32 { match b { true -> 1 } }
    , .non_exhaustive_match);

    // Nested fn cannot capture outer locals
    try expectDiagnostic(
        \\fn outer() -> u32 {
        \\    x: u32 = 1
        \\    fn inner() -> u32 { x }
        \\    inner()
        \\}
    , .closure_capture_error);
}

test "invariants: wrapping/saturating ops, loops, early return, drop strategies, NIR print, LLVM attrs" {
    const gpa = std.testing.allocator;
    const src =
        \\linear struct ZstTok {}
        \\fn consume_zst(t: ZstTok) { ZstTok() = t }
        \\pub fn with_mut_and_zst(p: &mut u32, t: ZstTok) -> u32 {
        \\    consume_zst(t)
        \\    *p += 1
        \\    *p
        \\}
        \\pub fn sat_wrap(a: u8, b: u8) -> u8 {
        \\    (a +| b) -% (a -| b)
        \\}
        \\fn sum_loop(n: u32) -> u32 {
        \\    mut i: u32 = 0
        \\    mut acc: u32 = 0
        \\    while i < n {
        \\        i += 1
        \\        if i == 3 { continue }
        \\        if i == 7 { break }
        \\        acc += i
        \\    }
        \\    acc
        \\}
        \\fn early_ret(x: u32) -> u32 {
        \\    if x > 10 { return 99 }
        \\    x + 1
        \\}
        \\fn tail_sum(n: u32, acc: u32) -> u32 {
        \\    if n == 0 { acc } else { become tail_sum(n - 1, acc + n) }
        \\}
        \\fn drop_cases(cond: bool) {
        \\    a = box(1)
        \\    b = box(2)
        \\    c = box(3)
        \\    _ = unbox(a)
        \\    if cond { _ = unbox(b) }
        \\    _ = &c
        \\}
        \\fn main() -> u32 {
        \\    -- sum_loop(10) = 1+2+4+5+6 = 18; early_ret(20) = 99; tail_sum(5, 0) = 15 -> 132
        \\    sum_loop(10) + early_ret(20) + tail_sum(5, 0)
        \\}
    ;
    var cu = try pipeline.CompileUnit.init(gpa);
    defer cu.deinit(gpa);
    try cu.compileAll(gpa, "invariants.mt", src);
    if (cu.diags.hasErrors()) {
        const msg = try cu.diags.formatAll(gpa, &cu.source_map);
        defer gpa.free(msg);
        std.debug.print("invariants.mt errors:\n{s}\n", .{msg});
    }
    try std.testing.expect(!cu.diags.hasErrors());

    // 1. Interpreter semantics
    try std.testing.expectEqual(@as(u64, 132), (try cu.runMainInterp(gpa, 10000)).int);

    // 2. NIR printer succeeds
    const nir_txt = try pipeline.nir.formatNirModule(gpa, &cu.nir_mod.?, &cu.interner);
    defer gpa.free(nir_txt);
    try std.testing.expect(std.mem.indexOf(u8, nir_txt, "fn @tail_sum") != null);

    // 3. Drop strategy elaboration covers noop, drop_flag, static_drop
    var saw_noop = false;
    var saw_flag = false;
    var saw_static = false;
    for (cu.checked.?.drop_plans) |plan| {
        for (plan) |dd| {
            switch (dd.strategy) {
                .noop => saw_noop = true,
                .drop_flag => saw_flag = true,
                .static_drop => saw_static = true,
            }
        }
    }
    try std.testing.expect(saw_noop and saw_flag and saw_static);

    // 4. LLVM IR attributes: noalias, nounwind, ZST param erasure, saturating clamp, musttail
    const ir = cu.llvm_art.?.ir_text;
    try std.testing.expect(std.mem.indexOf(u8, ir, "define i32 @.mutual.fn.with_mut_and_zst(ptr noalias %p0) nounwind") != null);
    try std.testing.expect(std.mem.indexOf(u8, ir, "define i8 @.mutual.fn.sat_wrap(i8 %p0, i8 %p1) nounwind") != null);
    try std.testing.expect(std.mem.indexOf(u8, ir, "@llvm.uadd.sat.i8") != null or std.mem.indexOf(u8, ir, "@llvm.sadd.sat.i8") != null);
    try std.testing.expect(std.mem.indexOf(u8, ir, "musttail call") != null);
}

test "Regression: static uppercase check, generic ref deref overwrite, and method arity" {
    const gpa = std.testing.allocator;
    // 1. Lowercase `static` name must be rejected by parser
    {
        var cu = try pipeline.CompileUnit.init(gpa);
        defer cu.deinit(gpa);
        try cu.compileAll(gpa, "bad_static.mt", "static bad: u32 = 1\n");
        try std.testing.expect(cu.diags.hasCode(.syntax_error));
    }
    // 2. Overwriting through generic `&mut t` instantiated with non-linear `u32` must succeed
    {
        var cu = try pipeline.CompileUnit.init(gpa);
        defer cu.deinit(gpa);
        try cu.compileAll(gpa, "gen_deref.mt",
            \\view struct MutHolder<t: ?Discard> { r: &mut t }
            \\fn write_u32(h: MutHolder<u32>) { *h.r := 42 }
        );
        try std.testing.expect(!cu.diags.hasErrors());
    }
    // 3. Method call with wrong argument count must be rejected
    {
        var cu = try pipeline.CompileUnit.init(gpa);
        defer cu.deinit(gpa);
        try cu.compileAll(gpa, "bad_method_arity.mt",
            \\struct Boxed { x: u32 }
            \\trait Ops { fn add(&self, n: u32) -> u32 }
            \\impl Ops for Boxed { fn add(&self, n: u32) -> u32 = self.x + n }
            \\fn bad(b: &Boxed) -> u32 = b.add(1, 2)
        );
        try std.testing.expect(cu.diags.hasCode(.type_mismatch));
    }
}

test "memory attributes require direct non-trapping parameter reads" {
    const gpa = std.testing.allocator;
    var cu = try pipeline.CompileUnit.init(gpa);
    defer cu.deinit(gpa);
    try cu.compileAll(gpa, "memory.mt",
        \\struct H { v: u32 }
        \\static G: u32 = 5
        \\fn direct(x: &u32) -> u32 = *x
        \\fn indirect(b: &Box<H>) -> u32 = b.v
        \\fn put(p: *mut u32) { unsafe { *p := 9 } }
        \\fn global() -> bool = G == 5
        \\fn checked(x: u32) -> u32 = x + 1
    );
    try std.testing.expect(!cu.diags.hasErrors());
    const ir = cu.llvm_art.?.ir_text;
    for ([_][]const u8{
        "@.mutual.fn.direct(ptr %p0) nounwind memory(argmem: read) {",
        "@.mutual.fn.indirect(ptr %p0) nounwind {",
        "@.mutual.fn.put(ptr %p0) nounwind {",
        "@.mutual.fn.global() nounwind {",
        "@.mutual.fn.checked(i32 %p0) nounwind {",
    }) |sig| try std.testing.expect(std.mem.indexOf(u8, ir, sig) != null);
}

test "codegen: vtable owned thunk must not over-read unpadded env buffer" {
    const gpa = std.testing.allocator;
    var cu = try pipeline.CompileUnit.init(gpa);
    defer cu.deinit(gpa);
    try cu.compileAll(gpa, "vtable_small.mt",
        \\struct One { a: u8 }
        \\fn main() -> u32 {
        \\    s = One(a: 7)
        \\    f: Box<dyn ((once () -> u32) + Escape)> = box(() -> { One(a) = s; widen(a) })
        \\    f()
        \\}
    );
    try std.testing.expect(!cu.diags.hasErrors());
    const ir = cu.llvm_art.?.ir_text;
    // A 1-byte owned capture is allocated with malloc(1), so the vtable thunk must not load
    // an 8-byte word array `[1 x i64]` directly from `%env`.
    try std.testing.expect(std.mem.indexOf(u8, ir, "load [1 x i64], ptr %env") == null);
}

test "codegen: entry shim return slot specifies alignment" {
    const gpa = std.testing.allocator;
    var cu = try pipeline.CompileUnit.init(gpa);
    defer cu.deinit(gpa);
    try cu.compileAll(gpa, "entry_align.mt",
        \\fn main() -> (u64, u64) = (1, 2)
    );
    try std.testing.expect(!cu.diags.hasErrors());
    const ir = cu.llvm_art.?.ir_text;
    try std.testing.expect(std.mem.indexOf(u8, ir, "%r.slot = alloca [16 x i8], align 8") != null);
}

test "check: try operator on Result<u32, u32> returning Result<&u32, u32> does not false-positive" {
    try expectDiagnostic(
        \\fn pick(x: &u32, r: Result<u32, u32>) -> Result<&u32, u32> {
        \\    _ = r?
        \\    Ok(x)
        \\}
        \\fn main() -> u32 {
        \\    x: u32 = 42
        \\    match pick(&x, Err(7)) { Ok(p) -> *p; Err(e) -> e }
        \\}
    , null);
}

test "check: enum payload move out of owned variant checks linear overwrite" {
    try expectDiagnostic(
        \\linear struct Tok { v: u32 }
        \\enum Wrap { Hold(Tok), Empty }
        \\fn bad() -> u32 {
        \\    mut w = Hold(Tok(v: 1))
        \\    w := Empty
        \\    0
        \\}
    , .linear_not_consumed);
}

test "struct and enum declarations preserve constructor and pattern syntax" {
    try expectDiagnostic(
        \\struct Tok {}
        \\copy struct Point { x: u32
        \\    pub y: u32, }
        \\enum Op<t> { Keep(id: t,), Pair(t, t,)
        \\    Stop, }
        \\alias P = Point
        \\fn type(p: P) -> Op<u32> {
        \\    Point(x, y) = p
        \\    Keep(id: x + y)
        \\}
        \\fn main() -> u32 = match type(Point(x: 1, y: 2)) {
        \\    Keep(id: n) -> n
        \\    Pair(a, b) -> a + b
        \\    Stop -> 0
        \\}
    , null);
    for ([_][]const u8{
        "struct T { u32 }",         "struct T { X: u32 }",       "struct T { x: u32 y: u32 }",
        "enum E {}",                "extern enum E { A }",       "enum E { A() }",
        "enum E { A(pub x: u32) }", "enum E { A(u32, y: u32) }", "enum E { A(x: u32, u32) }",
        "enum E { A B }",           "fn f() = T { f: 1 }",       "type " ++ "Old(x: u32)",
    }) |source| try expectDiagnostic(source, .syntax_error);
}

test "uppercase names are unique across top-level declarations in either order" {
    for ([_][]const u8{
        "enum E { E }",
        "enum E { A }; enum F { A }",
        "enum E { A }; struct A {}",
        "struct A {}; enum E { A }",
        "static A: u32 = 1; enum A { B }",
        "enum A { B }; static A: u32 = 1",
        "static A: u32 = 1; enum E { A }",
        "enum E { A }; static A: u32 = 1",
        "alias A = u32; enum E { A }",
    }) |source| try expectDiagnostic(source, .duplicate_definition);
}

test "V1: Stack.top exposes its own private items in the contract" {
    const gpa = std.testing.allocator;
    var cu = try pipeline.CompileUnit.init(gpa);
    defer cu.deinit(gpa);
    try cu.compileAll(gpa, "stack.mt",
        \\struct Stack {
        \\    items: [u64; 16],
        \\    sp: usize,
        \\}
        \\
        \\impl Stack {
        \\    pub fn new() -> Self = Self(items: [0; 16], sp: 0)
        \\
        \\    pub fn push(&mut self, v: u64) -> bool {
        \\        if self.sp >= 16 { return false }
        \\        self.items[self.sp] := v
        \\        self.sp += 1
        \\        true
        \\    }
        \\
        \\    pub fn top(&self) -> &u64 from self.items = &self.items[self.sp - 1]
        \\}
        \\
        \\fn main() -> u64 {
        \\    mut s = Stack.new()
        \\    s.push(7)                -- 점 호출: &mut self를 자동으로 빌린다
        \\    Stack.push(&mut s, 8)    -- 경로 호출: 일반 함수 호출과 같다
        \\    *s.top()
        \\}
    );
    try std.testing.expect(!cu.diags.hasErrors());
    try std.testing.expectEqual(@as(u64, 8), (try cu.runMainInterp(gpa, 10000)).int);
}

test "emit-summary distinguishes bodies, defaults and declarations" {
    const gpa = std.testing.allocator;
    var cu = try pipeline.CompileUnit.init(gpa);
    defer cu.deinit(gpa);
    try cu.compileAll(gpa, "summary.mt",
        \\struct S { a: u32, b: u32 }
        \\impl S { pub fn get(&self) -> &u32 = &self.a }
        \\fn read(s: &S) -> &u32 = s.get()
        \\struct W<t> { v: t }
        \\fn nested(w: &W<S>) -> &u32 = &w.v.a
        \\trait Show { fn show(&self) -> u32 }
        \\impl Show for S { fn show(&self) -> u32 = self.a }
        \\fn set(x: &out u32) { *x := 1 }
        \\extern fn store(dst: &mut &u32, src: &u32)
    );
    try std.testing.expect(!cu.diags.hasErrors());
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try pipeline.summary.emit(&cu, gpa, &out.writer);
    try std.testing.expectEqualStrings(
        \\S.get
        \\  body ret=[self.a] flow=[] init=[]
        \\  contract ret=[self, *self] flow=[] init=[]
        \\read
        \\  body ret=[*s] flow=[] init=[]
        \\  contract ret=[*s] flow=[] init=[]
        \\nested
        \\  body ret=[w.v.a] flow=[] init=[]
        \\  contract ret=[w.v.a] flow=[] init=[]
        \\trait Show.show
        \\  contract ret=[] flow=[] init=[]
        \\impl Show for S.show
        \\  body ret=[] flow=[] init=[]
        \\  contract ret=[] flow=[] init=[]
        \\set
        \\  body ret=[] flow=[] init=[x]
        \\  contract ret=[] flow=[] init=[x]
        \\store
        \\  contract ret=[] flow=[src -> content(dst)] init=[]
        \\
    , out.written());
}

test "V1: from checks the owner at each step, including non-receiver parameters" {
    const method =
        \\struct T { u: U }
        \\impl T { pub fn read(t: &T) -> &u32 from t.u.x = &t.u.x }
    ;
    try expectDiagnostic("pub struct U { x: u32 }\n" ++ method, .private_field_in_from);
    try expectDiagnostic("struct U { pub x: u32 }\n" ++ method, .private_field_in_from);
    try expectDiagnostic("pub struct U { pub x: u32 }\n" ++ method, null);
}

test "suggest only a from clause that resolves the borrow and respects visibility" {
    const gpa = std.testing.allocator;
    const fields = "struct S { a: u32, b: u32 }\n";
    const method = fields ++ "impl S { pub fn unused(&self) -> &u32 = &self.b; pub fn get(&self) -> &u32 ";
    const caller = "= &self.a }\nfn read(s: &mut S) -> u32 { t = s.get(); s.b := 0; *t }";
    var cu = try pipeline.CompileUnit.init(gpa);
    defer cu.deinit(gpa);
    try cu.compileAll(gpa, "suggest.mt", method ++ caller);
    try std.testing.expect(cu.diags.hasCode(.borrow_conflict));
    const note = cu.diags.items.items[cu.diags.items.items.len - 1];
    try std.testing.expectEqual(.note, note.severity);
    try std.testing.expectEqualStrings("consider adding `from self.a` to `get`", note.message);
    try expectDiagnostic(method ++ "from self.a " ++ caller, null);

    for ([_][]const u8{
        fields ++ "pub fn get(s: &S) -> &u32 = &s.a\nfn read(s: &mut S) -> u32 { t = get(&*s); s.b := 0; *t }",
        method ++ "= &self.b }\nfn read(s: &mut S) -> u32 { t = s.get(); s.b := 0; *t }",
    }) |source| {
        var bad = try pipeline.CompileUnit.init(gpa);
        defer bad.deinit(gpa);
        try bad.compileAll(gpa, "no-note.mt", source);
        try std.testing.expect(bad.diags.hasCode(.borrow_conflict));
        for (bad.diags.items.items) |d| try std.testing.expect(d.severity != .note);
    }
}

test "suggest the visible prefix when the inferred path crosses a private field" {
    const gpa = std.testing.allocator;
    const source =
        \\pub struct U { x: u32 }
        \\struct T { u: U, b: u32 }
        \\impl T { pub fn get(&self) -> &u32 = &self.u.x }
        \\fn read(t: &mut T) -> u32 { p = t.get(); t.b := 1; *p }
    ;
    var cu = try pipeline.CompileUnit.init(gpa);
    defer cu.deinit(gpa);
    try cu.compileAll(gpa, "prefix.mt", source);
    const note = cu.diags.items.items[cu.diags.items.items.len - 1];
    try std.testing.expectEqual(.note, note.severity);
    try std.testing.expectEqualStrings("consider adding `from self.u` to `get`", note.message);
}

test "a suggested from clause stops at the declared generic parameter" {
    const gpa = std.testing.allocator;
    var cu = try pipeline.CompileUnit.init(gpa);
    defer cu.deinit(gpa);
    try cu.compileAll(gpa, "generic.mt",
        \\pub struct S { pub a: u32 }
        \\pub struct W<t> { pub v: t, pub c: u32 }
        \\pub fn get(w: &W<S>) -> &u32 = &w.v.a
        \\fn read(w: &mut W<S>) -> u32 { t = get(&*w); w.c := 0; *t }
    );
    try std.testing.expect(cu.diags.hasCode(.borrow_conflict));
    const note = cu.diags.items.items[cu.diags.items.items.len - 1];
    try std.testing.expectEqualStrings("consider adding `from w.v` to `get`", note.message);
}
