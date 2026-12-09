//! Borrowed, application-facing contracts. No platform or UI imports.
const std = @import("std");
const foundation = @import("foundation");
pub const diagnostics = @import("diagnostics.zig");
pub const extension_packages = @import("extension_packages.zig");

pub fn isRustSource(path: []const u8) bool {
    return std.ascii.eqlIgnoreCase(std.fs.path.extension(path), ".rs");
}

pub fn isGoSource(path: []const u8) bool {
    return std.ascii.eqlIgnoreCase(std.fs.path.extension(path), ".go");
}

pub fn isSqlSource(path: []const u8) bool {
    return std.ascii.eqlIgnoreCase(std.fs.path.extension(path), ".sql");
}

/// Source styling in original UTF-8 byte coordinates.
pub const SourceHighlight = struct {
    start: usize,
    end: usize,
    kind: Kind,

    pub const Kind = enum { keyword, builtin, function, type_name, string, number, comment, parameter, member };
};

/// C-family file types shared by the editor and the language-server adapter.
pub const CFamily = enum {
    c,
    cpp,

    pub fn fromPath(path: []const u8) ?CFamily {
        const extension = std.fs.path.extension(path);
        if (std.mem.eql(u8, extension, ".C")) return .cpp;
        if (std.ascii.eqlIgnoreCase(extension, ".c")) return .c;
        for ([_][]const u8{ ".cc", ".cpp", ".cxx", ".c++", ".h", ".hh", ".hpp", ".hxx", ".h++", ".ipp", ".tpp" }) |suffix| {
            if (std.ascii.eqlIgnoreCase(extension, suffix)) return .cpp;
        }
        return null;
    }
};

/// Display-only label anchored to a source byte. Labels live with the result.
pub const InlayHint = struct {
    offset: usize,
    label: []const u8,
    padding_left: bool = false,
    padding_right: bool = false,
};

pub const Error = error{ NotFound, AccessDenied, Unavailable, OutOfMemory, Cancelled, Pending, DeadlineExceeded, InvalidRequest, Busy };
pub const Request = struct {
    cancellation: foundation.cancellation.Token,
    deadline: foundation.clock.MonotonicTime,

    pub fn check(self: Request, clock: foundation.clock.Clock) Error!void {
        try self.cancellation.check();
        if (clock.monotonic().ns >= self.deadline.ns) return error.DeadlineExceeded;
    }
};

/// File and storage services use separate instances of this byte-oriented port.
/// Reads transfer an allocation to the caller; writes copy bytes before return.
/// Pending has no side effects and may be retried with the same request.
pub const BlobStore = struct {
    context: *anyopaque,
    read: *const fn (*anyopaque, std.mem.Allocator, []const u8, Request) Error![]u8,
    write: *const fn (*anyopaque, []const u8, []const u8, Request) Error!void,
};

pub const ProcessId = enum(u64) { _ };
pub const Process = struct {
    context: *anyopaque,
    start: *const fn (*anyopaque, []const []const u8, Request) Error!ProcessId,
    poll: *const fn (*anyopaque, ProcessId, Request) Error!?u8,
    terminate: *const fn (*anyopaque, ProcessId) Error!void,
};

pub const ZigTask = enum {
    build,
    @"test",
    run,

    pub fn name(self: ZigTask) []const u8 {
        return switch (self) {
            .build => "Build",
            .@"test" => "Test",
            .run => "Run",
        };
    }
};

pub const TaskOutput = struct {
    pub const Stream = enum { stdout, stderr };
    pub const Line = struct { stream: Stream, bytes: []const u8 };
};

/// Queued callbacks borrow their context until run or discarded by their owner.
/// Adapters marshal work to the application thread. Cancellation suppresses it.
pub const Task = struct {
    context: *anyopaque,
    run: *const fn (*anyopaque) void,
    cancellation: foundation.cancellation.Token,
};
pub const Scheduler = struct {
    context: *anyopaque,
    post: *const fn (*anyopaque, Task) Error!void,
};

/// A read returns caller-owned UTF-8 bytes up to the requested limit.
/// A successful write copies the value before returning.
pub const Clipboard = struct {
    context: *anyopaque,
    read: *const fn (*anyopaque, std.mem.Allocator, usize) anyerror![]u8,
    write: *const fn (*anyopaque, []const u8) anyerror!void,
};

pub const Resource = @import("workspace").Resource;
pub const ResourceKind = enum { folder, file };
pub const ResourceError = error{ NotFound, AccessDenied, NotDirectory, NotFile, InvalidPath, Unavailable, OutOfMemory };

/// Resolves an existing readable resource. Relative input uses explicit base;
/// absolute input ignores it. Success transfers an owned physical identity.
/// No directory enumeration, file writes or workspace code execution.
pub const Resources = struct {
    context: *anyopaque,
    resolve: *const fn (*anyopaque, std.mem.Allocator, []const u8, []const u8, ResourceKind) ResourceError!Resource,
};

pub const DirectoryEntry = struct {
    name: []const u8,
    kind: enum { folder, file, blocked },
};

/// The iterator lends a name until its next read. Opening and reading are
/// rooted at the approved workspace, with symlink traversal disabled.
pub const Directory = struct {
    context: *anyopaque,
    next: *const fn (*anyopaque) anyerror!?DirectoryEntry,
    close: *const fn (*anyopaque) void,
};

pub const WorkspaceTree = struct {
    context: *anyopaque,
    open: *const fn (*anyopaque, std.mem.Allocator, []const u8, []const u8) anyerror!Directory,
    read: *const fn (*anyopaque, std.mem.Allocator, []const u8, []const u8) anyerror!FileData,
};

/// Synchronous local text persistence. Success transfers owned read buffers.
/// A null expected stamp means create-only, including Save As; never clobber.
pub const FileStamp = @import("workspace").FileStamp;
pub const FileData = struct {
    allocator: std.mem.Allocator,
    bytes: []u8,
    stamp: FileStamp,
    pub fn deinit(self: *FileData) void {
        self.allocator.free(self.bytes);
        self.* = undefined;
    }
};
pub const SafeFiles = struct {
    context: *anyopaque,
    read: *const fn (*anyopaque, std.mem.Allocator, []const u8) anyerror!FileData,
    destination: *const fn (*anyopaque, std.mem.Allocator, []const u8, []const u8) anyerror!Resource,
    save: *const fn (*anyopaque, []const u8, []const u8, ?FileStamp) anyerror!FileStamp,
};

pub const RecoveryId = struct {
    session: [16]u8,
    document: u64,
};
pub const RecoveryStage = struct {
    key: RecoveryId,
    nonce: [16]u8,
};
pub const RecoveryEntry = union(enum) {
    snapshot: RecoveryId,
    staging: RecoveryStage,
};
pub const RecoveryListing = struct {
    entries: []RecoveryEntry,
    truncated: bool,
};
/// Worker staging writes an exclusive, synced private file. Application-thread
/// publication is a same-directory rename after the final liveness check.
pub const RecoveryStore = struct {
    context: *anyopaque,
    list: *const fn (*anyopaque, std.mem.Allocator) anyerror!RecoveryListing,
    read: *const fn (*anyopaque, std.mem.Allocator, RecoveryId) anyerror!FileData,
    stage: *const fn (*anyopaque, RecoveryId, []const u8) anyerror!RecoveryStage,
    publish: *const fn (*anyopaque, RecoveryStage) anyerror!FileStamp,
    abandon: *const fn (*anyopaque, RecoveryStage) anyerror!void,
    remove: *const fn (*anyopaque, RecoveryId, FileStamp) anyerror!void,
    prune: *const fn (*anyopaque, RecoveryStage, i96) anyerror!bool,
};

pub const extension_process = @import("extension_process.zig");
