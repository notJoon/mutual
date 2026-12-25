const std = @import("std");
const pipeline = @import("pipeline.zig");
const base = pipeline.base;
const types = pipeline.types;
const check = pipeline.check;

test "E2E: longest infers ret = {a, b} and head enforces from(v)" {
    const gpa = std.testing.allocator;
    const ok_src =
        \\fn longest(a: &str, b: &str) -> &str {
        \\    if a.len() >= b.len() { a } else { b }
        \\}
        \\fn head<T>(v: &Vec<T>, log: &mut Vec<u32>) -> &T from(v) {
        \\    log.push(1);
        \\    &v[0]
        \\}
    ;
    var cu = try pipeline.CompileUnit.init(gpa);
    defer cu.deinit(gpa);
    try cu.compileAll(gpa, "views.mt", ok_src, null);
    try std.testing.expect(!cu.diags.hasErrors());

    // Verify inferred summary for `longest`: ret = {param(0), param(1)}!
    const longest_sum = cu.checked.?.summaryOf(@fromBackingInt(@intCast(0)));
    try std.testing.expect(longest_sum.containsRet(.{ .param = 0 }));
    try std.testing.expect(longest_sum.containsRet(.{ .param = 1 }));

    // Violating `from(v)` by returning `&log[0]` MUST fail with `.origin_bound_violation`!
    const bad_from_src =
        \\fn bad_head(v: &Vec<u32>, log: &mut Vec<u32>) -> &u32 from(v) {
        \\    &log[0]
        \\}
    ;
    var bad_cu = try pipeline.CompileUnit.init(gpa);
    defer bad_cu.deinit(gpa);
    try bad_cu.compileAll(gpa, "bad_from.mt", bad_from_src, null);
    try std.testing.expect(bad_cu.diags.hasCode(.origin_bound_violation));
}

test "E2E: dangling() and stale() rejected, two-phase v.push(v.len()) accepted" {
    const gpa = std.testing.allocator;

    const dangling_src =
        \\fn dangling() -> &u32 {
        \\    let x = 1;
        \\    &x
        \\}
    ;
    var cu1 = try pipeline.CompileUnit.init(gpa);
    defer cu1.deinit(gpa);
    try cu1.compileAll(gpa, "dangling.mt", dangling_src, null);
    try std.testing.expect(cu1.diags.hasCode(.dangling_return_view));

    const stale_src =
        \\fn stale(v: &mut Vec<u32>) -> u32 {
        \\    let first = &v[0];
        \\    v.push(7);
        \\    *first
        \\}
    ;
    var cu2 = try pipeline.CompileUnit.init(gpa);
    defer cu2.deinit(gpa);
    try cu2.compileAll(gpa, "stale.mt", stale_src, null);
    try std.testing.expect(cu2.diags.hasCode(.borrow_conflict));

    // Two-phase borrow: `v.push(v.len())` MUST pass!
    const two_phase_src =
        \\fn push_len(v: &mut Vec<usize>) {
        \\    v.push(v.len());
        \\}
    ;
    var cu3 = try pipeline.CompileUnit.init(gpa);
    defer cu3.deinit(gpa);
    try cu3.compileAll(gpa, "two_phase.mt", two_phase_src, null);
    try std.testing.expect(!cu3.diags.hasErrors());
}

test "E2E: linear struct IrqOff enforces exact-once consumption" {
    const gpa = std.testing.allocator;

    const good_src =
        \\linear struct IrqOff { saved: usize }
        \\fn irq_save() -> IrqOff { IrqOff { saved: 0 } }
        \\fn irq_restore(t: IrqOff) { let IrqOff { saved } = t; }
        \\fn bump(counter: &mut u64) {
        \\    let t = irq_save();
        \\    *counter += 1;
        \\    irq_restore(t);
        \\}
    ;
    var good = try pipeline.CompileUnit.init(gpa);
    defer good.deinit(gpa);
    try good.compileAll(gpa, "linear_ok.mt", good_src, null);
    try std.testing.expect(!good.diags.hasErrors());

    const bad_src =
        \\linear struct IrqOff { saved: usize }
        \\fn irq_save() -> IrqOff { IrqOff { saved: 0 } }
        \\fn bump(counter: &mut u64) {
        \\    let t = irq_save();
        \\    *counter += 1;
        \\}
    ;
    var bad = try pipeline.CompileUnit.init(gpa);
    defer bad.deinit(gpa);
    try bad.compileAll(gpa, "linear_leak.mt", bad_src, null);
    try std.testing.expect(bad.diags.hasCode(.linear_not_consumed));
}

test "E2E: safe static mut interference, interrupt effects, and link-time data race" {
    const gpa = std.testing.allocator;

    // Design doc p. 13: report() holds `&TICKS` across `tick()` which writes `TICKS`
    const global_interference_src =
        \\static mut TICKS: u64 = 0;
        \\fn tick() { TICKS += 1; }
        \\fn report() -> u64 {
        \\    let t = &TICKS;
        \\    tick();
        \\    *t
        \\}
    ;
    var cu1 = try pipeline.CompileUnit.init(gpa);
    defer cu1.deinit(gpa);
    try cu1.compileAll(gpa, "ticks.mt", global_interference_src, null);
    try std.testing.expect(cu1.diags.hasCode(.global_interference));

    // Link-time context root data race between `main` and `#[interrupt(uart0)]`
    const race_src =
        \\static mut SHARED: u64 = 0;
        \\fn main() { SHARED += 1; }
        \\#[interrupt(uart0)]
        \\fn on_rx() { let v = SHARED; }
    ;
    var cu2 = try pipeline.CompileUnit.init(gpa);
    defer cu2.deinit(gpa);
    try cu2.compileAll(gpa, "race.mt", race_src, null);
    try std.testing.expect(cu2.diags.hasCode(.context_data_race));

    // #[interrupt] handler attempting alloc or block_yield rejected!
    const bad_irq_src =
        \\#[interrupt(uart0)]
        \\fn on_rx() { block_yield(); }
    ;
    var cu3 = try pipeline.CompileUnit.init(gpa);
    defer cu3.deinit(gpa);
    try cu3.compileAll(gpa, "bad_irq.mt", bad_irq_src, null);
    try std.testing.expect(cu3.diags.hasCode(.interrupt_effect_violation));

    // late static read by interrupt handler before init prior to irq_enable() rejected!
    const bad_late_src =
        \\late static CONFIG: u32;
        \\fn main() {
        \\    irq_enable();
        \\    CONFIG = 42;
        \\}
        \\#[interrupt(uart0)]
        \\fn on_rx() { let c = CONFIG; }
    ;
    var cu4 = try pipeline.CompileUnit.init(gpa);
    defer cu4.deinit(gpa);
    try cu4.compileAll(gpa, "bad_late.mt", bad_late_src, null);
    try std.testing.expect(cu4.diags.hasCode(.late_static_uninit_at_irq_enable));
}

test "E2E: Tree insert static cell reuse, 16550 UART, API lock, NIR interp, and LLVM IR output" {
    const gpa = std.testing.allocator;

    // Tree cell reuse + pure math + LLVM IR output + NIR interpreter execution!
    const prog_src =
        \\enum Tree<T> {
        \\    Leaf,
        \\    Node(Box<Tree<T>>, T, Box<Tree<T>>),
        \\}
        \\fn insert<T: Ord>(t: Box<Tree<T>>, x: T) -> Box<Tree<T>> {
        \\    match *t {
        \\        Leaf => Box::new(Node(Box::new(Leaf), x, Box::new(Leaf))),
        \\        Node(l, v, r) =>
        \\            if x < v { Box::new(Node(insert(l, x), v, r)) }
        \\            else { Box::new(Node(l, v, insert(r, x))) },
        \\    }
        \\}
        \\packed struct LineStatus(u8) {
        \\    data_ready: bool,
        \\    overrun: bool,
        \\    _r0: u3,
        \\    thr_empty: bool,
        \\    _r1: u2,
        \\}
        \\extern struct Uart16550 {
        \\    data: Reg<u8, RW>,
        \\    ier: Reg<u8, RW>,
        \\    _pad: [u8; 3],
        \\    lsr: Reg<LineStatus, RO>,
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
    try cu.compileAll(gpa, "full.mt", prog_src, null);
    if (cu.diags.hasErrors()) {
        const msg = try cu.diags.formatAll(gpa, &cu.source_map);
        defer gpa.free(msg);
        std.debug.print("Unexpected errors:\n{s}\n", .{msg});
    }
    try std.testing.expect(!cu.diags.hasErrors());

    // 1. Verify Stage 6 detected static cell reuse in `insert`!
    try std.testing.expect(cu.checked.?.cell_reuses.len >= 1);

    // 2. Verify `add_pure` has empty fx/rd/wr (const-evaluable & LLVM `memory(none)`)!
    const llvm_text = cu.llvm_art.?.ir_text;
    try std.testing.expect(std.mem.indexOf(u8, llvm_text, "define i64 @add_pure(i64 %p0, i64 %p1) nounwind memory(none)") != null);

    // 3. Verify .mti module interface emission
    const mti = try check.emitInterfaceFile(gpa, &cu.checked.?, &cu.interner);
    defer gpa.free(mti);
    try std.testing.expect(std.mem.indexOf(u8, mti, "pub fn add_pure | fx=(---)") != null);

    // 4. Verify NIR dynamic-aliasing reference interpreter executes `main()` == 42 with 0 dynamic violations!
    const main_val = try cu.runMainInterp(gpa, 10000);
    try std.testing.expectEqual(@as(u64, 42), main_val.int);

    // 5. Verify API lock rejects a `pub` function whose `fx` expands from empty to `alloc`!
    var locked_sum: types.FnSummary = .{ .is_pub = true };
    defer locked_sum.deinit(gpa);
    const locks = [_]check.LockedFnApi{
        .{ .name = "add_pure", .summary = locked_sum },
    };
    const breaking_src =
        \\pub fn add_pure(a: u64, b: u64) -> u64 {
        \\    alloc();
        \\    a +% b
        \\}
    ;
    var brk_cu = try pipeline.CompileUnit.init(gpa);
    defer brk_cu.deinit(gpa);
    try brk_cu.compileAll(gpa, "breaking.mt", breaking_src, &locks);
    try std.testing.expect(brk_cu.diags.hasCode(.api_breaking_change));
}

fn expectDiagnostic(source: []const u8, expected: ?base.DiagCode) !void {
    const gpa = std.testing.allocator;
    var cu = try pipeline.CompileUnit.init(gpa);
    defer cu.deinit(gpa);
    try cu.compileAll(gpa, "regression.mt", source, null);
    if (if (expected) |code| !cu.diags.hasCode(code) else cu.diags.hasErrors()) {
        const message = try cu.diags.formatAll(gpa, &cu.source_map);
        defer gpa.free(message);
        std.debug.print("Unexpected diagnostics for {s}\n{s}\n", .{ source, message });
        return error.TestUnexpectedResult;
    }
}

test "view permissions, heap escape and generic bounds hold at call sites" {
    try expectDiagnostic("fn f() -> Box<&u32> { let x=42; Box::new(&x) }", .escape_violation);
    try expectDiagnostic("fn f(x:&u32) { *x=42; }", .borrow_conflict);
    try expectDiagnostic("fn f(x:& &mut u32) { **x=42; }", .borrow_conflict);
    try expectDiagnostic("fn f(x:&u32) -> &mut u32 { &mut *x }", .borrow_conflict);
    try expectDiagnostic("fn f() { let x=1; x=2; }", .borrow_conflict);
    try expectDiagnostic("fn f() { let mut x=1; x=2; }", null);
    try expectDiagnostic("linear struct Token { x:u32 } fn drop_it<T>(x:T) {} fn f(t:Token) { drop_it(t); }", .trait_not_implemented);
    try expectDiagnostic("fn store<T: ?Escape>(x:T) -> Box<T> { Box::new(x) }", .escape_violation);
    try expectDiagnostic("fn keep<T: ?Escape>(x:T) -> T { x } fn f(p:&u32) {keep(p);}", null);
}

test "calls enforce argument types, arity and unsafe capability" {
    try expectDiagnostic("fn f(op:fn(u32)->u32) -> u32 {op(false)}", .type_mismatch);
    try expectDiagnostic("fn f(op:fn(u32)->u32) -> u32 {op(12)}", null);
    try expectDiagnostic("fn id(x:u32)->u32{x} fn f()->u32{id()}", .type_mismatch);
    try expectDiagnostic("unsafe fn op()->u32 {1} fn f()->u32 {let g=op; g()}", .unsafe_required);
    try expectDiagnostic("unsafe fn op()->u32 {1} fn f()->u32 {let g=op; unsafe {g()}}", null);
}

test "register methods respect RO WO and RW" {
    try expectDiagnostic("fn f(r:&mut Reg<u8,RO>, x:u8){ r.write(x); }", .type_mismatch);
    try expectDiagnostic("fn f(r:&Reg<u8,WO>)->u8{r.read()}", .type_mismatch);
    try expectDiagnostic("fn f(r:&Reg<u8,RO>)->u8{r.read()}", null);
    try expectDiagnostic("fn f(r:&mut Reg<u8,WO>, x:u8){r.write(x);}", null);
    try expectDiagnostic("fn f(r:&mut Reg<u8,RW>, x:u8)->u8{r.write(x); r.read()}", null);
}

test "field move paths distinguish siblings and reinitialization" {
    const defs = "struct T {n:u32} struct P {a:T,b:T} fn take(x:T) {} ";
    try expectDiagnostic(defs ++ "fn f(p:P){ take(p.a); take(p.a); }", .use_of_moved_value);
    try expectDiagnostic(defs ++ "fn f(p:P){ take(p.a); take(p.b); }", null);
    try expectDiagnostic(defs ++ "fn f(x:P){ let mut p=x; take(p.a); p.a=T{n:2}; take(p.a); }", null);
    try expectDiagnostic(defs ++ "fn all(x:P) {} fn f(x:P){ let mut p=x; all(p); p.a=T{n:2}; take(p.b); }", .use_of_moved_value);
    try expectDiagnostic(defs ++ "fn all(x:P) {} fn f(x:P){ let mut p=x; all(p); p.a=T{n:2}; p.b=T{n:3}; all(p); }", null);
    try expectDiagnostic("fn init(p:&out u32){ *p=42; }", null);
    try expectDiagnostic("fn init(p:&out u32){}", .out_param_uninit);
}

test "interrupt initialization requirements cross helper boundaries" {
    const defs = "late static CFG:u32; #[interrupt(uart0)] fn rx(){let x=CFG;} fn enable(){irq_enable();} fn boot(){enable();} ";
    try expectDiagnostic(defs ++ "fn main(){ boot(); CFG=42; }", .late_static_uninit_at_irq_enable);
    try expectDiagnostic(defs ++ "fn main(){ CFG=42; boot(); }", null);
    try expectDiagnostic(defs ++ "fn initialize(){CFG=42; boot();} fn main(){initialize();}", null);
}

test "scalar match, dereference and monomorphization retain concrete operand types" {
    const gpa = std.testing.allocator;
    var cu = try pipeline.CompileUnit.init(gpa);
    defer cu.deinit(gpa);
    try cu.compileAll(gpa, "values.mt",
        \\fn id<T>(x:T)->T{x}
        \\fn init(p:&out u32){*p=7;}
        \\fn get(p:&u32)->u32{*p}
        \\fn main()->u32{let mut x:u32; init(&out x); if id(true) { match id(get(&x)) {7 if false=>10,7=>11,_=>22} } else {33}}
    , null);
    try std.testing.expect(!cu.diags.hasErrors());
    try std.testing.expectEqual(@as(u64, 11), (try cu.runMainInterp(gpa, 10000)).int);
    const ir = cu.llvm_art.?.ir_text;
    for ([_][]const u8{ "switch i32", "load ptr, ptr %slot_0", "define i32 @id.inst.", "define i1 @id.inst." }) |literal|
        try std.testing.expect(std.mem.indexOf(u8, ir, literal) != null);
}

test "serialized API lock detects a different return origin of the same cardinality" {
    const gpa = std.testing.allocator;
    var original = try pipeline.CompileUnit.init(gpa);
    defer original.deinit(gpa);
    try original.compileAll(gpa, "v1.mt", "pub fn pick(a:&u32,b:&u32)->&u32 {a}", null);
    const lock = try check.emitInterfaceFile(gpa, &original.checked.?, &original.interner);
    defer gpa.free(lock);
    try check.checkInterfaceLock(gpa, &original.checked.?, &original.interner, lock, &original.diags);
    try std.testing.expect(!original.diags.hasErrors());
    var changed = try pipeline.CompileUnit.init(gpa);
    defer changed.deinit(gpa);
    try changed.compileAll(gpa, "v2.mt", "pub fn pick(a:&u32,b:&u32)->&u32 {b}", null);
    try check.checkInterfaceLock(gpa, &changed.checked.?, &changed.interner, lock, &changed.diags);
    try std.testing.expect(changed.diags.hasCode(.api_breaking_change));
}
