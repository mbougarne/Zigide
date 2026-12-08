//! Windows process-tree supervision for the task adapter (ADR-0006).
//! Declares the kernel32 functions that Zig 0.16 does not bind.
const std = @import("std");
const windows = std.os.windows;
const HANDLE = windows.HANDLE;
const BOOL = windows.BOOL;
const DWORD = windows.DWORD;

const job_basic_accounting: c_int = 1;
const job_extended_limits: c_int = 9;
const kill_on_job_close: DWORD = 0x2000;
const wait_object_0: DWORD = 0;
const wait_timeout: DWORD = 0x102;

const BasicLimits = extern struct {
    PerProcessUserTimeLimit: windows.LARGE_INTEGER = 0,
    PerJobUserTimeLimit: windows.LARGE_INTEGER = 0,
    LimitFlags: DWORD = 0,
    MinimumWorkingSetSize: usize = 0,
    MaximumWorkingSetSize: usize = 0,
    ActiveProcessLimit: DWORD = 0,
    Affinity: usize = 0,
    PriorityClass: DWORD = 0,
    SchedulingClass: DWORD = 0,
};

const ExtendedLimits = extern struct {
    BasicLimitInformation: BasicLimits = .{},
    IoInfo: [6]u64 = @splat(0),
    ProcessMemoryLimit: usize = 0,
    JobMemoryLimit: usize = 0,
    PeakProcessMemoryUsed: usize = 0,
    PeakJobMemoryUsed: usize = 0,
};

const BasicAccounting = extern struct {
    TotalUserTime: windows.LARGE_INTEGER,
    TotalKernelTime: windows.LARGE_INTEGER,
    ThisPeriodTotalUserTime: windows.LARGE_INTEGER,
    ThisPeriodTotalKernelTime: windows.LARGE_INTEGER,
    TotalPageFaultCount: DWORD,
    TotalProcesses: DWORD,
    ActiveProcesses: DWORD,
    TotalTerminatedProcesses: DWORD,
};

extern "kernel32" fn CreateJobObjectW(attributes: ?*windows.SECURITY_ATTRIBUTES, name: ?[*:0]const u16) callconv(.winapi) ?HANDLE;
extern "kernel32" fn SetInformationJobObject(job: HANDLE, class: c_int, info: *const anyopaque, length: DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn QueryInformationJobObject(job: HANDLE, class: c_int, info: *anyopaque, length: DWORD, returned: ?*DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn AssignProcessToJobObject(job: HANDLE, process: HANDLE) callconv(.winapi) BOOL;
extern "kernel32" fn TerminateJobObject(job: HANDLE, exit_code: c_uint) callconv(.winapi) BOOL;
extern "kernel32" fn ResumeThread(thread: HANDLE) callconv(.winapi) DWORD;
extern "kernel32" fn PeekNamedPipe(pipe: HANDLE, buffer: ?*anyopaque, size: DWORD, read: ?*DWORD, available: ?*DWORD, left: ?*DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn WaitForSingleObject(handle: HANDLE, milliseconds: DWORD) callconv(.winapi) DWORD;
extern "kernel32" fn GetExitCodeProcess(process: HANDLE, code: *DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn SetNamedPipeHandleState(pipe: HANDLE, mode: ?*const DWORD, max_collection: ?*const DWORD, timeout: ?*const DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn WriteFile(file: HANDLE, buffer: [*]const u8, size: DWORD, written: ?*DWORD, overlapped: ?*anyopaque) callconv(.winapi) BOOL;

/// A Job Object that owns a task and every descendant it starts.
pub const Job = struct {
    handle: HANDLE,

    pub fn create() !Job {
        const handle = CreateJobObjectW(null, null) orelse return error.JobSetupFailed;
        errdefer windows.CloseHandle(handle);
        const limits: ExtendedLimits = .{ .BasicLimitInformation = .{ .LimitFlags = kill_on_job_close } };
        if (!SetInformationJobObject(handle, job_extended_limits, &limits, @sizeOf(ExtendedLimits)).toBool())
            return error.JobSetupFailed;
        return .{ .handle = handle };
    }

    /// Places a child that was spawned suspended in the job, then resumes it,
    /// so it cannot start a descendant outside the job.
    pub fn adopt(self: Job, child: *const std.process.Child) !void {
        if (!AssignProcessToJobObject(self.handle, child.id.?).toBool()) return error.JobSetupFailed;
        if (ResumeThread(child.thread_handle) == std.math.maxInt(DWORD)) return error.JobSetupFailed;
    }

    pub fn terminate(self: Job, exit_code: u32) !void {
        if (!TerminateJobObject(self.handle, exit_code).toBool()) return error.JobTerminateFailed;
    }

    pub fn activeProcesses(self: Job) !u32 {
        var info: BasicAccounting = undefined;
        if (!QueryInformationJobObject(self.handle, job_basic_accounting, &info, @sizeOf(BasicAccounting), null).toBool())
            return error.ProcessGroupInspectionFailed;
        return info.ActiveProcesses;
    }

    /// Closing the last handle also ends any process still in the job.
    pub fn close(self: Job) void {
        windows.CloseHandle(self.handle);
    }
};

/// Bytes ready on a pipe without blocking, or null at end of stream.
pub fn available(pipe: HANDLE) !?u32 {
    var count: DWORD = 0;
    if (PeekNamedPipe(pipe, null, 0, null, &count, null).toBool()) return count;
    return switch (windows.GetLastError()) {
        .BROKEN_PIPE => null,
        else => error.InvalidBuildPipe,
    };
}

/// Reads at most the bytes a pipe already holds, so the caller never blocks.
/// Returns null at end of stream and 0 when nothing is ready.
pub fn readReady(io: std.Io, file: std.Io.File, buffer: []u8) !?usize {
    const ready = try available(file.handle) orelse return null;
    if (ready == 0 or buffer.len == 0) return 0;
    return file.readStreaming(io, &.{buffer[0..@min(buffer.len, ready)]}) catch |err| switch (err) {
        error.EndOfStream => null,
        else => err,
    };
}

/// Makes writes to the parent's end of a child's stdin return at once with
/// whatever fits, like a POSIX non-blocking pipe.
pub fn setNoWait(pipe: HANDLE) !void {
    const byte_read_mode_nowait: DWORD = 1; // PIPE_READMODE_BYTE | PIPE_NOWAIT
    if (!SetNamedPipeHandleState(pipe, &byte_read_mode_nowait, null, null).toBool()) return error.PipeSetupFailed;
}

/// Writes what the pipe can take now; may be 0. Requires `setNoWait`.
pub fn writeReady(pipe: HANDLE, bytes: []const u8) !usize {
    var written: DWORD = 0;
    const size: DWORD = @intCast(@min(bytes.len, std.math.maxInt(DWORD)));
    if (WriteFile(pipe, bytes.ptr, size, &written, null).toBool()) return written;
    return switch (windows.GetLastError()) {
        .NO_DATA, .BROKEN_PIPE => error.BrokenPipe,
        else => error.Unexpected,
    };
}

/// The exit code of a process, or null while it is still running.
pub fn exitCode(process: HANDLE) !?u32 {
    switch (WaitForSingleObject(process, 0)) {
        wait_object_0 => {},
        wait_timeout => return null,
        else => return error.BuildChildUnavailable,
    }
    var code: DWORD = 0;
    if (!GetExitCodeProcess(process, &code).toBool()) return error.BuildChildUnavailable;
    return code;
}

comptime {
    std.debug.assert(@sizeOf(BasicLimits) == 64);
    std.debug.assert(@sizeOf(ExtendedLimits) == 144);
    std.debug.assert(@sizeOf(BasicAccounting) == 48);
}
