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
            .imports = &.{.{ .name = "mutual", .module = lib_mod }},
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
        .{ "tests/soundness/must_output/impl_enum.mt", "42\n" },
        .{ "tests/soundness/must_output/impl_lookup.mt", "42\n" },
        .{ "tests/soundness/must_output/impl_paths.mt", "42\n" },
        .{ "tests/soundness/must_output/impl_linear.mt", "42\n" },
        .{ "tests/soundness/must_output/extension_slice.mt", "3\n" },
        .{ "tests/soundness/must_output/try_tail_box.mt", "42\n" },
        .{ "tests/soundness/must_output/poly_inner_dot.mt", "7\n" },
        .{ "tests/soundness/must_output/poly_inner_fn.mt", "7\n" },
        .{ "tests/soundness/must_output/boxed_generic_dot.mt", "42\n" },
        .{ "tests/soundness/must_output/boxed_generic_fn.mt", "42\n" },
        .{ "tests/soundness/must_output/dot_closure_box.mt", "42\n" },
        .{ "tests/soundness/must_output/dot_closure_box_direct.mt", "42\n" },
        .{ "tests/soundness/must_output/dot_explicit_targs.mt", "42\n" },
        .{ "tests/soundness/must_output/dot_explicit_targs_direct.mt", "42\n" },
        .{ "tests/soundness/must_output/dot_len_closure_annot.mt", "3\n" },
        .{ "tests/soundness/must_output/dot_len_closure_generic.mt", "3\n" },
        .{ "tests/soundness/must_output/dot_len_builtin.mt", "1\n" },
        .{ "tests/soundness/must_output/dot_len_shadow_direct.mt", "42\n" },
        .{ "tests/soundness/must_output/dot_len_slice_pair.mt", "342\n" },
        .{ "tests/soundness/must_output/dot_len_view_direct.mt", "277\n" },
        .{ "tests/soundness/must_output/dot_len_generic_pair.mt", "4201\n" },
        .{ "tests/soundness/must_output/dot_len_box_outer.mt", "303\n" },
        .{ "tests/soundness/must_output/dot_len_deep_box.mt", "3\n" },
        .{ "tests/soundness/must_output/dot_len_foo.mt", "773\n" },
        .{ "tests/soundness/must_output/dot_len_arg.mt", "342\n" },
        .{ "tests/soundness/must_output/dot_len_box_generic.mt", "303\n" },
        .{ "tests/soundness/must_output/dot_len_selfcall.mt", "3\n" },
        .{ "tests/soundness/must_output/dot_len_generic_array.mt", "101\n" },
        .{ "tests/soundness/must_output/dot_len_box_instance.mt", "3\n" },
        .{ "tests/soundness/must_output/dot_layer_writable.mt", "42\n" },
        .{ "tests/soundness/must_output/impl_same_name_literal.mt", "42\n" },
        .{ "tests/soundness/must_output/item_where_block_param.mt", "42\n" },
        .{ "tests/soundness/must_output/impl_where_self.mt", "42\n" },
        .{ "tests/soundness/must_output/where_self_trait.mt", "42\n" },
        .{ "tests/soundness/must_output/item_where_self.mt", "42\n" },
        .{ "tests/soundness/must_output/impl_block_bound_body.mt", "42\n" },
        .{ "tests/soundness/must_output/trait_super_bound.mt", "42\n" },
        .{ "tests/soundness/must_output/trait_transitive.mt", "42\n" },
        .{ "tests/soundness/must_output/dot_multi_param.mt", "42\n" },
        .{ "tests/soundness/must_output/dot_multi_param_direct.mt", "42\n" },
        .{ "tests/soundness/must_output/dot_trait_len_builtin.mt", "1\n" },
        .{ "tests/soundness/must_output/dot_trait_len_shadow_direct.mt", "42\n" },
        .{ "tests/soundness/must_output/dot_literal_receiver.mt", "42\n" },
        .{ "tests/soundness/must_output/dot_literal_receiver_direct.mt", "42\n" },
        .{ "tests/soundness/must_output/dot_copy_view.mt", "42\n" },
        .{ "tests/soundness/must_output/dot_view_layer.mt", "42\n" },
        .{ "tests/soundness/must_output/tail_mut_view.mt", "42\n" },
        .{ "tests/soundness/must_output/tail_trait_view.mt", "42\n" },
        .{ "tests/soundness/must_output/c_var_named.mt", "42\n" },
        .{ "tests/soundness/must_output/variant_named_order.mt", "42\n" },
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
        .{ "tests/soundness/must_trap/div_by_zero.mt", null },
        .{ "tests/soundness/must_trap/rem_by_zero.mt", null },
        .{ "tests/soundness/must_trap/signed_min_div_neg1.mt", null },
        .{ "tests/soundness/must_trap/sub_overflow.mt", null },
        .{ "tests/soundness/must_trap/mul_overflow.mt", null },
        .{ "tests/soundness/must_trap/slice_oob.mt", null },
        .{ "tests/soundness/must_trap/panic_call.mt", null },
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
        .{ "tests/soundness/must_output/double_ref_slice_len.mt", "5\n" },
        .{ "tests/soundness/must_output/uninit_out_fieldwise.mt", "42\n" },
        .{ "tests/soundness/must_output/uninit_out_nested.mt", "42\n" },
        .{ "tests/soundness/must_output/uninit_out_nested_direct.mt", "42\n" },
        .{ "tests/soundness/must_output/uninit_fieldwise_direct.mt", "42\n" },
        .{ "tests/soundness/must_output/moved_out_fieldwise.mt", "45\n" },
        .{ "tests/soundness/must_output/b06_nested_tuple.mt", "2\n" },
        .{ "tests/soundness/must_output/c11_struct_pat_field.mt", "3\n" },
        .{ "tests/soundness/must_output/box_field_index.mt", "42\n" },
        .{ "tests/soundness/must_output/out_fieldwise.mt", "42\n" },
        .{ "tests/soundness/must_output/copy_aggregate.mt", "3\n" },
        .{ "tests/soundness/must_output/array_loop.mt", "10\n" },
        .{ "tests/soundness/must_output/array_mut_param.mt", "25\n" },
        .{ "tests/soundness/must_output/slice_len.mt", "6\n" },
        .{ "tests/soundness/must_output/borrow_binders_tree.mt", "93\n" },
        .{ "tests/soundness/must_output/borrow_binders_box.mt", "210\n" },
        .{ "tests/soundness/must_output/loop_break_value.mt", "299\n" },
        .{ "tests/soundness/must_output/match_all_diverge.mt", "1\n" },
        .{ "tests/soundness/must_output/match_alternatives.mt", "3060\n" },
        .{ "tests/soundness/must_output/literal_array_elem.mt", "0\n" },
        .{ "tests/soundness/must_output/literal_if_branch.mt", "0\n" },
        .{ "tests/soundness/must_output/literal_backprop.mt", "0\n" },
        .{ "tests/soundness/must_output/literal_backprop_uses.mt", "29\n" },
        .{ "tests/soundness/must_output/literal_array_backprop.mt", "3\n" },
        .{ "tests/soundness/must_output/char_compare_match.mt", "4272\n" },
        .{ "tests/soundness/must_output/unbox_run.mt", "42\n" },
        .{ "tests/soundness/must_output/nested_tuple_pattern.mt", "2\n" },
        .{ "tests/soundness/must_output/nested_alternatives.mt", "3\n" },
        .{ "tests/soundness/must_output/nested_variant_pattern.mt", "3\n" },
        .{ "tests/soundness/must_output/match_guards.mt", "9112\n" },
        .{ "tests/soundness/must_output/shared_outer_from_p.mt", "3\n" },
        .{ "tests/soundness/must_output/uninit_out_fill.mt", "3\n" },
        .{ "tests/soundness/must_output/uninit_store.mt", "7\n" },
        .{ "tests/soundness/must_output/uninit_array.mt", "3\n" },
        .{ "tests/soundness/must_output/mut_mut_arg.mt", "9\n" },
        .{ "tests/soundness/must_output/mut_mut_field_arg.mt", "9\n" },
        .{ "tests/soundness/must_output/array_repeat.mt", "332\n" },
        .{ "tests/soundness/must_output/array_repeat_once.mt", "21\n" },
        .{ "tests/soundness/must_output/int_conversions.mt", "705033252\n" },
        .{ "tests/soundness/must_output/option_match.mt", "37\n" },
        .{ "tests/soundness/must_output/strings.mt", "504042\n" },
        .{ "tests/soundness/must_output/generic_ord.mt", "1763\n" },
        .{ "tests/soundness/must_output/generic_eq.mt", "11\n" },
        .{ "tests/soundness/must_output/struct_ctor_call.mt", "35\n" },
        .{ "tests/soundness/must_output/string_escapes.mt", "10344\n" },
        .{ "tests/soundness/must_output/where_callable_bound.mt", "42\n" },
        .{ "tests/soundness/must_output/dyn_box_once_small_capture.mt", "42\n" },
        .{ "tests/soundness/must_output/generic_box_dyn_holder.mt", "1242\n" },
        .{ "tests/soundness/must_output/closure_generic_nested_large.mt", "1200\n" },
        .{ "tests/soundness/must_output/closure_generic_nested_box.mt", "42\n" },
        .{ "tests/soundness/must_output/try_result_ref_ok.mt", "49\n" },
        .{ "tests/soundness/must_output/closure_capture_late_copy.mt", "2\n" },
        .{ "tests/soundness/must_output/d36_ok_generic.mt", "42\n" },
        .{ "tests/soundness/must_output/indirect_out_param.mt", "42\n" },
        .{ "tests/soundness/must_output/user_ident_move_variant.mt", "7\n" },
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

    inline for (.{ "tail_trait_view", "impl_enum" }) |name| {
        const tail_method = b.addRunArtifact(exe);
        tail_method.addArg("emit-llvm");
        tail_method.addFileArg(b.path("tests/soundness/must_output/" ++ name ++ ".mt"));
        tail_method.expectStdOutMatch("musttail call");
        test_step.dependOn(&tail_method.step);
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

    // Soundness regression corpus: must_reject cases are grouped by the diagnostic `check` has to
    // report, must_accept cases have to pass, and must_output cases run under `test-native`.
    const sound_dir = "tests/soundness/";
    inline for (.{
        .{
            "unsupported_feature",
            \\frontend/p26a sema/a29_dyn check/c06b_vec_ref sema/b23_assoc
            \\extra/ow_q5_pinned_move extra/ow_q7_static_move
        },
        .{
            "unresolved_name",
            \\sema/dot_len_bare
            \\sema/free_dot sema/impl_bare sema/trait_transitive_wrong_arg
            \\sema/relaxed_owned_nonview_dot sema/dot_owned_box sema/dot_owned_view
            \\frontend/p25a frontend/p25g frontend/s16a
            \\sema/a06_unknown_method sema/c05_self sema/c07_method_on_tp
        },
        .{
            "duplicate_definition",
            \\sema/impl_duplicate
            \\frontend/s13a frontend/method_named_main frontend/trait_duplicate frontend/s13b frontend/s13c frontend/s13d
        },
        .{
            "syntax_error",
            \\sema/outside_self sema/impl_rebind sema/impl_receiver
            \\frontend/variant_pattern_mixed frontend/struct_pattern_mixed
            \\frontend/s04a frontend/trait_receiver frontend/s10g frontend/s15b frontend/s15c frontend/s15e frontend/s13e frontend/s13g
            \\sema/b35_break sema/b35_continue extra/rs_bad9_break_in_closure
        },
        .{
            "borrow_conflict",
            \\sema/dot_layer_unwritable sema/dot_layer_view
            \\check/trait check/trait_func check/flow_trait check/flow_trait_free check/become_dot check/tail_trait
            \\check/p08a check/p08ctl check/p08f
            \\check/shared_auto_field check/shared_auto_index check/shared_auto_receiver check/holder_mut_arg check/holder_mut_receiver sema/range_mut_borrow
            \\check/p07c check/p08b check/p08c check/p09a check/p09ctl check/p10a check/p10ctl check/p11_0 check/p11_1 check/p11_ctrl_diff check/p16b check/p16c
            \\check/enum_payload_borrow_conflict check/guard_binder_borrow_uaf design/p10_temp_borrow check/temp_borrow_block_escape check/temp_borrow_become_rvalue
            \\check/arg_unnamed_struct_mut_view_alias check/arg_unnamed_tuple_mut_view_alias sema/for_mut_binder_shared_slice
            \\check/autoderef_alias check/become_implicit_local check/implicit_borrow_origin check/two_phase_through_view
            \\check/c01_trait_flow extra/fc_trait_dispatch_alias check/e01_closure_shared_noncopy check/a01_moved_param_view check/a03_view_field_store check/a04_nested_view_content
            \\check/a05_move_through_local_mut check/a06_move_via_moved_param
            \\check/a07_closure_ret_capture check/b14b_move_out_shared_deref
            \\check/b19_holder_field_reborrow check/c16_field_content check/c17_store_field
            \\check/d04_tail_flow check/d05_become_indirect check/d20_box_deref_field check/e02c
            \\check/h01_holder_reborrow_live check/h02_double_deref check/h03_ref_ref
            \\check/i03_two_phase_move design/p01_viewofview
            \\design/p13_view_param_move design/q11_mut_view_of_view
            \\extra/bo_a_write_through_field_view extra/bo_q5a_loop_same_point extra/bo_q1b_id_content extra/bo_q1c_tuple_content
            \\extra/bo_q1d_struct_content extra/bo_q1f_struct_rr extra/bo_q1h_struct3
            \\extra/bo_q2a_owned_holder_flow extra/bo_q5b_arg_order
            \\extra/bo_q5h_move_holder_local extra/ow_q1_index_move extra/ow_q2_out_twice
            \\extra/ow_q6_box_shared_move
            \\extra/ow_q7_static_mutborrow extra/ow_q7_static_write sema/for_shared_write check/for_conflict extra/rb_bad1_three_level
            \\extra/rb_bad2_nested_holder extra/rb_bad3_moved_twice
            \\extra/rb_bad5_field_store_fn extra/ri_bad2_shared_move
            \\extra/ty_q8_move_shared extra/ty_q8_move_shared_match extra/fc_pub_out_flow_write
            \\extra/fc_field_mut_handover extra/fc_field_mut_handover_param extra/fc_nested_view_handover
            \\extra/fc_borrow_binder_conflict extra/fc_borrow_binder_return extra/fc_borrow_binder_box_write
            \\extra/fc_mut_binder_shared_view extra/fc_mut_binder_immutable extra/fc_mut_binder_static extra/fc_guard_mutates_scrutinee extra/bo_q3h_no_from
            \\extra/out_index closure/mut_call_needs_mut closure/once_through_view
        },
        .{
            "closure_capture_error",
            \\check/g06_closure_flow design/r01_closure_flow design/r13_closure_dangle
            \\closure/inferred_view_store closure/captured_view_field_store
            \\closure/ret_env_borrow_bound closure/mut_closure_to_shared_dyn
            \\closure/rule37_capture_mut_view_store closure/rule37_indirect_reborrow_uaf closure/capturing_to_fn_ptr
        },
        .{
            "dangling_return_view",
            \\check/p11_ret check/p12_direct check/p12_dyn check/p12_fp
            \\check/b01_copy_view_param check/c24_indirect_param_capture
            \\extra/rb_bad6_ret_own_field check/address_taken_field_view check/address_taken_index_view
            \\check/disjoint_content_nested_escape
        },
        .{
            "escape_violation",
            \\sema/c04_escape_arrow extra/ty_q4_deep extra/ty_q1_static_arrow2
            \\extra/ty_x_generic_type_bound extra/ty_x_generic_type_bound_param extra/ty_x_generic_type_bound_ret
            \\sema/b08c_escape_ctor_turbofish sema/b08c_escape_box_mut
        },
        .{
            "linear_not_consumed",
            \\check/try_tail_linear check/try_linear_unused
            \\check/b12_linear_struct_pat check/b13_linear_variant_wild check/f21_out_over_linear
            \\check/i01_tuple_wild_linear design/p06_linear_temp_field
            \\extra/deep_linear closure/linear_capture_sibling
            \\extra/ow_q4_closure_linear extra/ri_bad4_linear_wild3 extra/fc_uninit_linear_unconsumed closure/linear_capture_dropped
        },
        .{
            "mut_ref_uninit_on_return",
            \\extra/rebind_mut_hole extra/ri_bad3_param_no_refill
        },
        .{
            "non_exhaustive_match",
            \\sema/a12_nested_exh sema/a13_refutable_let sema/b47_unit_exh
            \\sema/e05_option_exh sema/e05_result_exh
            \\extra/fc_alternatives_nonexhaustive extra/rs_bad5_tuple_nonexh
        },
        .{
            "origin_bound_violation",
            \\check/self_flow_trait check/self_flow_bound check/self_flow_via_helper check/self_flow_other
            \\extra/fc_instance_breaks_from check/g02_pub_self_flow extra/bo_q3h_shared_outer
        },
        .{
            "out_param_uninit",
            \\check/trait_out_uninit
            \\check/a10_out_index extra/out_rebind extra/fc_become_out_forward_partial
        },
        .{
            "overlapping_impl",
            \\sema/a22_dup_inst_prim
        },
        .{
            "trait_not_implemented",
            \\sema/impl_where_self_fail sema/dot_bound_layer
            \\extra/fc_eq_not_ord sema/trait_missing sema/trait_unbound sema/a15_trait_bound sema/a21_callable_bound sema/a27_generic_cmp sema/d05b_copy_bound_call
            \\sema/a23_inst_missing_method extra/ty_q4_copy_view_mut sema/inst_trait_param_bound sema/trait_bound_wrong_arg
            \\extra/trait_arg_bound closure/linear_capture_discard_bound closure/linear_capture_dyn closure/linear_capture_dyn_ref
        },
        .{
            "type_mismatch",
            \\sema/dot_len_typearg sema/a18_len_arity sema/dot_len_infer_later sema/dot_len_infer_escape
            \\sema/dot_layer_arg_mismatch
            \\sema/impl_mut_path sema/impl_repeat sema/unsized_default sema/impl_alias sema/impl_builtin sema/impl_foreign sema/impl_specialized sema/impl_ambiguous sema/receiver_form sema/unsized_receiver
            \\sema/c_mixed sema/variant_mixed
            \\sema/generic_method_return sema/generic_method_order
            \\sema/a01_ctor_args sema/a04_enum_param_confuse sema/a05_unknown_field sema/a07_while_cond
            \\sema/a09_array sema/a10_neg_unsigned sema/a11_wrong_enum_match sema/a14_bare_variant
            \\sema/a17_cmp sema/a19_index sema/a19_index_bool sema/a20_deref sema/a23_inst_sig sema/a24_rec_type sema/for_owned sema/trait_ambiguous sema/for_range_bool sema/try_error sema/try_carrier
            \\sema/a26_variant_arity sema/a26_variant_pat_arity sema/a28_unresolved_var sema/b02b_generic_struct_confuse
            \\sema/b02c_generic_struct_pat sema/b03_some_fresh sema/b06_prim_method
            \\sema/b07_trait_generic_call sema/b09_closure_return sema/b19c_len_hijack
            \\sema/b26_arity sema/b26_arity_missing sema/b28_unify_borrow sema/b36_builtin_arity sema/b36_builtin_arity_some_extra sema/b36_builtin_arity_some_empty
            \\sema/c05b_alias sema/c10_loop_break_val sema/c13_callable_bound2 sema/c16_assign_types
            \\sema/c17_tuple_pat sema/c17_tuple_pat_scalar sema/c19_ref_cmp sema/d02_default_body sema/d10_late_var sema/d10_late_var_field
            \\sema/unsized_struct_slice sema/unsized_return_str sema/unsized_option_slice sema/unsized_dyn_value sema/unsized_generic_body_local
            \\sema/inst_method_stronger_bound sema/inst_unconstrained_param sema/trait_bound_arity sema/inst_builtin_copy sema/become_extern
            \\extra/out_field extra/never_fn extra/never_ref
            \\extra/rs_bad10_opt extra/rs_bad2_generic_field
            \\extra/rs_bad3_enum_payload extra/rs_bad7_if_branches extra/rs_bad8_arity
            \\extra/ty_q10_c extra/ty_q10_f extra/ty_q10_h extra/ty_q6_c extra/ty_q6_c_const_add_overflow extra/ty_q6_c_const_sub_underflow extra/ty_q6_c_const_div_zero extra/ty_q6_c_spaced_neg_min extra/ty_q6_f extra/fc_assign_to_view
            \\extra/out_escape_return extra/out_escape_tuple extra/out_escape_option extra/out_escape_generic
            \\extra/fc_binder_mix_linear extra/fc_literal_as_bool extra/fc_rule3_bare_view_arg extra/fc_array_repeat_not_copy extra/fc_array_repeat_len extra/fc_widen_lossy extra/fc_conversion_unannotated extra/fc_literal_unsettled extra/fc_str_index extra/fc_bytes_not_str
            \\closure/bare_arrow_param closure/bare_arrow_return closure/become_closure closure/generic_fn_value_uninferred
        },
        .{
            "use_of_moved_value",
            \\check/c02_once_twice check/e02b
            \\extra/box_projected_move extra/out_double_deref extra/out_reborrow
            \\closure/boxed_once_twice closure/double_capture_move
            \\extra/fc_uninit_read_one_path extra/fc_box_deref_move extra/bo_q5e_move_view_then_reborrow extra/ow_q6_box_field_move extra/ow_q6_box_deref_field_move extra/ow_q1_owned_array_index_move
            \\extra/ri_bad5_double_move_field extra/ri_bad6_arg_move_then_use
            \\extra/ty_x_once_arrow
        },
    }) |group| addKnownCases(b, test_step, exe, sound_dir ++ "must_reject/", group[1], group[0]);
    addKnownCases(b, test_step, exe, sound_dir ++ "must_accept/",
        \\frontend/trait_self frontend/trait_zero
        \\check/p08ctl check/p09ctl check/p07ctl check/p10ctl check/p11_0 check/p11_ctrl_diff check/p12_direct
        \\check/b02_guard check/d20b_box_deref_twice check/d25_static_ref check/fc_loop_loan_before_issue
        \\check/fc_step_then_move check/fc_loop_move_step
        \\check/e07_mut_param_moved_view_false_pos check/f01_out_forward check/f02_try_local check/hof_non_returning_view check/pub_shared_view_peek
        \\sema/nested_dot sema/a30_pat_alternatives sema/recursive_box_props sema/recursive_view_ref sema/b02_generic_struct sema/b05_inst_generic sema/b19_coh sema/c09_ret_paths
        \\sema/d03_copy_bound sema/d04_generic_enum_ok sema/d05_copy_bound_fn sema/b25c_trait_bound_call sema/e02_fn_kinds sema/c14_fnvalue_generic
        \\extra/become_indirect_ok extra/fc_become_out_forward_ok extra/fc_pub_out_flow_ok extra/ow_q4_option_none extra/rb_ok1_read_after
        \\extra/rb_ok3_param_reborrow extra/ri_ok1_param_refill
        \\extra/ri_ok4_linear_all extra/ri_ok5_box_twice
        \\extra/rs_ok3_nested_match extra/rs_ok8_two_generic
    , null);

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
        const cases = [_]struct { name: []const u8, message: []const u8 }{
            .{ .name = "sema/dot_layer_unwritable", .message = "mutating method call requires a writable receiver" },
            .{ .name = "sema/dot_layer_view", .message = "mutating method call requires a writable receiver" },
            .{ .name = "sema/a18_len_arity", .message = "`len` takes no arguments" },
            .{ .name = "sema/dot_len_typearg", .message = "builtin `len` takes no type arguments" },
            .{ .name = "sema/dot_len_infer_later", .message = "annotate the receiver" },
            .{ .name = "sema/dot_len_infer_escape", .message = "annotate the receiver" },
            .{ .name = "sema/dot_layer_arg_mismatch", .message = "type mismatch in expression" },
            .{ .name = "sema/impl_where_self_fail", .message = "type argument violates its Copy bound" },
            .{ .name = "sema/dot_bound_layer", .message = "type argument violates its Copy bound" },
            .{ .name = "sema/free_dot", .message = "use `f(x)`" },
            .{ .name = "sema/impl_ambiguous", .message = "ambiguous method" },
        };
        for (cases) |case| if (std.mem.eql(u8, name, case.name)) chk.expectStdOutMatch(case.message);
        step.dependOn(&chk.step);
    }
}
