//! Nonblocking framed transport for one explicitly approved extension.
const std = @import("std");
const packages = @import("extension_packages.zig");
const FileStamp = @import("module.zig").FileStamp;

pub const Launch = struct {
    root: []const u8,
    name: []const u8,
    manifest: FileStamp,
    executable: packages.Executable,
};

pub const Factory = struct {
    context: *anyopaque,
    start: *const fn (*anyopaque, std.mem.Allocator, Launch) anyerror!Session,
};

/// Owned by one application thread. Received frames belong to the allocator
/// supplied at launch. A closed process remains owned until it is reaped.
pub const Session = struct {
    context: *anyopaque,
    send: *const fn (*anyopaque, []const u8) anyerror!void,
    receive: *const fn (*anyopaque, *usize) anyerror!?[]u8,
    advance: *const fn (*anyopaque) anyerror!usize,
    closeInput: *const fn (*anyopaque) void,
    exited: *const fn (*anyopaque) anyerror!bool,
    reap: *const fn (*anyopaque) anyerror!?u8,
    kill: *const fn (*anyopaque) anyerror!void,
    close: *const fn (*anyopaque) void,
};
