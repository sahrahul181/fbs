const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const rt_mod = b.addModule("fbs_rt", .{
        .root_source_file = b.path("src/fbs_rt.zig"),
        .target = target,
        .optimize = optimize,
    });

    const rt_v2_mod = b.addModule("fbs_rt_v2", .{
        .root_source_file = b.path("src/v2/fbs_rt.zig"),
        .target = target,
        .optimize = optimize,
    });

    const gen_exe = b.addExecutable(.{
        .name = "fbs_gen",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/fbs_gen.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    b.installArtifact(gen_exe);

    const gen_v2_exe = b.addExecutable(.{
        .name = "fbs_gen_v2",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/v2/fbs_gen.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    b.installArtifact(gen_v2_exe);

    const run_cmd = b.addRunArtifact(gen_exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    const run_step = b.step("run", "Run fbs_gen");
    run_step.dependOn(&run_cmd.step);

    const run_v2_cmd = b.addRunArtifact(gen_v2_exe);
    run_v2_cmd.step.dependOn(b.getInstallStep());
    run_v2_cmd.addPassthruArgs();
    const run_v2_step = b.step("run-v2", "Run fbs_gen_v2");
    run_v2_step.dependOn(&run_v2_cmd.step);

    const rt_tests = b.addTest(.{ .root_module = rt_mod });
    const gen_tests = b.addTest(.{ .root_module = gen_exe.root_module });
    const rt_v2_tests = b.addTest(.{ .root_module = rt_v2_mod });
    const gen_v2_tests = b.addTest(.{ .root_module = gen_v2_exe.root_module });

    // Example: generate Zig bindings from examples/world.fbs and build/run examples/main.zig
    const gen_example = b.addRunArtifact(gen_exe);
    gen_example.addFileArg(b.path("examples/world.fbs"));
    gen_example.addArg("-o");
    const world_gen_file = gen_example.addOutputFileArg("world_gen.zig");

    const world_fbs_mod = b.createModule(.{
        .root_source_file = world_gen_file,
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "fbs_rt", .module = rt_mod },
        },
    });

    const example_mod = b.createModule(.{
        .root_source_file = b.path("examples/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "fbs_rt", .module = rt_mod },
            .{ .name = "world_fbs", .module = world_fbs_mod },
        },
    });

    const example_exe = b.addExecutable(.{
        .name = "fbs_example",
        .root_module = example_mod,
    });
    const run_example = b.addRunArtifact(example_exe);
    const example_step = b.step("example", "Generate schema and run the example");
    example_step.dependOn(&run_example.step);

    const example_tests = b.addTest(.{ .root_module = example_mod });

    // Stress test: generate Zig bindings from test/stress.fbs and run test/stress_test.zig
    const gen_stress = b.addRunArtifact(gen_exe);
    gen_stress.addFileArg(b.path("test/stress.fbs"));
    gen_stress.addArg("-o");
    const stress_gen_file = gen_stress.addOutputFileArg("stress_gen.zig");

    const stress_fbs_mod = b.createModule(.{
        .root_source_file = stress_gen_file,
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "fbs_rt", .module = rt_mod },
        },
    });

    const stress_mod = b.createModule(.{
        .root_source_file = b.path("test/stress_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "fbs_rt", .module = rt_mod },
            .{ .name = "stress_fbs", .module = stress_fbs_mod },
        },
    });

    const stress_tests = b.addTest(.{ .root_module = stress_mod });

    // Complex stress test: multi-file includes, scoped namespaces, bit_flags, fixed arrays,
    // optional scalars, float specials, non-table unions, key lookup, nested_flatbuffer, rpc
    const gen_complex_stress = b.addRunArtifact(gen_exe);
    gen_complex_stress.addFileArg(b.path("test/complex_stress.fbs"));
    gen_complex_stress.addArg("-I");
    gen_complex_stress.addDirectoryArg(b.path("test"));
    gen_complex_stress.addArg("-o");
    const complex_stress_gen_file = gen_complex_stress.addOutputFileArg("complex_stress_gen.zig");

    const complex_stress_fbs_mod = b.createModule(.{
        .root_source_file = complex_stress_gen_file,
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "fbs_rt", .module = rt_mod },
        },
    });

    const complex_stress_mod = b.createModule(.{
        .root_source_file = b.path("test/complex_stress_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "fbs_rt", .module = rt_mod },
            .{ .name = "complex_stress_fbs", .module = complex_stress_fbs_mod },
        },
    });

    const complex_stress_tests = b.addTest(.{ .root_module = complex_stress_mod });

    // v2 example: generate declarative Zig bindings from examples/world.fbs and build/run examples/v2_main.zig
    const gen_v2_example = b.addRunArtifact(gen_v2_exe);
    gen_v2_example.addFileArg(b.path("examples/world.fbs"));
    gen_v2_example.addArg("-o");
    const world_v2_gen_file = gen_v2_example.addOutputFileArg("world_v2_gen.zig");

    const world_v2_fbs_mod = b.createModule(.{
        .root_source_file = world_v2_gen_file,
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "fbs_rt", .module = rt_v2_mod },
        },
    });

    const example_v2_mod = b.createModule(.{
        .root_source_file = b.path("examples/v2_main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "fbs_rt", .module = rt_v2_mod },
            .{ .name = "world_fbs", .module = world_v2_fbs_mod },
        },
    });

    const example_v2_exe = b.addExecutable(.{
        .name = "fbs_example_v2",
        .root_module = example_v2_mod,
    });
    const run_example_v2 = b.addRunArtifact(example_v2_exe);
    const example_v2_step = b.step("example-v2", "Generate v2 schema and run the v2 example");
    example_v2_step.dependOn(&run_example_v2.step);

    const example_v2_tests = b.addTest(.{ .root_module = example_v2_mod });

    // v2 complex stress test
    const gen_v2_complex_stress = b.addRunArtifact(gen_v2_exe);
    gen_v2_complex_stress.addFileArg(b.path("test/complex_stress.fbs"));
    gen_v2_complex_stress.addArg("-I");
    gen_v2_complex_stress.addDirectoryArg(b.path("test"));
    gen_v2_complex_stress.addArg("-o");
    const v2_complex_stress_gen_file = gen_v2_complex_stress.addOutputFileArg("v2_complex_stress_gen.zig");

    const v2_complex_stress_fbs_mod = b.createModule(.{
        .root_source_file = v2_complex_stress_gen_file,
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "fbs_rt", .module = rt_v2_mod },
        },
    });

    const v2_complex_stress_mod = b.createModule(.{
        .root_source_file = b.path("test/v2_stress_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "fbs_rt", .module = rt_v2_mod },
            .{ .name = "complex_stress_fbs", .module = v2_complex_stress_fbs_mod },
        },
    });

    const v2_complex_stress_tests = b.addTest(.{ .root_module = v2_complex_stress_mod });

    // v2 fixture round-trip test wired directly into `zig build test`
    const gen_fixture = b.addRunArtifact(gen_v2_exe);
    gen_fixture.addFileArg(b.path("test/fixture.fbs"));
    gen_fixture.addArg("-o");
    const fixture_gen_file = gen_fixture.addOutputFileArg("fixture_gen.zig");

    const fixture_fbs_mod = b.createModule(.{
        .root_source_file = fixture_gen_file,
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "fbs_rt", .module = rt_v2_mod },
        },
    });

    const fixture_mod = b.createModule(.{
        .root_source_file = b.path("test/fixture_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "fbs_rt", .module = rt_v2_mod },
            .{ .name = "fixture_fbs", .module = fixture_fbs_mod },
        },
    });

    const fixture_tests = b.addTest(.{ .root_module = fixture_mod });

    const stress_step = b.step("stress", "Run generated stress and verifier fuzz tests (v1 & v2)");
    stress_step.dependOn(&b.addRunArtifact(stress_tests).step);
    stress_step.dependOn(&b.addRunArtifact(complex_stress_tests).step);
    stress_step.dependOn(&b.addRunArtifact(v2_complex_stress_tests).step);

    const v2_step = b.step("v2", "Run all v2 tests, example, and stress suite");
    v2_step.dependOn(&b.addRunArtifact(rt_v2_tests).step);
    v2_step.dependOn(&b.addRunArtifact(gen_v2_tests).step);
    v2_step.dependOn(&b.addRunArtifact(example_v2_tests).step);
    v2_step.dependOn(&b.addRunArtifact(fixture_tests).step);
    v2_step.dependOn(&b.addRunArtifact(v2_complex_stress_tests).step);
    v2_step.dependOn(&run_example_v2.step);

    const test_step = b.step("test", "Run runtime, codegen, and example tests (v1 & v2)");
    test_step.dependOn(&b.addRunArtifact(rt_tests).step);
    test_step.dependOn(&b.addRunArtifact(gen_tests).step);
    test_step.dependOn(&b.addRunArtifact(example_tests).step);
    test_step.dependOn(&b.addRunArtifact(rt_v2_tests).step);
    test_step.dependOn(&b.addRunArtifact(gen_v2_tests).step);
    test_step.dependOn(&b.addRunArtifact(example_v2_tests).step);
    test_step.dependOn(&b.addRunArtifact(fixture_tests).step);
}
