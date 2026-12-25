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
        self.llvm_art = try codegen.emitLlvmIr(gpa, &self.mono_mod.?, &self.interner);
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
        return try vm.runFunction(fid, &.{});
    }
};
