const std = @import("std");

/// SQLite (public domain amalgamation, vendor/sqlite) compiled into the app, so the binary has no
/// system library dependency and cross-compiles to every target. Always optimized: a debug SQLite
/// is slow and nobody steps through it.
fn sqliteLib(b: *std.Build, target: std.Build.ResolvedTarget) *std.Build.Step.Compile {
    const mod = b.createModule(.{
        .target = target,
        .optimize = .ReleaseFast,
        .link_libc = true,
    });
    mod.addCSourceFile(.{
        .file = b.path("vendor/sqlite/sqlite3.c"),
        .flags = &.{
            "-DSQLITE_THREADSAFE=1",
            "-DSQLITE_DQS=0",
            "-DSQLITE_DEFAULT_MEMSTATUS=0",
            "-DSQLITE_DEFAULT_WAL_SYNCHRONOUS=1",
            "-DSQLITE_OMIT_LOAD_EXTENSION",
            "-DSQLITE_OMIT_DEPRECATED",
            "-DSQLITE_OMIT_SHARED_CACHE",
            "-DSQLITE_USE_ALLOCA",
        },
    });
    return b.addLibrary(.{ .name = "sqlite3", .linkage = .static, .root_module = mod });
}

/// XZ Embedded (0BSD, vendor/xz-embedded): a streaming .xz decoder for `.tar.xz` tool downloads.
/// Zig's std xz reader holds a whole xz block in memory; Blender and LLVM ship single blocks of
/// several GB.
fn xzLib(b: *std.Build, target: std.Build.ResolvedTarget) *std.Build.Step.Compile {
    const mod = b.createModule(.{
        .target = target,
        .optimize = .ReleaseFast,
        .link_libc = true,
    });
    mod.addIncludePath(b.path("vendor/xz-embedded"));
    mod.addCSourceFiles(.{
        .root = b.path("vendor/xz-embedded"),
        .files = &.{ "xz_crc32.c", "xz_crc64.c", "xz_dec_stream.c", "xz_dec_lzma2.c", "xz_dec_bcj.c" },
        .flags = &.{
            "-DXZ_USE_CRC64",
            "-DXZ_DEC_ANY_CHECK",
            "-DXZ_DEC_X86",
            "-DXZ_DEC_ARM",
            "-DXZ_DEC_ARMTHUMB",
            "-DXZ_DEC_ARM64",
            "-DXZ_DEC_POWERPC",
            "-DXZ_DEC_IA64",
            "-DXZ_DEC_SPARC",
            "-DXZ_DEC_RISCV",
        },
    });
    return b.addLibrary(.{ .name = "xz", .linkage = .static, .root_module = mod });
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const strip = b.option(bool, "strip", "Strip debug info (smaller release binaries)") orelse false;
    const sqlite = sqliteLib(b, target);
    const xz = xzLib(b, target);

    const root_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .strip = strip,
    });
    root_mod.linkLibrary(sqlite);
    root_mod.linkLibrary(xz);

    const exe = b.addExecutable(.{
        .name = "b2course",
        .root_module = root_mod,
    });
    b.installArtifact(exe);

    const run_step = b.step("run", "Run b2course");
    const run_cmd = b.addRunArtifact(exe);
    run_step.dependOn(&run_cmd.step);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();

    const test_mod = b.createModule(.{
        .root_source_file = b.path("src/tests.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    test_mod.linkLibrary(sqlite);
    test_mod.linkLibrary(xz);

    const unit_tests = b.addTest(.{
        .root_module = test_mod,
    });
    const run_tests = b.addRunArtifact(unit_tests);
    const test_step = b.step("test", "Run all backend unit and integration tests");
    test_step.dependOn(&run_tests.step);
}
