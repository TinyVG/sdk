const std = @import("std");
const tvg = @import("tvg");
const args = @import("args");

fn printUsage(stream: *std.Io.Writer) !void {
    try stream.writeAll(
        \\tvg-text [-I <fmt>] [-O <fmt>] [-o <output>] <input>
        \\
        \\Converts TinyVG related files between different formats. Only supports a single input and output file.
        \\
        \\Options:
        \\  <input>                     defines the input file, performs auto detection of the format if -I is not specified. Use - for stdin.
        \\  -h, --help                  prints this text.
        \\  -I, --input-format  <fmt>   sets the format of the input file.
        \\  -O, --output-format <fmt>   sets the format of the output file.
        \\  -o, --output <file>         sets the output file, or use - for stdout. performs auto detection of the format if -O is not specified.
        \\
        \\Support formats:
        \\  tvg  - Tiny vector graphics, binary representation.
        \\  tvgt - Tiny vector graphics, text representation.
        \\  svg  - Scalable vector graphics. Only usable for output, use svg2tvgt to convert to tvg text format.
        \\
    );
}

const CliOptions = struct {
    help: bool = false,

    @"input-format": ?Format = null,
    @"output-format": ?Format = null,

    output: ?[]const u8 = null,

    pub const shorthands = .{
        .o = "output",
        .h = "help",
        .I = "input-format",
        .O = "output-format",
    };
};

const Format = enum {
    tvg,
    tvgt,
    svg,
};

fn detectFormat(ext: []const u8) ?Format {
    return if (std.mem.eql(u8, ext, ".tvg"))
        Format.tvg
    else if (std.mem.eql(u8, ext, ".tvgt"))
        Format.tvgt
    else if (std.mem.eql(u8, ext, ".svg"))
        Format.svg
    else
        null;
}

pub fn main(init: std.process.Init) !u8 {
    const io = init.io;
    const allocator = init.arena.allocator();

    const cli = args.parseForCurrentProcess(CliOptions, init, .print) catch return 1;
    defer cli.deinit();

    var stdout_buffer: [1024]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writerStreaming(io, &stdout_buffer);
    const stdout = &stdout_writer.interface;
    defer stdout.flush() catch {};

    var stderr_buffer: [1024]u8 = undefined;
    var stderr_writer = std.Io.File.stderr().writerStreaming(io, &stderr_buffer);
    const stderr = &stderr_writer.interface;
    defer stderr.flush() catch {};

    if (cli.options.help) {
        try printUsage(stdout);
        return 0;
    }

    if (cli.positionals.len != 1) {
        try stderr.writeAll("Expected exactly one positional argument!\n");
        try printUsage(stderr);
        return 1;
    }

    const input_file = cli.positionals[0];
    const input_ext = std.fs.path.extension(input_file);
    const input_format = cli.options.@"input-format" orelse
        detectFormat(input_ext) orelse {
        try stderr.print("Could not auto-detect the input format for extension {s}\n", .{input_ext});
        return 1;
    };

    const output_file = cli.options.output orelse blk: {
        if (cli.options.@"output-format" == null) {
            try stderr.print("Could not auto-detect the input format for extension {s}\n", .{input_ext});
            return 1;
        }
        const dest_ext: []const u8 = switch (cli.options.@"output-format".?) {
            .svg => ".svg",
            .tvg => ".tvg",
            .tvgt => ".tvgt",
        };
        break :blk try std.mem.join(allocator, "", &[_][]const u8{
            input_file[0 .. input_file.len - input_ext.len],
            dest_ext,
        });
    };
    const output_ext = std.fs.path.extension(output_file);
    const output_format = cli.options.@"output-format" orelse
        detectFormat(output_ext) orelse {
        try stderr.print("Could not auto-detect the output format for extension {s}\n", .{output_ext});
        return 1;
    };

    var intermediary_tvg: std.Io.Writer.Allocating = .init(allocator);
    defer intermediary_tvg.deinit();

    switch (input_format) {
        .tvg => {
            try intermediary_tvg.writer.writeAll(try readInput(io, allocator, input_file, 1 << 24));
        },

        .tvgt => {
            const text = try readInput(io, allocator, input_file, 1 << 25);
            defer allocator.free(text);

            try tvg.text.parse(allocator, text, &intermediary_tvg.writer);
        },

        .svg => {
            try stderr.print("This tool cannot convert from SVG files. Use svg2tvg to convert the SVG to TVG textual representation.\n", .{});
            return 1;
        },
    }

    // Conversion process:
    //
    // Read the input file and directly convert it to TVG (binary).
    // After that, write the output file via the TVG decoder.

    // std.log.err("input:  {s} {s}", .{ input_file, @tagName(input_format) });
    // std.log.err("output: {s} {s}", .{ output_file, @tagName(output_format) });

    {
        // Parse file header before creating the output file
        var stream: std.Io.Reader = .fixed(intermediary_tvg.written());
        var parser = try tvg.parse(allocator, &stream);
        defer parser.deinit();

        // Open/create the output file after the TVG header was valid
        const write_stdout = std.mem.eql(u8, output_file, "-");
        const output = if (write_stdout)
            std.Io.File.stdout()
        else
            try std.Io.Dir.cwd().createFile(io, output_file, .{});
        defer if (!write_stdout)
            output.close(io);

        var output_buffer: [4096]u8 = undefined;
        var output_writer = output.writerStreaming(io, &output_buffer);
        const writer = &output_writer.interface;

        switch (output_format) {
            .tvg => {
                try writer.writeAll(intermediary_tvg.written());
            },
            .tvgt => {
                try tvg.text.renderStream(&parser, writer);
            },
            .svg => {
                try tvg.svg.renderStream(allocator, &parser, writer);
            },
        }
        try writer.flush();
    }
    return 0;
}

/// Reads all of the file at `path`, or stdin if it's `-`.
fn readInput(io: std.Io, allocator: std.mem.Allocator, path: []const u8, max_size: usize) ![]u8 {
    if (std.mem.eql(u8, path, "-")) {
        var buffer: [4096]u8 = undefined;
        var reader = std.Io.File.stdin().readerStreaming(io, &buffer);
        return try reader.interface.allocRemaining(allocator, .limited(max_size));
    }
    return try std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(max_size));
}
