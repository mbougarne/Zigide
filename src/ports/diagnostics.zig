//! Borrowed reports delivered on the application thread.
pub const Severity = enum { err, warning, information, hint };
pub const Span = struct { start: usize, end: usize };
pub const Entry = struct {
    severity: Severity,
    message: []const u8,
    code: []const u8 = "",
    source: []const u8 = "",
    span: ?Span = null,
    line: ?usize = null,
    column: ?usize = null,
};

pub const Report = struct {
    document: u64,
    path: []const u8,
    version: ?u64,
    entries: []const Entry,
    limited: bool = false,
};

pub const Event = union(enum) { replace: Report, close: u64, reset };
pub const Sink = struct {
    context: *anyopaque,
    receive: *const fn (*anyopaque, Event) void,
};
