const std = @import("std");

pub fn build(b: *std.Build) !void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const vaxis = b.dependency("vaxis", .{ .target = target, .optimize = optimize });
    // Match Vaxis's options so Zig resolves both declarations to one module.
    const uucode = b.dependency("uucode", .{
        .target = target,
        .optimize = optimize,
        .fields = @as([]const []const u8, &.{
            "east_asian_width",
            "grapheme_break",
            "general_category",
            "is_emoji_presentation",
        }),
    });
    const tui = b.addModule("slimtui", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "vaxis", .module = vaxis.module("vaxis") },
            .{ .name = "uucode", .module = uucode.module("uucode") },
        },
    });
    const lib = b.addLibrary(.{
        .name = "slimtui",
        .linkage = .static,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/c_api.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .pic = true,
            .imports = &.{.{ .name = "slimtui", .module = tui }},
        }),
    });
    // Foreign linkers need Zig's runtime helpers in the archive as well.
    lib.bundle_compiler_rt = true;
    lib.installHeader(b.path("include/slimtui.h"), "slimtui.h");
    b.step("c-api", "Install the static library and binding header").dependOn(&b.addInstallArtifact(lib, .{}).step);

    // Binding builds don't need the diff viewer's grammar downloads.
    if (b.option(bool, "c-api-only", "Configure only the C library and header") orelse false) return;

    const counter = b.addExecutable(.{
        .name = "counter",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/counter.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "slimtui", .module = tui }},
        }),
    });
    b.step("run", "Run the interactive counter").dependOn(&exampleRun(b, counter, b.getInstallStep()).step);
    const find = b.addExecutable(.{
        .name = "slimtui-find",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/find.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "slimtui", .module = tui }},
        }),
    });
    b.step("find", "Try the interactive Find field").dependOn(&exampleRun(b, find, b.getInstallStep()).step);
    const browser = b.addExecutable(.{
        .name = "browser",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/browser.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "slimtui", .module = tui }},
        }),
    });
    const browse = exampleRun(b, browser, b.getInstallStep());
    browse.addPassthruArgs();
    b.step("browser", "Browse a directory read-only").dependOn(&browse.step);
    const splits = b.addExecutable(.{
        .name = "splits",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/splits.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "slimtui", .module = tui }},
        }),
    });
    b.step("splits", "Try nested draggable panes").dependOn(&exampleRun(b, splits, b.getInstallStep()).step);
    const windows = b.addExecutable(.{
        .name = "windows",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/windows.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "slimtui", .module = tui }},
        }),
    });
    b.step("windows", "Try scrollable child windows").dependOn(&exampleRun(b, windows, b.getInstallStep()).step);
    const demo = b.addExecutable(.{
        .name = "demo",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/demo.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "slimtui", .module = tui }},
        }),
    });
    b.step("demo", "Explore custom widgets and drawing").dependOn(&exampleRun(b, demo, b.getInstallStep()).step);
    const log_viewer = b.addExecutable(.{
        .name = "log-viewer",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/log.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "slimtui", .module = tui }},
        }),
    });
    const log_run = exampleRun(b, log_viewer, b.getInstallStep());
    log_run.addPassthruArgs();
    b.step("log", "Follow a log file or run the live demo").dependOn(&log_run.step);

    const tests = b.addTest(.{ .root_module = tui });
    const test_step = b.step("test", "Run headless tests");
    test_step.dependOn(&b.addRunArtifact(tests).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = splits.root_module })).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = browser.root_module })).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = log_viewer.root_module })).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = windows.root_module })).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = demo.root_module })).step);
    const example_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("examples/counter_tests.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "slimtui", .module = tui }},
    }) });
    test_step.dependOn(&b.addRunArtifact(example_tests).step);

    if (!(b.option(bool, "diff", "Enable the diff viewer and its Tree-sitter dependency") orelse true)) return;
    const syntax = try b.dependencyLazy("syntax", .{ .target = target, .optimize = optimize });
    const viewer = b.addExecutable(.{
        .name = "diff-viewer",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/diff/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "slimtui", .module = tui },
                .{ .name = "syntax", .module = syntax.module("syntax") },
            },
        }),
    });
    // Keep the grammar bundle out of the default install.
    const install_diff = b.step("install-diff", "Install the diff viewer without running it");
    const diff = exampleRun(b, viewer, install_diff);
    const install_examples = b.step("install-examples", "Install all example binaries, including the diff viewer");
    install_examples.dependOn(b.getInstallStep());
    install_examples.dependOn(install_diff);
    diff.addPassthruArgs();
    diff.stdio = .inherit;
    b.step("diff", "Browse a Git commit or patch").dependOn(&diff.step);
    const diff_tests = b.addTest(.{ .root_module = viewer.root_module });
    b.step("test-diff", "Test the diff viewer").dependOn(&b.addRunArtifact(diff_tests).step);
}

fn exampleRun(b: *std.Build, exe: *std.Build.Step.Compile, install_group: *std.Build.Step) *std.Build.Step.Run {
    const install = b.addInstallArtifact(exe, .{});
    install_group.dependOn(&install.step);
    const run = b.addRunArtifact(exe);
    run.step.dependOn(&install.step);
    return run;
}
