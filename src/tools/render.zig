const std = @import("std");
const tvg = @import("tvg");
const args = @import("args");

fn printUsage(stream: *std.Io.Writer) !void {
    try stream.writeAll(
        \\tvg-render [-o <file.tga>] [-g <geometry>] [-a] [-s <scale>] <input>
        \\
        \\Renders a TinyVG vector graphic into a TGA file.
        \\
        \\Options:
        \\  -h, --help             Prints this text.
        \\  -o, --output <file>    The TGA file that should be written. Default is <input> with .tga extension.
        \\  -g, --geometry <geom>  Specifies the output geometry of the image. Has the format <width>x<height>.
        \\      --width <width>    Specifies the output width to be <width>. Height will be derived via aspect ratio.
        \\      --height <height>  Specifies the output height to be <height>. Width will be derived via aspect ratio.
        \\      --bounded <geom>   Output's maximum size within the given <width>x<height> that maintains the aspect ratio.
        \\  -s, --super-sampling   Sets the super-sampling size for the image. Use 1 for no super sampling and 16 for very high quality.
        \\  -a, --anti-alias       Sets the super-sampling size to 4. This is usually decent enough for most images.
        \\
    );
}

const CliOptions = struct {
    help: bool = false,

    output: ?[]const u8 = null,

    geometry: ?Geometry = null,
    width: ?u32 = null,
    height: ?u32 = null,
    bounded: ?Geometry = null,

    max_width: ?u32 = null,
    max_height: ?u32 = null,

    @"anti-alias": bool = false,
    @"super-sampling": ?u32 = null,

    pub const shorthands = .{
        .o = "output",
        .g = "geometry",
        .h = "help",
        .a = "anti-alias",
        .s = "super-sampling",
    };
};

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

    var cnt: usize = 0;
    if (cli.options.width != null) cnt += 1;
    if (cli.options.height != null) cnt += 1;
    if (cli.options.geometry != null) cnt += 1;
    if (cli.options.bounded != null) cnt += 1;
    if (cnt > 1) {
        try stderr.writeAll("--width, --height, --geometry and --bounded are mutually exclusive!\n");
        try printUsage(stderr);
        return 1;
    }

    const read_stdin = std.mem.eql(u8, cli.positionals[0], "-");
    const write_stdout = if (cli.options.output) |o|
        std.mem.eql(u8, o, "-")
    else
        false;

    if (read_stdin and cli.options.output == null) {
        try stderr.writeAll("Requires --output file name set when reading from stdin!\n");
        try printUsage(stderr);
        return 1;
    }

    const source_file = if (read_stdin)
        std.Io.File.stdin()
    else
        try std.Io.Dir.cwd().openFile(io, cli.positionals[0], .{});
    defer if (!read_stdin)
        source_file.close(io);

    var super_scale: u32 = 1;

    if (cli.options.@"anti-alias") {
        super_scale = 4;
    }
    if (cli.options.@"super-sampling") |scaling| {
        if (scaling == 0 or scaling > 32) {
            try stderr.writeAll("Superscaling is only allowed for scales between 1 and 32.\n");
            return 1;
        }
        super_scale = scaling;
    }

    // TODO: Render here
    var source_buffer: [4096]u8 = undefined;
    var source_reader = source_file.readerStreaming(io, &source_buffer);

    var image = try tvg.rendering.renderStream(
        allocator,
        allocator,
        if (cli.options.width) |width|
            tvg.rendering.SizeHint{ .width = width }
        else if (cli.options.height) |height|
            tvg.rendering.SizeHint{ .height = height }
        else if (cli.options.geometry) |geom|
            tvg.rendering.SizeHint{ .size = tvg.rendering.Size{ .width = geom.width, .height = geom.height } }
        else if (cli.options.bounded) |b|
            tvg.rendering.SizeHint{ .bounded = .{ .width = b.width, .height = b.height } }
        else
            .inherit,
        @fromBackingInt(@intCast(super_scale)),
        &source_reader.interface,
    );
    defer image.deinit(allocator);

    for (image.pixels) |*c| {
        std.mem.swap(u8, &c.r, &c.b);
    }

    {
        const width = std.math.cast(u16, image.width) orelse return 1;
        const height = std.math.cast(u16, image.height) orelse return 1;

        const dest_file = if (write_stdout)
            std.Io.File.stdout()
        else blk: {
            const out_name = cli.options.output orelse try std.mem.concat(allocator, u8, &[_][]const u8{
                cli.positionals[0][0..(cli.positionals[0].len - std.fs.path.extension(cli.positionals[0]).len)],
                ".tga",
            });

            break :blk try std.Io.Dir.cwd().createFile(io, out_name, .{});
        };
        defer if (!write_stdout)
            dest_file.close(io);

        var dest_buffer: [4096]u8 = undefined;
        var dest_writer = dest_file.writerStreaming(io, &dest_buffer);
        try dumpTga(&dest_writer.interface, width, height, image.pixels);
    }

    return 0;
}

fn dumpTga(writer: *std.Io.Writer, width: u16, height: u16, pixels: []const tvg.rendering.Color8) !void {
    std.debug.assert(pixels.len == @as(u32, width) * height);

    const image_id = "Hello, TGA!";

    try writer.writeInt(u8, @as(u8, @intCast(image_id.len)), .little);
    try writer.writeInt(u8, 0, .little); // color map type = no color map
    try writer.writeInt(u8, 2, .little); // image type = uncompressed true-color image
    // color map spec
    try writer.writeInt(u16, 0, .little); // first index
    try writer.writeInt(u16, 0, .little); // length
    try writer.writeInt(u8, 0, .little); // number of bits per pixel
    // image spec
    try writer.writeInt(u16, 0, .little); // x origin
    try writer.writeInt(u16, 0, .little); // y origin
    try writer.writeInt(u16, width, .little); // width
    try writer.writeInt(u16, height, .little); // height
    try writer.writeInt(u8, 32, .little); // bits per pixel
    try writer.writeInt(u8, 8 | 0x20, .little); // 0…3 => alpha channel depth = 8, 4…7 => direction=top left

    try writer.writeAll(image_id);
    try writer.writeAll(""); // color map data \o/
    try writer.writeAll(std.mem.sliceAsBytes(pixels));

    try writer.flush();
}

const Geometry = struct {
    const Self = @This();

    width: u32,
    height: u32,

    pub fn parse(str: []const u8) !Self {
        if (std.mem.indexOfScalar(u8, str, 'x')) |index| {
            return Geometry{
                .width = try std.fmt.parseInt(u32, str[0..index], 10),
                .height = try std.fmt.parseInt(u32, str[index + 1 ..], 10),
            };
        } else {
            const v = try std.fmt.parseInt(u32, str, 10);
            return Geometry{
                .width = v,
                .height = v,
            };
        }
    }
};
