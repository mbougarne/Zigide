const std = @import("std");
const foundation = @import("foundation");
const commands = @import("commands");
const configuration = @import("../configuration.zig");

pub const Action = enum {
    inspect_settings,
    inspect_keybindings,
    edit_user,
    edit_workspace,
    edit_keybindings,

    pub fn id(self: Action) []const u8 {
        return switch (self) {
            .inspect_settings => "zigide.configuration.inspectSettings",
            .inspect_keybindings => "zigide.configuration.inspectKeybindings",
            .edit_user => "zigide.configuration.editUser",
            .edit_workspace => "zigide.configuration.editWorkspace",
            .edit_keybindings => "zigide.configuration.editKeybindings",
        };
    }

    pub fn resource(self: Action) ?configuration.Resource {
        return switch (self) {
            .inspect_settings, .inspect_keybindings => null,
            .edit_user => .user_settings,
            .edit_workspace => .workspace_settings,
            .edit_keybindings => .user_keybindings,
        };
    }
};

/// Synchronous consumers can present typed results or open an editable resource
/// through the normal editor. The command itself performs no writes.
pub const Sink = struct {
    context: *anyopaque,
    receive: *const fn (*anyopaque, Action, *const configuration.Configuration) anyerror!void,
};

/// Owns command registrations. Keep the owner and borrowed configuration and
/// sink alive at stable addresses until the registrations are disposed.
pub const Owner = struct {
    configuration: *const configuration.Configuration,
    sink: Sink,
    registrations: std.EnumArray(Action, ?commands.Registration) = .initFill(null),

    pub fn register(self: *Owner, registry: *commands.Registry) !void {
        for (self.registrations.values) |registration| if (registration != null) return error.AlreadyRegistered;
        errdefer self.dispose() catch unreachable;
        inline for (std.enums.values(Action)) |action| {
            self.registrations.set(action, try registry.register(action.id(), handler(action, self)));
        }
    }

    pub fn dispose(self: *Owner) error{CommandInUse}!void {
        for (&self.registrations.values) |*slot| {
            if (slot.*) |registration| try registration.dispose();
            slot.* = null;
        }
    }

    fn handler(comptime action: Action, self: *Owner) commands.Handler {
        const Functions = struct {
            fn enabled(raw: *anyopaque) bool {
                const owner: *Owner = @ptrCast(@alignCast(raw));
                const resource = action.resource() orelse return true;
                return owner.configuration.file(resource).path != null;
            }

            fn call(raw: *anyopaque, _: commands.Arguments, _: foundation.cancellation.Token) !void {
                const owner: *Owner = @ptrCast(@alignCast(raw));
                try owner.sink.receive(owner.sink.context, action, owner.configuration);
            }
        };
        return .{ .context = self, .enabled = Functions.enabled, .call = Functions.call };
    }
};
