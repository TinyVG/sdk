const std = @import("std");
const builtin = @import("builtin");
const tvg = @import("tvg");

extern "tinyvg" fn setResultSvg(svg_ptr: [*]const u8, svg_len: usize) void;
extern "tinyvg" fn getSourceTvg(tvg_ptr: [*]u8, tvg_len: usize) void;

extern "platform" fn platformPanic(ptr: [*]const u8, len: usize) void;
extern "platform" fn platformLogWrite(ptr: [*]const u8, len: usize) void;
extern "platform" fn platformLogFlush() void;

fn convertToSvgSafe(tvg_len: usize) !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();

    const allocator = arena.allocator();

    const src_buffer = try allocator.alloc(u8, tvg_len);
    defer allocator.free(src_buffer);

    getSourceTvg(src_buffer.ptr, tvg_len);

    var destination: std.Io.Writer.Allocating = .init(allocator);
    defer destination.deinit();

    tvg.svg.renderBinary(allocator, src_buffer[0..tvg_len], &destination.writer) catch |err| return switch (err) {
        error.WriteFailed => error.OutOfMemory, // Allocating only fails to allocate
        error.ReadFailed => unreachable, // src_buffer is read from memory
        else => |e| e,
    };

    const svg = destination.written();
    setResultSvg(svg.ptr, svg.len);
}

export fn convertToSvg(tvg_len: usize) u32 {
    convertToSvgSafe(tvg_len) catch |err| {
        return switch (err) {
            error.OutOfMemory => 1,
            error.EndOfStream => 2,
            error.InvalidData => 3,
            error.UnsupportedVersion => 4,
            error.UnsupportedColorFormat => 5,
        };
    };
    return 0;
}

fn drainLog(w: *std.Io.Writer, data: []const []const u8, splat: usize) std.Io.Writer.Error!usize {
    platformLogWrite(w.buffer.ptr, w.end);
    w.end = 0;
    var written: usize = 0;
    for (data[0 .. data.len - 1]) |bytes| {
        platformLogWrite(bytes.ptr, bytes.len);
        written += bytes.len;
    }
    const pattern = data[data.len - 1];
    for (0..splat) |_| {
        platformLogWrite(pattern.ptr, pattern.len);
        written += pattern.len;
    }
    return written;
}

/// Overwrite default log handler
pub fn log(
    comptime message_level: std.log.Level,
    comptime scope: @EnumLiteral(),
    comptime format: []const u8,
    args: anytype,
) void {
    if (builtin.mode != .ReleaseSmall) {
        const level_txt = switch (message_level) {
            .err => "error",
            .warn => "warning",
            .info => "info",
            .debug => "debug",
        };
        const prefix2 = if (scope == .default) ": " else "(" ++ @tagName(scope) ++ "): ";

        var buffer: [256]u8 = undefined;
        var writer: std.Io.Writer = .{ .vtable = &.{ .drain = drainLog }, .buffer = &buffer };
        writer.print(level_txt ++ prefix2 ++ format ++ "\n", args) catch return;
        writer.flush() catch return;

        platformLogFlush();
    }
}

/// Overwrite default panic handler
pub fn panic(msg: []const u8, _: ?*std.builtin.StackTrace, _: ?usize) noreturn {
    // std.log.crit("panic: {s}", .{msg});
    platformPanic(msg.ptr, msg.len);
    unreachable;
}
