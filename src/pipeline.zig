const std = @import("std");
pub const summary = @import("summary.zig");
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

pub const Output = enum { trial, analysis, interpreter, llvm, standalone, oracle };

pub const CompileUnit = struct {
    source_map: base.SourceMap = .{},
    interner: base.Interner,
    diags: base.DiagnosticBag = .{},
    ast: ?syntax.Ast = null,
    resolved: ?resolve.ResolvedModule = null,
    typed: ?sema.TypedModule = null,
    main_id: ?types.FnId = null,
    nir_mod: ?nir.NirModule = null,
    checked: ?check.CheckedNirModule = null,
    mono_mod: ?mono.MonoModule = null,
    llvm_art: ?codegen.LlvmArtifact = null,

    pub fn init(gpa: std.mem.Allocator) !CompileUnit {
        return .{ .interner = try base.Interner.init(gpa) };
    }

    pub fn deinit(self: *CompileUnit, gpa: std.mem.Allocator) void {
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

    pub fn compileAll(self: *CompileUnit, gpa: std.mem.Allocator, path: []const u8, source: []const u8) !void {
        return self.compile(gpa, path, source, .analysis);
    }

    pub fn compile(self: *CompileUnit, gpa: std.mem.Allocator, path: []const u8, source: []const u8, output: Output) !void {
        try self.compileSource(gpa, path, source, output);
        if (self.checked != null and output != .oracle) for (self.diags.items.items) |d| {
            switch (d.code) {
                .borrow_conflict, .dangling_return_view, .origin_bound_violation => return summary.suggest(self, gpa, path, source, d.code),
                else => {},
            }
        };
    }

    pub fn compileSource(self: *CompileUnit, gpa: std.mem.Allocator, path: []const u8, source: []const u8, output: Output) !void {
        const fid = try self.source_map.addFile(gpa, path, source);
        self.ast = try syntax.parseSource(gpa, fid, source, &self.interner, &self.diags);
        if (self.diags.hasErrors()) return;
        self.resolved = try resolve.resolveModule(gpa, &self.ast.?, &self.interner, &self.diags);
        if (self.diags.hasErrors()) return;
        self.typed = try sema.typecheckModule(gpa, &self.ast.?, &self.resolved.?, &self.interner, &self.diags);
        if (self.diags.hasErrors()) return;
        self.main_id = self.mainId();
        if (output != .analysis and output != .trial) {
            try self.checkExecutable(gpa, fid, output);
            if (self.diags.hasErrors()) return;
        }
        self.nir_mod = try nir.lowerToNir(gpa, &self.ast.?, &self.resolved.?, &self.typed.?, &self.interner);
        const before_check = self.diags.items.items.len;
        self.checked = try check.checkModule(gpa, &self.nir_mod.?, &self.interner, &self.diags);
        if (output == .trial) return;
        // Experiment-only mode; borrow-check errors become warnings so the dynamic oracle still runs.
        if (output == .oracle) for (self.diags.items.items[before_check..]) |*d| {
            if (d.severity == .@"error") d.severity = .warning;
        };
        if (self.diags.hasErrors()) return;
        self.mono_mod = try mono.monomorphize(gpa, &self.checked.?, self.main_id, &self.typed.?.type_arena, &self.interner, &self.diags);
        if (self.diags.hasErrors() or output == .interpreter or output == .oracle) return;
        if (output != .analysis) try self.checkNativeInstances(gpa);
        if (self.diags.hasErrors()) return;
        if (output == .standalone) {
            for (self.nir_mod.?.statics.items) |*st| if (std.mem.eql(u8, self.interner.resolve(st.name), "printf")) {
                st.name = try self.interner.intern(gpa, ".mutual.printf");
            };
            for (self.mono_mod.?.fns.items) |*f| {
                if (f.is_entry) f.mangled_name = ".mutual.main";
            }
        }
        self.llvm_art = codegen.emitLlvmIr(gpa, &self.mono_mod.?, &self.interner) catch |e| switch (e) {
            // `check` also emits IR for the tests that read it; a program native code cannot run still checks.
            error.UnsupportedNative => if (output == .analysis) null else return self.diags.addError(gpa, .unsupported_feature, .{ .file = fid }, "this program uses something native code does not implement yet", .{}),
            else => return e,
        };
    }

    fn mainId(self: *const CompileUnit) ?types.FnId {
        const ast = &self.ast.?;
        for (ast.top_level_items.items) |id| {
            const item = ast.items.items[id.index()];
            if (item.kind == .fn_decl and std.mem.eql(u8, self.interner.resolve(item.kind.fn_decl.name), "main"))
                return self.typed.?.def_to_fn.get(self.resolved.?.item_def[id.index()]);
        }
        return null;
    }

    fn checkExecutable(self: *CompileUnit, gpa: std.mem.Allocator, file: base.FileId, output: Output) !void {
        const ast = &self.ast.?;
        const resolved = &self.resolved.?;
        const typed = &self.typed.?;
        var valid_main = false;
        if (self.main_id) |id| {
            const f = typed.getFn(id);
            const ret = typed.type_arena.getMono(f.ret_type);
            valid_main = f.body != null and f.param_types.len == 0 and f.generic_params.len == 0 and (ret == .int_ty or ret == .bool_ty or ret == .unit);
        }
        if ((output == .interpreter or output == .oracle or output == .standalone) and !valid_main)
            try self.diags.addError(gpa, .unsupported_feature, .{ .file = file }, "execution requires a defined main() returning an integer, bool or unit", .{});
        for (ast.exprs.items, 0..) |e, i| {
            const ok = switch (e.kind) {
                .string_lit, .index, .become_expr, .break_expr, .continue_expr, .loop_expr, .while_expr, .tuple_lit, .array_lit, .array_repeat, .field => true,
                .method_call => |mc| resolved.expr_res[i] == .def or typed.method_targets.contains(@fromBackingInt(@intCast(i))) or std.mem.eql(u8, self.interner.resolve(mc.method), "len"),
                // A named function as a value needs a body to point at.
                .path => resolved.expr_res[i] != .def or typed.def_to_fn.get(resolved.expr_res[i].def) == null or typed.getFn(typed.def_to_fn.get(resolved.expr_res[i].def).?).body != null or typed.getFn(typed.def_to_fn.get(resolved.expr_res[i].def).?).dispatch,
                .binary => |b| switch (b.op) {
                    .assign, .add_assign, .sub_assign, .mul_assign, .div_assign, .rem_assign => true,
                    else => switch (typed.type_arena.getMono(typed.expr_types[b.lhs.index()])) {
                        .int_ty, .bool_ty, .char_ty, .unit => true,
                        // Decided per instance after monomorphisation (`checkNativeInstances`).
                        .type_param => true,
                        else => false,
                    },
                },
                .call => |c| blk: {
                    const cr = resolved.expr_res[c.callee.index()];
                    if (cr != .def) break :blk true;
                    const fid = typed.def_to_fn.get(cr.def) orelse break :blk true;
                    break :blk typed.getFn(fid).body != null or typed.getFn(fid).dispatch;
                },
                else => true,
            };
            if (!ok) try self.diags.addError(gpa, .unsupported_feature, e.span, "{s} is not implemented for this execution target", .{@tagName(e.kind)});
        }
        for (ast.stmts.items) |st| if (st.kind == .item_stmt) try self.diags.addError(gpa, .unsupported_feature, st.span, "executing nested function declarations is not implemented", .{});
    }

    pub fn mainType(self: *const CompileUnit) types.MonoType {
        return self.typed.?.type_arena.getMono(self.typed.?.getFn(self.main_id.?).ret_type);
    }

    /// What native code cannot do yet, decided per instance (a generic comparison needs its `t`).
    fn checkNativeInstances(self: *CompileUnit, gpa: std.mem.Allocator) !void {
        const ta = &self.typed.?.type_arena;
        for (self.mono_mod.?.fns.items) |mf| for (mf.nir_fn.blocks) |bb| {
            for (bb.stmts) |st| {
                const what: ?[]const u8 = switch (st.kind) {
                    .assign => |a| switch (a.rvalue) {
                        .binary => |b| switch (ta.getMono(b.operand_ty)) {
                            .int_ty, .bool_ty, .char_ty, .unit => null,
                            else => "this comparison",
                        },
                        // Calls through a value use `tailcc`, which an `extern` body does not.
                        .fn_ref => |r| if (!self.mono_mod.?.fns.items[r.fn_id.index()].nir_fn.has_body) "an `extern` function as a value" else null,
                        else => null,
                    },
                    else => null,
                };
                if (what) |w| try self.diags.addError(gpa, .unsupported_feature, st.span, "{s} is not implemented for native code", .{w});
            }
        };
    }

    pub fn runMainInterp(self: *const CompileUnit, gpa: std.mem.Allocator, fuel: u64) !interp.Value {
        const mod = &(self.nir_mod orelse return error.MissingNir);
        // Run the monomorphised instances, like native code: a `t: Ord` comparison needs to know `t`.
        const mm = &(self.mono_mod orelse return error.MissingNir);
        var view = mod.*;
        view.fns = .empty;
        defer view.fns.deinit(gpa);
        var main_i: ?types.FnId = null;
        for (mm.fns.items, 0..) |mf, i| {
            try view.fns.append(gpa, mf.nir_fn.*);
            if (mf.is_entry) main_i = @fromBackingInt(@intCast(i));
        }
        var vm = try interp.Interpreter.init(gpa, &view, fuel);
        defer vm.deinit();
        return vm.runFunction(main_i orelse return error.MissingMain, &.{});
    }
};
