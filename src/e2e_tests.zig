const std = @import("std");
const pipeline = @import("pipeline.zig");
const base = pipeline.base;
const types = pipeline.types;
const check = pipeline.check;

test "E2E: longest infers ret = {a, b} and head enforces from(v)" {
    const gpa = std.testing.allocator;
    const ok_src =
        \\longest(a: &str, b: &str) -> &str {
        \\    if a.len() >= b.len() { a } else { b }
        \\}
        \\head[t](v: &Vec[t], log: &mut Vec[u32]) -> &t from v {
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
        \\bad_head(v: &Vec[u32], log: &mut Vec[u32]) -> &u32 from v {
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
        \\dangling() -> &u32 {
        \\    x = 1;
        \\    &x
        \\}
    ;
    var cu1 = try pipeline.CompileUnit.init(gpa);
    defer cu1.deinit(gpa);
    try cu1.compileAll(gpa, "dangling.mt", dangling_src, null);
    try std.testing.expect(cu1.diags.hasCode(.dangling_return_view));

    const stale_src =
        \\stale(v: &mut Vec[u32]) -> u32 {
        \\    first = &v[0];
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
        \\push_len(v: &mut Vec[usize]) {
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
        \\linear type IrqOff(saved: usize)
        \\irq_save() -> IrqOff { IrqOff(saved: 0) }
        \\irq_restore(t: IrqOff) { IrqOff(saved: saved) = t; }
        \\bump(counter: &mut u64) {
        \\    t = irq_save();
        \\    *counter += 1;
        \\    irq_restore(t);
        \\}
    ;
    var good = try pipeline.CompileUnit.init(gpa);
    defer good.deinit(gpa);
    try good.compileAll(gpa, "linear_ok.mt", good_src, null);
    try std.testing.expect(!good.diags.hasErrors());

    const bad_src =
        \\linear type IrqOff(saved: usize)
        \\irq_save() -> IrqOff { IrqOff(saved: 0) }
        \\bump(counter: &mut u64) {
        \\    t = irq_save();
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
        \\tick() { TICKS += 1; }
        \\report() -> u64 {
        \\    t = &TICKS;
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
        \\main() { SHARED += 1; }
        \\@interrupt(uart0)
        \\on_rx() { v = SHARED; }
    ;
    var cu2 = try pipeline.CompileUnit.init(gpa);
    defer cu2.deinit(gpa);
    try cu2.compileAll(gpa, "race.mt", race_src, null);
    try std.testing.expect(cu2.diags.hasCode(.context_data_race));

    // #[interrupt] handler attempting alloc or block_yield rejected!
    const bad_irq_src =
        \\@interrupt(uart0)
        \\on_rx() { block_yield(); }
    ;
    var cu3 = try pipeline.CompileUnit.init(gpa);
    defer cu3.deinit(gpa);
    try cu3.compileAll(gpa, "bad_irq.mt", bad_irq_src, null);
    try std.testing.expect(cu3.diags.hasCode(.interrupt_effect_violation));

    // late static read by interrupt handler before init prior to irq_enable() rejected!
    const bad_late_src =
        \\late static CONFIG: u32;
        \\main() {
        \\    irq_enable();
        \\    CONFIG := 42;
        \\}
        \\@interrupt(uart0)
        \\on_rx() { c = CONFIG; }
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
        \\type Tree[t] = Leaf | Node(Box[Tree[t]], t, Box[Tree[t]])
        \\insert[t: Ord](t: Box[Tree[t]], x: t) -> Box[Tree[t]] {
        \\    match *t {
        \\        Leaf -> box(Node(box(Leaf), x, box(Leaf)))
        \\        Node(l, v, r) ->
        \\            if x < v { box(Node(insert(l, x), v, r)) }
        \\            else { box(Node(l, v, insert(r, x))) }
        \\    }
        \\}
        \\packed[u8] type LineStatus(
        \\    data_ready: bool,
        \\    overrun: bool,
        \\    _r0: u3,
        \\    thr_empty: bool,
        \\    _r1: u2,
        \\)
        \\extern type Uart16550(
        \\    data: Reg[u8, RW],
        \\    ier: Reg[u8, RW],
        \\    _pad: [u8; 3],
        \\    lsr: Reg[LineStatus, RO],
        \\)
        \\pub add_pure(a: u64, b: u64) -> u64 {
        \\    a +% b
        \\}
        \\main() -> u64 {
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
        \\pub add_pure(a: u64, b: u64) -> u64 {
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
    try expectDiagnostic("f() -> Box[&u32] { x=42; box(&x) }", .escape_violation);
    try expectDiagnostic("f(x:&u32) { *x:=42; }", .borrow_conflict);
    try expectDiagnostic("f(x:& &mut u32) { **x:=42; }", .borrow_conflict);
    try expectDiagnostic("f(x:&u32) -> &mut u32 { &mut *x }", .borrow_conflict);
    try expectDiagnostic("f() { x=1; x:=2; }", .borrow_conflict);
    try expectDiagnostic("f() { mut x=1; x:=2; }", null);
    try expectDiagnostic("linear type Token(x:u32); drop_it[t](x:t) {}; f(t:Token) { drop_it(t); }", .trait_not_implemented);
    try expectDiagnostic("store[t: ?Escape](x:t) -> Box[t] { box(x) }", .escape_violation);
    try expectDiagnostic("keep[t: ?Escape](x:t) -> t { x }; f(p:&u32) {keep(p);}", null);
}

test "calls enforce argument types, arity and unsafe capability" {
    try expectDiagnostic("f(op:fn (u32 -> u32)) -> u32 {op(false)}", .type_mismatch);
    try expectDiagnostic("f(op:fn (u32 -> u32)) -> u32 {op(12)}", null);
    try expectDiagnostic("id(x:u32)->u32{x}; f()->u32{id()}", .type_mismatch);
    try expectDiagnostic("extern op()->u32\nf()->u32 {g=op; g()}", .unsafe_required);
    try expectDiagnostic("extern op()->u32\nf()->u32 {g=op; unsafe {g()}}", null);
}

test "register methods respect RO WO and RW" {
    try expectDiagnostic("f(r:&mut Reg[u8,RO], x:u8){ r.write(x); }", .type_mismatch);
    try expectDiagnostic("f(r:&Reg[u8,WO])->u8{r.read()}", .type_mismatch);
    try expectDiagnostic("f(r:&Reg[u8,RO])->u8{r.read()}", null);
    try expectDiagnostic("f(r:&mut Reg[u8,WO], x:u8){r.write(x);}", null);
    try expectDiagnostic("f(r:&mut Reg[u8,RW], x:u8)->u8{r.write(x); r.read()}", null);
}

test "field move paths distinguish siblings and reinitialization" {
    const defs = "type T(n:u32); type P(a:T,b:T); take(x:T) {}; ";
    try expectDiagnostic(defs ++ "f(p:P){ take(p.a); take(p.a); }", .use_of_moved_value);
    try expectDiagnostic(defs ++ "f(p:P){ take(p.a); take(p.b); }", null);
    try expectDiagnostic(defs ++ "f(x:P){ mut p=x; take(p.a); p.a:=T(n:2); take(p.a); }", null);
    try expectDiagnostic(defs ++ "all(x:P) {}; f(x:P){ mut p=x; all(p); p.a:=T(n:2); take(p.b); }", .use_of_moved_value);
    try expectDiagnostic(defs ++ "all(x:P) {}; f(x:P){ mut p=x; all(p); p.a:=T(n:2); p.b:=T(n:3); all(p); }", null);
    try expectDiagnostic("init(p:&out u32){ *p:=42; }", null);
    try expectDiagnostic("init(p:&out u32){}", .out_param_uninit);
}

test "interrupt initialization requirements cross helper boundaries" {
    const defs = "late static CFG:u32; @interrupt(uart0) rx(){x=CFG;}; enable(){irq_enable();}; boot(){enable();}; ";
    try expectDiagnostic(defs ++ "main(){ boot(); CFG:=42; }", .late_static_uninit_at_irq_enable);
    try expectDiagnostic(defs ++ "main(){ CFG:=42; boot(); }", null);
    try expectDiagnostic(defs ++ "initialize(){CFG:=42; boot();}; main(){initialize();}", null);
}

test "scalar match, dereference and monomorphization retain concrete operand types" {
    const gpa = std.testing.allocator;
    var cu = try pipeline.CompileUnit.init(gpa);
    defer cu.deinit(gpa);
    try cu.compileAll(gpa, "values.mt",
        \\id[t](x:t)->t{x}
        \\init(p:&out u32){*p:=7;}
        \\get(p:&u32)->u32{*p}
        \\main()->u32{mut x:u32=0; init(&out x); if id(true) { match id(get(&x)) {7 if false->10;7->11;_->22} } else {33}}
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
    try original.compileAll(gpa, "v1.mt", "pub pick(a:&u32,b:&u32)->&u32 {a}", null);
    const lock = try check.emitInterfaceFile(gpa, &original.checked.?, &original.interner);
    defer gpa.free(lock);
    try check.checkInterfaceLock(gpa, &original.checked.?, &original.interner, lock, &original.diags);
    try std.testing.expect(!original.diags.hasErrors());
    var changed = try pipeline.CompileUnit.init(gpa);
    defer changed.deinit(gpa);
    try changed.compileAll(gpa, "v2.mt", "pub pick(a:&u32,b:&u32)->&u32 {b}", null);
    try check.checkInterfaceLock(gpa, &changed.checked.?, &changed.interner, lock, &changed.diags);
    try std.testing.expect(changed.diags.hasCode(.api_breaking_change));
}

test "keywordless functions, named arguments and mutable parameters run through NIR" {
    const gpa = std.testing.allocator;
    var cu = try pipeline.CompileUnit.init(gpa);
    defer cu.deinit(gpa);
    const source =
        \\reduce(mut n: u32) -> u32 {
        \\    n %= 10
        \\    n
        \\}
        \\main() -> u32 {
        \\    mut result = reduce(n: 37)
        \\    result := result + 35
        \\    result
        \\}
    ;
    try cu.compileAll(gpa, "surface.mt", source, null);
    try std.testing.expect(!cu.diags.hasErrors());
    try std.testing.expectEqual(@as(u64, 42), (try cu.runMainInterp(gpa, 10000)).int);
}

fn expectDesignExample(comptime file: []const u8) !void {
    const source = @embedFile("testdata/design/" ++ file);
    const header = source[0..std.mem.indexOfScalar(u8, source, '\n').?];
    const gpa = std.testing.allocator;
    var cu = try pipeline.CompileUnit.init(gpa);
    defer cu.deinit(gpa);
    try cu.compileAll(gpa, file, source, null);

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
    try std.testing.expect(std.mem.startsWith(u8, header, "-- returns "));
    const expected = try std.fmt.parseInt(u64, header["-- returns ".len..], 10);
    if (cu.diags.hasErrors()) {
        const message = try cu.diags.formatAll(gpa, &cu.source_map);
        defer gpa.free(message);
        std.debug.print("{s}", .{message});
        return error.ExpectedSuccessfulCompilation;
    }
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

test "design: global loan ok" {
    try expectDesignExample("global_loan_ok.mt");
}

test "design: global loan reject" {
    try expectDesignExample("global_loan_reject.mt");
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
        "main() -> bool = true == 0",
        "main() -> bool = not 7",
        "main() -> bool = 1 and 2",
        "main() -> bool = true + false",
        "main() -> u32 = match 1 { true -> 1; _ -> 0 }",
        "main() -> u32 = match 1 { 1 if 7 -> 1; _ -> 0 }",
        "small(x: u8) -> bool = match x { 256 -> true; _ -> false }",
        "main() -> u8 = 256",
        "main() -> i8 = -129",
    }) |source| try expectDiagnostic(source, .type_mismatch);
    try expectDiagnostic("main() -> u64 = 18446744073709551616", .syntax_error);
}

test "execution targets diagnose unsupported syntax before lowering" {
    const gpa = std.testing.allocator;
    for ([_][]const u8{
        "main() -> u32 { unused = [1, 2]; 0 }",
        "main(n: u32) -> u32 = n",
        "main() -> u128 = 1",
        "extern get() -> u32; main() -> u32 = unsafe { get() }",
    }) |source| {
        var cu = try pipeline.CompileUnit.init(gpa);
        defer cu.deinit(gpa);
        try cu.compile(gpa, "execution.mt", source, null, .standalone);
        try std.testing.expect(cu.diags.hasCode(.unsupported_feature));
        try std.testing.expect(cu.nir_mod == null);
    }
}
