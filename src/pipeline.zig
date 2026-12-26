const std = @import("std");
pub const base = @import("mutual_base");
pub const types = @import("mutual_types");
pub const syntax = @import("mutual_syntax");
pub const resolve = @import("mutual_resolve");
pub const sema = @import("mutual_sema");
pub const nir = @import("mutual_nir");
pub const check = @import("mutual_check");
pub const interp = @import("mutual_interp");
pub const mono = @import("mutual_mono");
pub const codegen = @import("mutual_codegen");
pub const link = @import("mutual_link");

pub const Output = enum { analysis, interpreter, llvm, standalone };

/// End-to-end compilation state holding each strictly-typed layer artifact in sequence:
///   Source -> Ast -> ResolvedModule -> TypedModule -> NirModule -> CheckedNirModule -> MonoModule -> LlvmArtifact + LinkedProgram
pub const CompileUnit = struct {
    source_map: base.SourceMap = .{},
    interner: base.Interner,
    diags: base.DiagnosticBag = .{},
    ast: ?syntax.Ast = null,
    resolved: ?resolve.ResolvedModule = null,
    typed: ?sema.TypedModule = null,
    nir_mod: ?nir.NirModule = null,
    checked: ?check.CheckedNirModule = null,
    mono_mod: ?mono.MonoModule = null,
    llvm_art: ?codegen.LlvmArtifact = null,
    linked: ?link.LinkedProgram = null,

    pub fn init(gpa: std.mem.Allocator) !CompileUnit {
        return .{
            .interner = try base.Interner.init(gpa),
        };
    }

    pub fn deinit(self: *CompileUnit, gpa: std.mem.Allocator) void {
        if (self.linked) |*x| x.deinit(gpa);
        if (self.llvm_art) |*x| x.deinit(gpa);
        if (self.mono_mod) |*x| x.deinit(gpa);
        if (self.checked) |*x| x.deinit(gpa);
        if (self.nir_mod) |*x| x.deinit(gpa);
        if (self.typed) |*x| x.deinit(gpa);
        if (self.resolved) |*x| x.deinit(gpa);
        if (self.ast) |*x| x.deinit(gpa);
        self.diags.deinit(gpa);
        self.interner.deinit(gpa);
        self.source_map.deinit(gpa);
    }

    /// Run Stages 1 through 9 with strict type-level layer transitions.
    pub fn compileAll(
        self: *CompileUnit,
        gpa: std.mem.Allocator,
        path: []const u8,
        source: []const u8,
        locked_api: ?[]const check.LockedFnApi,
    ) !void {
        return self.compile(gpa, path, source, locked_api, .analysis);
    }

    pub fn compile(self: *CompileUnit, gpa: std.mem.Allocator, path: []const u8, source: []const u8, locked_api: ?[]const check.LockedFnApi, output: Output) !void {
        const fid = try self.source_map.addFile(gpa, path, source);

        // Stage 1a: Lex & Parse -> Ast
        self.ast = try syntax.parseSource(gpa, fid, source, &self.interner, &self.diags);
        if (self.diags.hasErrors()) return;

        // Stage 1b: Name Resolution -> ResolvedModule
        self.resolved = try resolve.resolveModule(gpa, &self.ast.?, &self.interner, &self.diags);
        if (self.diags.hasErrors()) return;

        // Stage 2 & 3: Bidirectional Arbitrary-Rank Typecheck, Traits, Captures, Exhaustiveness -> TypedModule
        self.typed = try sema.typecheckModule(gpa, &self.ast.?, &self.resolved.?, &self.interner, &self.diags);
        if (self.diags.hasErrors()) return;

        if (output != .analysis) {
            try self.checkExecutable(gpa, fid, output);
            if (self.diags.hasErrors()) return;
        }

        // Stage 4: Lower TIR -> RPO CSR NirModule
        self.nir_mod = try nir.lowerToNir(gpa, &self.ast.?, &self.resolved.?, &self.typed.?, &self.interner);

        // Stage 5 & 6: SCC Fixpoint Summaries, 4-Phase Borrow Checker, Markers, Drop Elab, Cell Reuse, API Lock -> CheckedNirModule
        self.checked = try check.checkModule(gpa, &self.nir_mod.?, &self.interner, &self.diags, locked_api);
        if (self.diags.hasErrors()) return;

        // Stage 9: Link-Time Execution Context Root Exclusivity Check -> LinkedProgram
        self.linked = try link.checkContextRoots(gpa, &self.checked.?, &self.typed.?.type_arena, &self.interner, &self.diags);
        if (self.diags.hasErrors()) return;

        // Stage 7: Monomorphization, Layouts, ZST Erasure & dyn Witnesses -> MonoModule
        self.mono_mod = try mono.monomorphize(gpa, &self.checked.?, &self.typed.?.type_arena, &self.interner, &self.diags);
        if (self.diags.hasErrors()) return;

        // Stage 8: LLVM IR Codegen -> LlvmArtifact
        if (output == .interpreter) return;
        if (output == .standalone) {
            for (self.nir_mod.?.statics.items) |*st| {
                if (std.mem.eql(u8, self.interner.resolve(st.name), "printf"))
                    st.name = try self.interner.intern(gpa, ".mutual.printf");
            }
            for (self.mono_mod.?.fns.items) |*f| {
                if (std.mem.eql(u8, f.mangled_name, "main")) f.mangled_name = ".mutual.main";
                if (std.mem.eql(u8, f.mangled_name, "printf")) f.mangled_name = ".mutual.printf";
            }
        }
        self.llvm_art = try codegen.emitLlvmIr(gpa, &self.mono_mod.?, &self.interner);
    }

    fn checkExecutable(self: *CompileUnit, gpa: std.mem.Allocator, file: base.FileId, output: Output) !void {
        const ast = &self.ast.?;
        const resolved = &self.resolved.?;
        const typed = &self.typed.?;
        const native = output != .interpreter;
        const Entry = enum { absent, valid, invalid };
        var entry: Entry = .absent;
        for (typed.fns.items) |f| {
            if (!std.mem.eql(u8, self.interner.resolve(f.name), "main")) continue;
            const ret = typed.type_arena.getMono(f.ret_type);
            entry = if (f.body != null and f.param_types.len == 0 and f.generic_params.len == 0 and
                (ret == .int_ty or ret == .bool_ty or ret == .unit)) .valid else .invalid;
        }
        if ((output == .interpreter or output == .standalone) and entry != .valid)
            try self.diags.addError(gpa, .unsupported_feature, .{ .file = file, .start = 0, .end = 0 }, "execution requires a defined main() returning an integer, bool or unit", .{});

        for (resolved.type_res, ast.types.items) |res, ty| {
            if (res == .primitive_int) {
                const it = types.IntType.parseName(self.interner.resolve(res.primitive_int)).?;
                if (it.bits > 64) try self.diags.addError(gpa, .unsupported_feature, ty.span, "execution supports integers up to 64 bits", .{});
            }
        }
        for (ast.items.items) |item| switch (item.kind) {
            .static_decl => |st| if (st.init) |value| switch (ast.exprs.items[value.index()].kind) {
                .int_lit, .bool_lit => {},
                else => try self.diags.addError(gpa, .unsupported_feature, item.span, "execution requires a literal static initializer", .{}),
            },
            else => {},
        };
        var callees = try std.DynamicBitSetUnmanaged.initEmpty(gpa, ast.exprs.items.len);
        defer callees.deinit(gpa);
        for (ast.exprs.items) |expr| {
            if (expr.kind == .call) callees.set(expr.kind.call.callee.index());
        }
        for (ast.exprs.items, 0..) |expr, i| {
            const supported = switch (expr.kind) {
                .try_op, .for_expr, .closure, .index, .method_call, .string_lit, .become_expr, .break_expr, .continue_expr, .loop_expr, .while_expr => false,
                .tuple_lit, .array_lit, .struct_lit, .field => !native,
                .path => resolved.expr_res[i] != .def or resolved.getDef(resolved.expr_res[i].def).kind != .fn_def or callees.isSet(i),
                .binary => |b| switch (b.op) {
                    .assign, .add_assign, .sub_assign, .mul_assign, .div_assign, .rem_assign => true,
                    else => switch (typed.type_arena.getMono(typed.expr_types[b.lhs.index()])) {
                        .int_ty, .bool_ty => true,
                        else => false,
                    },
                },
                .call => |c| blk: {
                    const callee = resolved.expr_res[c.callee.index()];
                    if (callee == .builtin) break :blk callee.builtin == .panic_fn or (!native and callee.builtin == .box_new_fn);
                    if (callee != .def) break :blk false;
                    const fid = typed.def_to_fn.get(callee.def) orelse break :blk !native;
                    break :blk typed.getFn(fid).body != null;
                },
                .match_expr => |m| switch (typed.type_arena.getMono(typed.expr_types[m.scrutinee.index()])) {
                    .int_ty, .bool_ty => true,
                    else => !native,
                },
                else => true,
            };
            if (!supported) try self.diags.addError(gpa, .unsupported_feature, expr.span, "{s} is not implemented for this execution target", .{@tagName(expr.kind)});
        }
        for (ast.stmts.items) |stmt| {
            if (stmt.kind == .item_stmt) try self.diags.addError(gpa, .unsupported_feature, stmt.span, "executing nested function declarations is not implemented", .{});
        }
    }

    pub fn mainType(self: *const CompileUnit) types.MonoType {
        for (self.typed.?.fns.items) |f|
            if (std.mem.eql(u8, self.interner.resolve(f.name), "main")) return self.typed.?.type_arena.getMono(f.ret_type);
        unreachable;
    }

    pub fn runMainInterp(self: *const CompileUnit, gpa: std.mem.Allocator, fuel: u64) !interp.Value {
        const mod = &(self.nir_mod orelse return error.MissingNir);
        var main_id: ?types.FnId = null;
        for (mod.fns.items) |*f| {
            if (std.mem.eql(u8, self.interner.resolve(f.name), "main")) {
                main_id = f.id;
                break;
            }
        }
        const fid = main_id orelse return error.MissingMain;
        var vm = try interp.Interpreter.init(gpa, mod, fuel);
        defer vm.deinit();
        const after = try vm.val_arena.allocator().alloc(base.DenseBitMatrix, mod.fns.items.len);
        for (mod.fns.items, after) |*f, *matrix| {
            matrix.* = try base.DenseBitMatrix.initEmpty(vm.val_arena.allocator(), f.point_count, f.locals.len);
            var live = try check.liveness.analyzeLiveness(gpa, f);
            defer live.deinit(gpa);
            if (live.viewCount() == 0) continue;
            for (0..f.blocks.len) |bi| {
                var views = live.live_out.rowMut(bi);
                check.liveness.stepBlockBackward(f, bi, live.local_to_view, &views, matrix);
                // The terminator row stores entry liveness for the chosen successor.
                var it = views.iterator();
                while (it.next()) |vi| matrix.set(f.blocks[bi].terminator.point, live.view_to_local[vi].index());
            }
        }
        vm.live_after = after;
        return try vm.runFunction(fid, &.{});
    }
};
