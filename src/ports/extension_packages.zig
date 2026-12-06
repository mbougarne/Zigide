//! Read-only, handle-scoped inputs for extension discovery.
const std = @import("std");
const fs = @import("module.zig");

pub const Platform = enum { macos_arm64, unsupported };
pub const Source = struct {
    context: *anyopaque,
    platform: Platform,
    open: *const fn (*anyopaque, std.mem.Allocator, []const u8) anyerror!Directory,
};
pub const Entry = struct { name: []const u8, kind: enum { directory, link, other } };

/// The iterator lends the name until the next read. Opens are relative to
/// this directory handle and reject symbolic links.
pub const Directory = struct {
    context: *anyopaque,
    next: *const fn (*anyopaque) anyerror!?Entry,
    openPackage: *const fn (*anyopaque, []const u8) anyerror!Package,
    close: *const fn (*anyopaque) void,
};
pub const Package = struct {
    context: *anyopaque,
    readManifest: *const fn (*anyopaque, std.mem.Allocator, usize) anyerror!fs.FileData,
    inspectExecutable: *const fn (*anyopaque, []const u8) anyerror!fs.FileStamp,
    verify: *const fn (*anyopaque, fs.FileStamp, ?Executable) anyerror!void,
    close: *const fn (*anyopaque) void,
};
pub const Executable = struct { path: []const u8, stamp: fs.FileStamp };
