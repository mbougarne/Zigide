//! Query the task's own process group before reaping its leader. The leader's
//! unreaped PID keeps this group identifier from being reused by another task.
const std = @import("std");
const posix = std.posix;

const ShortInfo = extern struct {
    pid: u32,
    parent: u32,
    group: u32,
    status: u32,
    name: [16]u8,
    flags: u32,
    ids: [7]u32,
};

extern "c" fn proc_listpids(kind: u32, filter: u32, buffer: *anyopaque, size: c_int) c_int;
extern "c" fn proc_pidinfo(pid: c_int, flavor: c_int, arg: u64, buffer: *anyopaque, size: c_int) c_int;

const by_group = 2; // PROC_PGRP_ONLY
const short_info = 13; // PROC_PIDT_SHORTBSDINFO
const zombie = 5; // SZOMB

pub fn hasLiveMember(group: posix.pid_t) !bool {
    var pids: [64]posix.pid_t = undefined;
    const id: u32 = @intCast(group);
    std.c._errno().* = 0;
    const bytes = proc_listpids(by_group, id, &pids, @sizeOf(@TypeOf(pids)));
    if (bytes < 0 or (bytes == 0 and std.c._errno().* != 0)) return error.ProcessGroupInspectionFailed;
    // A full result could hide more members. Never release the group on such
    // a snapshot, even if the listed entries are in the middle of exiting.
    if (bytes == @sizeOf(@TypeOf(pids))) return true;
    for (pids[0..@divExact(@as(usize, @intCast(bytes)), @sizeOf(posix.pid_t))]) |pid| {
        var info: ShortInfo = undefined;
        const size = proc_pidinfo(pid, short_info, 0, &info, @sizeOf(ShortInfo));
        if (size == @sizeOf(ShortInfo)) {
            if (info.group == id and info.status != zombie) return true;
        } else switch (posix.errno(-1)) {
            .SRCH => continue,
            else => return error.ProcessGroupInspectionFailed,
        }
    }
    return false;
}
