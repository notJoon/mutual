const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const opts = .{ .target = target, .optimize = optimize };
    const pkg_names = [_][]const u8{
        "mutual_base", "mutual_types", "mutual_syntax", "mutual_resolve", "mutual_sema",
        "mutual_nir",  "mutual_check", "mutual_interp", "mutual_mono",    "mutual_codegen",
    };
    var imports: [pkg_names.len]std.Build.Module.Import = undefined;
    inline for (pkg_names, 0..) |name, i| imports[i] = .{ .name = name, .module = b.dependency(name, opts).module(name) };

    const lib_mod = b.addModule("mutual", .{ .root_source_file = b.path("src/root.zig"), .target = target, .optimize = optimize, .imports = &imports });
    const exe = b.addExecutable(.{
        .name = "mutualc",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{ .{ .name = "mutual", .module = lib_mod }, imports[0], imports[5], imports[6], imports[7], imports[9] },
        }),
    });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    b.step("run", "Run the mutualc compiler CLI").dependOn(&run_cmd.step);

    const test_step = b.step("test", "Run all unit and end-to-end tests across all packages");

    // Differential fuzzing (tools/fuzz): random programs, interpreter vs native -O0/-O2 plus the
    // LLVM verifier. Not part of `test`; run before merging, more seeds nightly.
    const fuzz = b.addSystemCommand(&.{ "python3", "tools/fuzz/fuzz.py", "--mutualc" });
    fuzz.addArtifactArg(exe);
    fuzz.addArgs(&.{ "--seeds", b.fmt("{d}", .{b.option(u32, "fuzz-seeds", "Programs per `zig build fuzz` (default 200)") orelse 200}) });
    fuzz.addArgs(&.{ "--from", b.fmt("{d}", .{b.option(u32, "fuzz-from", "First fuzz seed (default 1)") orelse 1}) });
    fuzz.has_side_effects = true;
    b.step("fuzz", "Differential-fuzz the compiler (requires python3 and clang)").dependOn(&fuzz.step);
    const parity = b.step("test-native", "Compare interpreter and optimized native stdout (requires clang)");
    test_step.dependOn(parity);
    for ([_]struct { []const u8, ?[]const u8 }{
        .{ "tests/soundness/must_output/try_tail_box.mt", "42\n" },
        .{ "tests/soundness/must_output/trait_free.mt", "3\n" },
        .{ "tests/soundness/must_output/unit_eq.mt", "true\n" },
        .{ "tests/soundness/must_output/range_mut_value.mt", "6\n" },
        .{ "tests/soundness/must_output/generic_method_rename.mt", "7\n" },
        .{ "tests/soundness/must_output/trait_put.mt", "42\n" },
        .{ "tests/soundness/must_output/trait_second_arg.mt", "2\n" },
        .{ "tests/soundness/must_output/trait_function.mt", "2\n" },
        .{ "tests/soundness/must_output/box_indirect_read.mt", "30\n" },
        .{ "tests/soundness/must_output/static_operands.mt", "12\n" },
        .{ "tests/soundness/must_output/unit_field.mt", "42\n" },
        .{ "tests/soundness/must_output/unit_box.mt", "3\n" },
        .{ "tests/soundness/must_output/intrinsic_literal.mt", "5\n" },
        .{ "tests/soundness/must_output/negative_static.mt", "-5\n" },
        .{ "tests/soundness/must_output/double_ref.mt", "4\n" },
        .{ "tests/soundness/must_output/asi_comparison.mt", "1\n" },
        .{ "tests/soundness/must_output/asi_nested_type.mt", "1\n" },
        .{ "tests/soundness/must_output/asi_block.mt", "5\n" },
        .{ "tests/soundness/must_output/unicode_char.mt", "1\n" },
        .{ "tests/soundness/must_trap/signed_index.mt", null },
        .{ "tests/soundness/must_trap/unit_store.mt", null },
        .{ "tests/soundness/must_trap/unit_read.mt", null },
        .{ "tests/soundness/must_trap/checked_call.mt", null },
        .{ "examples/scalar.mt", "42\n" },
        .{ "tests/scalar/short_circuit.mt", "true\n" },
        .{ "tests/scalar/wide.mt", "4294967338\n" },
        .{ "tests/scalar/signed.mt", "-128\n" },
        .{ "tests/scalar/borrow_call.mt", "42\n" },
        .{ "tests/scalar/generic_ord.mt", "703\n" },
        .{ "tests/scalar/two_instances.mt", "7\n" },
        .{ "examples/programs/diff.mt", "6065842034433838019\n" },
        .{ "examples/programs/collections.mt", "1384144352\n" },
        .{ "examples/programs/vm.mt", "798659706\n" },
        .{ "examples/programs/json.mt", "535520970\n" },
        .{ "tests/soundness/must_output/box_match_twice.mt", "8\n" },
        .{ "tests/soundness/must_output/boxed_once_capture.mt", "5\n" },
        .{ "tests/soundness/must_output/autoderef_field.mt", "5\n" },
        .{ "tests/soundness/must_output/autoderef_box_field.mt", "5\n" },
        .{ "tests/soundness/must_output/field_shared_receiver.mt", "7\n" },
        .{ "tests/soundness/must_output/field_mut_receiver.mt", "8\n" },
        .{ "tests/soundness/must_output/temporary_receiver.mt", "9\n" },
        .{ "tests/soundness/must_output/implicit_borrow_arg.mt", "42\n" },
        .{ "tests/soundness/must_output/box_temporary_field.mt", "3\n" },
        .{ "tests/soundness/must_output/guard_box_loop.mt", "6\n" },
        .{ "tests/soundness/must_output/temporary_len.mt", "35\n" },
        .{ "tests/soundness/must_output/returned_str_len.mt", "5\n" },
        .{ "tests/soundness/must_output/bytes_len.mt", "3\n" },
        .{ "tests/soundness/must_output/closure_tuple_shadow.mt", "3\n" },
        .{ "tests/soundness/must_output/closure_tuple_param.mt", "3\n" },
        .{ "tests/soundness/must_output/closure_mut_param.mt", "5\n" },
        .{ "tests/soundness/must_output/trait_array_receiver.mt", "5\n" },
        .{ "tests/soundness/must_output/trait_named_dispatch.mt", "15\n" },
        .{ "tests/soundness/must_output/for_views.mt", "143\n" },
        .{ "tests/soundness/must_output/for_range.mt", "6\n" },
        .{ "tests/soundness/must_output/try_lambda.mt", "42\n" },
        .{ "tests/soundness/must_output/try_option.mt", "142\n" },
        .{ "tests/soundness/must_output/try_result.mt", "49\n" },
        .{ "tests/soundness/must_output/autoderef_index.mt", "6\n" },
        .{ "tests/soundness/must_output/autoderef_method.mt", "7\n" },
        .{ "tests/soundness/must_output/box_receiver.mt", "42\n" },
        .{ "tests/soundness/must_output/box_wildcard_drop.mt", "10\n" },
        .{ "tests/soundness/must_output/generic_nested_array.mt", "5200100\n" },
        .{ "tests/soundness/must_output/generic_nested_tuple.mt", "9400300\n" },
        .{ "tests/soundness/must_output/generic_nested_option.mt", "7042\n" },
        .{ "tests/soundness/must_output/become_agg_args.mt", "1000\n" },
        .{ "tests/soundness/must_output/become_agg_ret.mt", "1007\n" },
        .{ "tests/soundness/must_output/o0_aggregate_abi.mt", "18\n" },
        .{ "tests/soundness/must_output/index_through_box.mt", "6\n" },
        .{ "tests/soundness/must_output/index_through_box_field.mt", "6\n" },
        .{ "tests/soundness/must_output/dup_or_pattern.mt", "1\n" },
        .{ "tests/soundness/must_output/dup_variant_or_pattern.mt", "1\n" },
        .{ "tests/soundness/must_output/become_agg_param_o0.mt", "1\n" },
        .{ "tests/soundness/must_output/trait_dispatch.mt", "214\n" },
        .{ "tests/soundness/must_output/closure_apply_capture.mt", "42\n" },
        .{ "tests/soundness/must_output/closure_two_types.mt", "22\n" },
        .{ "tests/soundness/must_output/closure_mut_local.mt", "9\n" },
        .{ "tests/soundness/must_output/closure_mut_generic.mt", "2\n" },
        .{ "tests/soundness/must_output/closure_move_copy.mt", "0\n" },
        .{ "tests/soundness/must_output/closure_mut_view_capture.mt", "6\n" },
        .{ "tests/soundness/must_output/closure_once_box.mt", "12\n" },
        .{ "tests/soundness/must_output/closure_once_never_called.mt", "3\n" },
        .{ "tests/soundness/must_output/closure_nested.mt", "41\n" },
        .{ "tests/soundness/must_output/closure_body_local.mt", "14\n" },
        .{ "tests/soundness/must_output/closure_as_fn_ptr.mt", "84\n" },
        .{ "tests/soundness/must_output/closure_move_struct.mt", "7\n" },
        .{ "tests/soundness/must_output/closure_generic_owner.mt", "5\n" },
        .{ "tests/soundness/must_output/closure_once_env_drop.mt", "10\n" },
        .{ "tests/soundness/must_output/closure_body_local_box.mt", "9\n" },
        .{ "tests/soundness/must_output/closure_shared_view.mt", "17\n" },
        .{ "tests/soundness/must_output/closure_generic_nested.mt", "42\n" },
        .{ "tests/soundness/must_output/closure_generic_two_instances.mt", "42\n" },
        .{ "tests/soundness/must_output/fn_item_value.mt", "42\n" },
        .{ "tests/soundness/must_output/fn_linear_through_ptr.mt", "42\n" },
        .{ "tests/soundness/must_output/fn_pick_returned.mt", "10\n" },
        .{ "tests/soundness/must_output/fn_recursion_via_value.mt", "385\n" },
        .{ "tests/soundness/must_output/fn_ptr_to_generic.mt", "43\n" },
        .{ "tests/soundness/must_output/become_fn_ptr_tramp.mt", "12502500\n" },
        .{ "tests/soundness/must_output/dyn_shared_ref.mt", "42\n" },
        .{ "tests/soundness/must_output/dyn_mut_ref.mt", "6\n" },
        .{ "tests/soundness/must_output/dyn_box_escape.mt", "42\n" },
        .{ "tests/soundness/must_output/dyn_box_fn_ptr.mt", "42\n" },
        .{ "tests/soundness/must_output/dyn_box_once.mt", "9\n" },
        .{ "tests/soundness/must_output/closure_native_agg_abi.mt", "1305\n" },
        .{ "tests/soundness/must_output/closure_generic_callee_forms.mt", "67\n" },
        .{ "tests/soundness/must_output/dyn_box_factory.mt", "31\n" },
        .{ "tests/soundness/must_output/become_many_args.mt", "17235\n" },
        .{ "tests/soundness/must_output/dyn_in_aggregates.mt", "207\n" },
        .{ "tests/soundness/must_output/dyn_reborrow.mt", "1069\n" },
    }) |case| {
        const interp = b.addRunArtifact(exe);
        interp.addArgs(&.{"run"});
        interp.addFileArg(b.path(case[0]));
        if (case[1]) |output| interp.expectStdOutEqual(output) else {
            interp.expectExitCode(1);
            interp.expectStdOutMatch("DynamicTrapAbort");
        }
        parity.dependOn(&interp.step);

        const emit = b.addRunArtifact(exe);
        emit.addArg("emit-llvm");
        emit.addFileArg(b.path(case[0]));
        emit.addArg("--standalone");
        // The driver turns the LLVM verifier off for IR input; `-cc1` keeps it, so invalid IR
        // (a `musttail` LLVM cannot honour, a type mismatch) fails here instead of miscompiling.
        const verify = b.addSystemCommand(&.{ "clang", "-cc1", "-Wno-override-module", "-emit-llvm-bc", "-x", "ir", "-o", "/dev/null" });
        verify.addFileArg(emit.captureStdOut(.{}));
        verify.expectExitCode(0);
        parity.dependOn(&verify.step);
        // -O0 too: it takes other instruction selectors and calling-convention paths than -O2.
        for ([_][]const u8{ "-O0", "-O2" }) |opt| {
            const cc = b.addSystemCommand(&.{ "clang", opt, "-Wno-override-module", "-x", "ir" });
            cc.addFileArg(emit.captureStdOut(.{}));
            cc.addArg("-o");
            const native = std.Build.Step.Run.create(b, b.fmt("execute {s} natively at {s}", .{ case[0], opt }));
            native.addFileArg(cc.addOutputFileArg("program"));
            if (case[1]) |output| native.expectStdOutEqual(output) else {
                // llvm.trap lowers to BRK on AArch64 and UD2 on x86.
                native.addCheck(.{ .expect_term = .{ .signal = if (@import("builtin").cpu.arch == .aarch64) .TRAP else .ILL } });
            }
            parity.dependOn(&native.step);
        }
    }

    const large = b.addRunArtifact(exe);
    large.addArg("run");
    large.addFileArg(b.path("tests/soundness/must_output/large_index.mt"));
    large.expectStdOutEqual("9\n");
    test_step.dependOn(&large.step);

    const oracle = b.addRunArtifact(exe);
    oracle.addArg("oracle");
    oracle.addFileArg(b.path("tests/soundness/must_output/negative_static.mt"));
    oracle.expectStdOutEqual("check: OK\nrun: -5\n");
    test_step.dependOn(&oracle.step);

    // Soundness regression corpus (from the audit): must_reject cases are grouped by the diagnostic
    // `check` has to report, must_accept cases have to pass, must_output cases have to print the value.
    const sound_dir = "tests/soundness/";
    inline for (.{
        .{
            "unsupported_feature",
            \\frontend/p26a frontend/p26b frontend/p26c frontend/s13f frontend/s13h sema/a29_dyn sema/d30_vec check/c06b_vec_ref sema/b23_assoc
            \\extra/ow_q5_pinned_generic extra/ow_q5_pinned_move extra/ow_q5_pinned_mutmove
            \\extra/ow_q5_pinned_ret extra/ty_q2_pinned_swap2 extra/ow_q4_static_linear
            \\extra/ow_q7_static_box extra/ow_q7_static_move
        },
        .{
            "unresolved_name",
            \\frontend/p25a frontend/p25g frontend/s16a frontend/s16g
        },
        .{
            "duplicate_definition",
            \\frontend/s13a frontend/method_named_main frontend/trait_duplicate sema/b19b_ambig frontend/s13b frontend/s13c frontend/s13d
        },
        .{
            "syntax_error",
            \\frontend/s04a frontend/trait_self sema/b41_self frontend/trait_zero frontend/trait_receiver frontend/s04c frontend/s10e frontend/s10g frontend/s15b frontend/s15c frontend/s15e frontend/s13e frontend/s13g
        },
        .{
            "borrow_conflict",
            \\check/shared_auto_field check/shared_auto_index check/shared_auto_receiver check/holder_mut_arg check/holder_mut_receiver sema/range_mut_borrow
            \\check/p07c check/p07ctl check/p08b check/p08c check/p09a check/p09ctl check/p10a check/p10ctl check/p11_0 check/p11_1 check/p11_ctrl_diff check/p16b check/p16c check/p16d
            \\check/autoderef_alias check/become_implicit_local check/implicit_borrow_origin check/two_phase_through_view
            \\check/c01_trait_flow extra/fc_trait_dispatch_alias check/e01_closure_shared_noncopy check/a01_moved_param_view check/a03_view_field_store check/a04_nested_view_content
            \\check/a04b_nested_view_write check/a05_move_through_local_mut check/a06_move_via_moved_param
            \\check/a07_closure_ret_capture check/b14_move_out_shared check/b14b_move_out_shared_deref
            \\check/b19_holder_field_reborrow check/c16_field_content check/c17_store_field
            \\check/d04_tail_flow check/d05_become_indirect check/d20_box_deref_field check/e02c
            \\check/h01_holder_reborrow_live check/h02_double_deref check/h03_ref_ref
            \\check/i03_two_phase_move design/p01_viewofview design/p04_move_through_local_mut
            \\design/p13_view_param_move design/q11_mut_view_of_view
        },
        .{
            "closure_capture_error",
            \\check/g06_closure_flow design/r01_closure_flow
        },
        .{
            "dangling_return_view",
            \\check/p11_ret check/p12_direct check/p12_dyn check/p12_fp
            \\check/b01_copy_view_param check/c24_indirect_param_capture design/r13_closure_dangle
        },
        .{
            "escape_violation",
            \\sema/b08c_escape_type sema/c04_escape_arrow
        },
        .{
            "linear_not_consumed",
            \\check/try_tail_linear
            \\check/try_linear_unused
            \\check/b12_linear_struct_pat check/b13_linear_variant_wild check/f21_out_over_linear
            \\check/i01_tuple_wild_linear design/p05_out_over_linear design/p06_linear_temp_field
        },
        .{
            "non_exhaustive_match",
            \\sema/a12_nested_exh sema/a13_refutable_let sema/b44_tuple_exh sema/b47_unit_exh
            \\sema/e05_option_exh
        },
        .{
            "origin_bound_violation",
            \\extra/fc_instance_breaks_from check/g02_pub_self_flow
        },
        .{
            "out_param_uninit",
            \\check/a10_out_index
        },
        .{
            "overlapping_impl",
            \\sema/a22_dup_inst_prim
        },
        .{
            "syntax_error",
            \\sema/b35_break
        },
        .{
            "trait_not_implemented",
            \\extra/fc_eq_not_ord sema/trait_missing sema/trait_unbound sema/a15_trait_bound sema/a21_callable_bound sema/a27_generic_cmp sema/d05b_copy_bound_call
        },
        .{
            "type_mismatch",
            \\sema/generic_method_return sema/generic_method_order
            \\check/p08a check/p08ctl check/p08f check/p08h
            \\sema/a01_ctor_args sema/a04_enum_param_confuse sema/a05_unknown_field sema/a07_while_cond
            \\sema/a09_array sema/a10_neg_unsigned sema/a11_wrong_enum_match sema/a14_bare_variant
            \\sema/a17_cmp sema/a19_index sema/a20_deref sema/a23_inst_sig sema/a24_rec_type sema/a25_for sema/for_owned sema/trait_ambiguous sema/for_range_bool sema/try_error sema/try_carrier
            \\sema/a26_variant_arity sema/a28_unresolved_var sema/b02b_generic_struct_confuse
            \\sema/b02c_generic_struct_pat sema/b03_some_fresh sema/b06_prim_method
            \\sema/b07_trait_generic_call sema/b09_closure_return sema/b19c_len_hijack
            \\sema/b26_arity sema/b28_unify_borrow sema/b36_builtin_arity sema/c02_ctor_rt sema/c03_deref
            \\sema/c05b_alias sema/c10_loop_break_val sema/c13_callable_bound2 sema/c16_assign_types
            \\sema/c17_tuple_pat sema/c19_ref_cmp sema/d02_default_body sema/d10_late_var
        },
        .{
            "unresolved_name",
            \\sema/a06_unknown_method sema/a18_len_push sema/c05_self sema/c07_method_on_tp
        },
        .{
            "use_of_moved_value",
            \\check/c02_once_twice check/e02_move_and_borrow_args check/e02b
        },
    }) |group| addKnownCases(b, test_step, exe, sound_dir ++ "must_reject/", group[1], group[0]);
    addKnownCases(b, test_step, exe, sound_dir ++ "must_accept/",
        \\check/p08ctl check/p09ctl check/p07ctl check/p10ctl check/p11_0 check/p11_ctrl_diff check/p12_direct
        \\check/b02_guard check/d20b_box_deref_twice check/d25_static_ref check/fc_loop_loan_before_issue
        \\check/fc_step_then_move check/fc_loop_move_step
        \\check/e07_mut_param_moved_view_false_pos check/f01_out_forward check/f02_try_local
        \\sema/a30_pat_alternatives sema/recursive_box_props sema/b02_generic_struct sema/b05_inst_generic sema/b19_coh sema/c09_ret_paths
        \\sema/d03_copy_bound sema/d04_generic_enum_ok sema/d05_copy_bound_fn sema/b25c_trait_bound_call sema/e02_fn_kinds sema/c14_fnvalue_generic
    , null);
    for ([_]struct { []const u8, []const u8 }{
        .{ "try_tail_box", "42\n" },
        .{ "trait_free", "3\n" },
        .{ "unit_eq", "true\n" },
        .{ "range_mut_value", "6\n" },
        .{ "generic_method_rename", "7\n" },
        .{ "b06_nested_tuple", "2\n" },
        .{ "c11_struct_pat_field", "3\n" },
        .{ "box_field_index", "42\n" },
        .{ "out_fieldwise", "42\n" },
        .{ "copy_aggregate", "3\n" },
        .{ "array_loop", "10\n" },
        .{ "array_mut_param", "25\n" },
        .{ "slice_len", "6\n" },
        .{ "borrow_binders_tree", "93\n" },
        .{ "borrow_binders_box", "210\n" },
        .{ "loop_break_value", "299\n" },
        .{ "match_all_diverge", "1\n" },
        .{ "match_alternatives", "3060\n" },
        .{ "literal_array_elem", "0\n" },
        .{ "literal_if_branch", "0\n" },
        .{ "literal_backprop", "0\n" },
        .{ "literal_backprop_uses", "29\n" },
        .{ "literal_array_backprop", "3\n" },
        .{ "char_compare_match", "4272\n" },
        .{ "unbox_run", "42\n" },
        .{ "nested_tuple_pattern", "2\n" },
        .{ "nested_alternatives", "3\n" },
        .{ "nested_variant_pattern", "3\n" },
        .{ "match_guards", "9112\n" },
        .{ "shared_outer_from_p", "3\n" },
        .{ "uninit_out_fill", "3\n" },
        .{ "uninit_store", "7\n" },
        .{ "uninit_array", "3\n" },
        .{ "mut_mut_arg", "9\n" },
        .{ "mut_mut_field_arg", "9\n" },
        .{ "array_repeat", "332\n" },
        .{ "array_repeat_once", "21\n" },
        .{ "int_conversions", "705033252\n" },
        .{ "option_match", "37\n" },
        .{ "strings", "504042\n" },
        .{ "generic_ord", "1763\n" },
        .{ "trait_dispatch", "214\n" },
        .{ "generic_eq", "11\n" },
        .{ "struct_ctor_call", "35\n" },
        .{ "autoderef_field", "5\n" },
        .{ "autoderef_box_field", "5\n" },
        .{ "field_shared_receiver", "7\n" },
        .{ "field_mut_receiver", "8\n" },
        .{ "temporary_receiver", "9\n" },
        .{ "implicit_borrow_arg", "42\n" },
        .{ "box_temporary_field", "3\n" },
        .{ "guard_box_loop", "6\n" },
        .{ "temporary_len", "35\n" },
        .{ "returned_str_len", "5\n" },
        .{ "bytes_len", "3\n" },
        .{ "closure_tuple_shadow", "3\n" },
        .{ "closure_tuple_param", "3\n" },
        .{ "closure_mut_param", "5\n" },
        .{ "trait_array_receiver", "5\n" },
        .{ "trait_named_dispatch", "15\n" },
        .{ "for_views", "143\n" },
        .{ "for_range", "6\n" },
        .{ "try_lambda", "42\n" },
        .{ "try_option", "142\n" },
        .{ "try_result", "49\n" },
        .{ "autoderef_index", "6\n" },
        .{ "autoderef_method", "7\n" },
        .{ "box_receiver", "42\n" },
        .{ "box_wildcard_drop", "10\n" },
        .{ "generic_nested_array", "5200100\n" },
        .{ "generic_nested_tuple", "9400300\n" },
        .{ "generic_nested_option", "7042\n" },
        .{ "become_agg_args", "1000\n" },
        .{ "become_agg_ret", "1007\n" },
        .{ "o0_aggregate_abi", "18\n" },
        .{ "index_through_box", "6\n" },
        .{ "index_through_box_field", "6\n" },
        .{ "dup_or_pattern", "1\n" },
        .{ "dup_variant_or_pattern", "1\n" },
        .{ "become_agg_param_o0", "1\n" },
        .{ "string_escapes", "10344\n" },
        .{ "closure_apply_capture", "42\n" },
        .{ "closure_two_types", "22\n" },
        .{ "closure_mut_local", "9\n" },
        .{ "closure_mut_generic", "2\n" },
        .{ "closure_move_copy", "0\n" },
        .{ "closure_mut_view_capture", "6\n" },
        .{ "closure_once_box", "12\n" },
        .{ "closure_once_never_called", "3\n" },
        .{ "closure_nested", "41\n" },
        .{ "closure_body_local", "14\n" },
        .{ "closure_as_fn_ptr", "84\n" },
        .{ "closure_move_struct", "7\n" },
        .{ "closure_generic_owner", "5\n" },
        .{ "closure_once_env_drop", "10\n" },
        .{ "closure_body_local_box", "9\n" },
        .{ "closure_shared_view", "17\n" },
        .{ "closure_generic_nested", "42\n" },
        .{ "closure_generic_two_instances", "42\n" },
        .{ "fn_item_value", "42\n" },
        .{ "fn_linear_through_ptr", "42\n" },
        .{ "fn_pick_returned", "10\n" },
        .{ "fn_recursion_via_value", "385\n" },
        .{ "fn_ptr_to_generic", "43\n" },
        .{ "become_fn_ptr_tramp", "12502500\n" },
        .{ "dyn_shared_ref", "42\n" },
        .{ "dyn_mut_ref", "6\n" },
        .{ "dyn_box_escape", "42\n" },
        .{ "dyn_box_fn_ptr", "42\n" },
        .{ "dyn_box_once", "9\n" },
        .{ "closure_native_agg_abi", "1305\n" },
        .{ "closure_generic_callee_forms", "67\n" },
        .{ "dyn_box_factory", "31\n" },
        .{ "become_many_args", "17235\n" },
        .{ "dyn_in_aggregates", "207\n" },
        .{ "dyn_reborrow", "1069\n" },
    }) |case| {
        const run_case = b.addRunArtifact(exe);
        run_case.setName(b.fmt("must_output {s}", .{case[0]}));
        run_case.addArg("run");
        run_case.addFileArg(b.path(b.fmt(sound_dir ++ "must_output/{s}.mt", .{case[0]})));
        run_case.expectStdOutEqual(case[1]);
        test_step.dependOn(&run_case.step);
    }
    // Realistic programs (examples/programs); each one's `-- expect:` line is its checksum.
    for ([_]struct { []const u8, []const u8 }{
        .{ "diff", "6065842034433838019\n" },
        .{ "collections", "1384144352\n" },
        .{ "vm", "798659706\n" },
        .{ "json", "535520970\n" },
    }) |case| {
        const run_case = b.addRunArtifact(exe);
        run_case.setName(b.fmt("program {s}", .{case[0]}));
        run_case.addArg("run");
        run_case.addFileArg(b.path(b.fmt("examples/programs/{s}.mt", .{case[0]})));
        run_case.expectStdOutEqual(case[1]);
        test_step.dependOn(&run_case.step);
    }
    // Counterexamples found by the design analyses and the fix reviews.
    inline for (.{
        .{
            "borrow_conflict",
            \\extra/bo_a_write_through_field_view extra/bo_q5a_loop_same_point extra/bo_q5g_move_holder_into_call extra/bo_q1b_id_content extra/bo_q1c_tuple_content
            \\extra/bo_q1d_struct_content extra/bo_q1f_struct_rr extra/bo_q1h_struct3
            \\extra/bo_q2a_owned_holder_flow extra/bo_q5b_arg_order
            \\extra/bo_q5h_move_holder_local extra/ow_q1_index_move extra/ow_q2_out_twice
            \\extra/ow_q6_box_shared_move
            \\extra/ow_q7_static_mutborrow extra/ow_q7_static_write sema/for_shared_write check/for_conflict extra/rb_bad1_three_level
            \\extra/rb_bad2_nested_holder extra/rb_bad3_moved_twice extra/rb_bad4_holder_write
            \\extra/rb_bad5_field_store_fn extra/rb_bad6_ret_own_field extra/ri_bad1_local_mut_move
            \\extra/ri_bad2_shared_move
            \\extra/ty_q8_move_shared extra/ty_x_once_twice extra/fc_pub_out_flow_write
            \\extra/fc_field_mut_handover extra/fc_field_mut_handover_param extra/fc_nested_view_handover
            \\extra/fc_borrow_binder_conflict extra/fc_borrow_binder_return extra/fc_borrow_binder_box_write
            \\extra/fc_mut_binder_shared_view extra/fc_mut_binder_immutable extra/fc_mut_binder_static extra/fc_guard_mutates_scrutinee extra/bo_q3h_no_from
        },
        .{
            "origin_bound_violation",
            \\extra/bo_q3h_shared_outer
        },
        .{
            "closure_capture_error",
            \\closure/inferred_view_store
            \\closure/captured_view_field_store
            \\extra/ow_q7_closure_escape2 extra/ow_q7_closure_escape_plain extra/ty_q2_guard_drop
            \\extra/bo_q2f_with_leak extra/ty_q2_cb_direct extra/ty_q2_cb_stash extra/bo_q2e_capture_to_capture
            \\closure/ret_env_borrow_bound closure/capturing_to_fn_ptr closure/mut_closure_to_shared_dyn
        },
        .{
            "borrow_conflict",
            \\extra/out_index
            \\closure/mut_call_needs_mut closure/once_through_view
        },
        .{
            "escape_violation",
            \\extra/ty_q4_deep
            \\extra/ty_q1_static_arrow2 extra/ty_x_generic_type_bound
        },
        .{
            "linear_not_consumed",
            \\extra/deep_linear
            \\closure/linear_capture_sibling
            \\extra/ow_q4_closure_linear extra/ri_bad4_linear_wild3 extra/fc_uninit_linear_unconsumed closure/linear_capture_dropped
        },
        .{
            "mut_ref_uninit_on_return",
            \\extra/rebind_mut_hole
            \\extra/ow_q1_reassign_param extra/ri_bad3_param_no_refill
        },
        .{
            "out_param_uninit",
            \\extra/out_rebind
            \\extra/fc_become_out_forward_partial
        },
        .{
            "non_exhaustive_match",
            \\extra/fc_alternatives_nonexhaustive extra/rs_bad4_nested_nonexh extra/rs_bad5_tuple_nonexh
        },
        .{
            "syntax_error",
            \\extra/rs_bad9_break_in_closure extra/ty_q4_mods
        },
        .{
            "trait_not_implemented",
            \\extra/trait_arg_bound closure/linear_capture_discard_bound closure/linear_capture_dyn closure/linear_capture_dyn_ref
        },
        .{
            "type_mismatch",
            \\extra/out_field
            \\extra/never_fn
            \\extra/never_ref
            \\extra/rs_bad10_opt extra/rs_bad1_ctor_nested extra/rs_bad2_generic_field
            \\extra/rs_bad3_enum_payload extra/rs_bad6_tp_cross extra/rs_bad7_if_branches extra/rs_bad8_arity
            \\extra/ty_q10_c extra/ty_q10_h extra/ty_q6_c extra/ty_q6_f extra/fc_assign_to_view
            \\extra/fc_binder_mix_linear extra/fc_literal_as_bool extra/fc_literal_as_struct extra/fc_rule3_bare_view_arg extra/fc_array_repeat_not_copy extra/fc_array_repeat_len extra/fc_widen_lossy extra/fc_conversion_unannotated extra/fc_literal_unsettled extra/fc_str_index extra/fc_bytes_not_str
            \\extra/ty_q1_linear_erase2 extra/ty_q1_linear_param closure/bare_arrow_param closure/become_closure closure/generic_fn_value_uninferred
        },
        .{
            "use_of_moved_value",
            \\extra/box_projected_move
            \\extra/out_double_deref
            \\extra/out_reborrow
            \\closure/boxed_once_twice
            \\closure/double_capture_move
            \\extra/fc_uninit_read_one_path extra/fc_box_deref_move extra/bo_q5e_move_view_then_reborrow extra/ow_q6_box_field_move extra/ow_q6_box_move_content
            \\extra/ow_q6_box_refill extra/ri_bad5_double_move_field extra/ri_bad6_arg_move_then_use
            \\extra/ty_x_once_arrow
        },
    }) |group| addKnownCases(b, test_step, exe, sound_dir ++ "must_reject/", group[1], group[0]);
    addKnownCases(b, test_step, exe, sound_dir ++ "must_accept/",
        \\extra/become_indirect_ok extra/fc_become_out_forward_ok extra/fc_pub_out_flow_ok extra/ow_q4_option_none extra/rb_ok1_read_after
        \\extra/rb_ok3_param_reborrow extra/rb_ok4_static extra/ri_ok1_param_refill extra/ri_ok2_sibling
        \\extra/ri_ok3_nested_tuple extra/ri_ok4_linear_all extra/ri_ok5_box_twice extra/ri_ok6_guard
        \\extra/rs_ok1_generic extra/rs_ok2_enum extra/rs_ok3_nested_match extra/rs_ok4_opt
        \\extra/rs_ok5_loop extra/rs_ok6_u64 extra/rs_ok7_result extra/rs_ok8_two_generic
        \\extra/rs_ok9_trait_inst
    , null);

    // Audit reproducers the compiler still gets wrong. Every case here fails today, so this step is
    // deliberately not part of `test`. When a fix lands, move the case into `tests/soundness`.
    const known = b.step("test-known-failures", "Run audit reproducers that the compiler currently gets wrong");
    const known_dir = "tests/known_failures/";
    inline for (.{
        .{
            "borrow_conflict",
            \\design/p10_temp_borrow
        },
    }) |group| addKnownCases(b, known, exe, known_dir ++ "must_reject/", group[1], group[0]);
    addKnownCases(b, known, exe, known_dir ++ "must_accept/",
        \\sema/d36_ok_generic
    , null);
    addKnownCases(b, known, exe, known_dir ++ "must_reject/", "extra/ty_q10_f", "type_mismatch");

    for (imports) |imp| test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = imp.module })).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = lib_mod })).step);
}

/// One `mutualc check` run per whitespace-separated name. `reject_code` null means the program must pass;
/// otherwise it must exit 1 and report that diagnostic code.
fn addKnownCases(b: *std.Build, step: *std.Build.Step, exe: *std.Build.Step.Compile, comptime dir: []const u8, names: []const u8, reject_code: ?[]const u8) void {
    var it = std.mem.tokenizeAny(u8, names, " \n");
    while (it.next()) |name| {
        const chk = b.addRunArtifact(exe);
        chk.setName(b.fmt(dir ++ "{s}.mt", .{name}));
        chk.addArg("check");
        chk.addFileArg(b.path(b.fmt(dir ++ "{s}.mt", .{name})));
        chk.expectExitCode(if (reject_code == null) 0 else 1);
        if (reject_code) |code| chk.addCheck(.{ .expect_stdout_match = b.fmt("error[{s}]", .{code}) });
        if (reject_code) |code| if (std.mem.eql(u8, code, "unsupported_feature")) chk.expectStdOutMatch("v0.2");
        step.dependOn(&chk.step);
    }
}
