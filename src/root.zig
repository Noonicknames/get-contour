const std = @import("std");

const data_points = @import("data_points.zig");
const alloc = @import("alloc.zig");
const parse = @import("parse.zig");
const triangle = @cImport({
    @cDefine("TRILIBRARY", "1");
    @cDefine("REAL", "double");
    @cInclude("triangle.h");
});

pub const GetContourError = error{
    WriteFailed,
    TimerUnsupported,
    TooManyArguments,
} || std.fs.File.OpenError || std.fs.File.WriteError || parse.ParseDataError || std.fs.Dir.MakeError || std.fs.Dir.StatError;

pub const PointsSource = union(enum) {
    stdin,
    file: []const u8,
};

pub const ContourOutput = union(enum) {
    stdout,
    file: []const u8,
};

pub const ContoursConfig = union(enum) {
    linear_count: usize,
    custom: []f64,
};

pub const GetContourConfig = struct {
    source: PointsSource = .stdin,
    output: ContourOutput = .stdout,
    contour_spec: ContoursConfig = .{ .linear_count = 10 },
};

const ContourLine = struct {
    contour_value: f64,
    points: std.ArrayList([2]f64) = std.ArrayList([2]f64){},
    pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
        self.points.deinit(allocator);
    }
};

pub fn run(config: GetContourConfig) GetContourError!void {
    var data: data_points.DataPoints = data_points.DataPoints.init();
    defer data.deinit();
    {
        var reader: *std.io.Reader = undefined;
        var buf: [8192]u8 = undefined;

        var file: ?std.fs.File = null;
        defer if (file) |file_| file_.close();
        var file_reader: std.fs.File.Reader = undefined;

        switch (config.source) {
            .stdin => {
                file = std.fs.File.stdin();
                file_reader = file.?.reader(&buf);
                reader = &file_reader.interface;
            },
            .file => |file_path| {
                file = try std.fs.cwd().openFile(file_path, .{ .mode = .read_only });
                file_reader = file.?.reader(&buf);
                reader = &file_reader.interface;
            },
        }

        try data.import_from_reader(reader);
    }

    const triangulate_data = TriangulateData.fromData(&data);

    defer {
        triangulate_data.deinit();
    }

    var contour_values: std.ArrayList(f64) = undefined;

    switch (config.contour_spec) {
        .custom => |contour_values_| {
            contour_values.capacity = contour_values_.len;
            contour_values.items = contour_values_;
        },
        .linear_count => |count| {
            var min_value = std.math.floatMax(f64);
            var max_value = std.math.floatMin(f64);

            for (data.values.items) |value| {
                min_value = @min(min_value, value);
                max_value = @max(max_value, value);
            }

            var contour_values_temp = std.ArrayList(f64){};

            const count_f64 = @as(f64, @floatFromInt(count));

            for (0..count) |i| {
                const contour_value = (@as(f64, @floatFromInt(i)) + 1.0) / (count_f64 + 2.0) * (max_value - min_value) + min_value;
                try contour_values_temp.append(alloc.allocator, contour_value);
            }

            contour_values = contour_values_temp;
        },
    }
    defer {
        switch (config.contour_spec) {
            .linear_count => contour_values.deinit(alloc.allocator),
            else => {},
        }
    }

    var contours = try getContoursFromTriangulateData(contour_values.items, &triangulate_data);

    defer {
        for (contours.items) |contour_| {
            var contour = contour_;
            contour.deinit(alloc.allocator);
        }
        contours.deinit(alloc.allocator);
    }

    {
        var writer: *std.io.Writer = undefined;
        var buf: [8192]u8 = undefined;

        var file: ?std.fs.File = null;
        defer if (file) |file_| file_.close();
        var file_writer: std.fs.File.Writer = undefined;

        switch (config.output) {
            .stdout => {
                file = std.fs.File.stdout();
                file_writer = file.?.writer(&buf);
                writer = &file_writer.interface;
            },
            .file => |file_path| {
                file = try std.fs.cwd().createFile(file_path, .{ .exclusive = false, .truncate = true });
                file_writer = file.?.writer(&buf);
                writer = &file_writer.interface;
            },
        }

        try writer.print("# | X | Y | Value |\n", .{});

        for (contours.items) |contour| {
            for (contour.points.items) |point| {
                try writer.print("{e} {e} {e}\n", .{ point[0], point[1], contour.contour_value });
            }
            try writer.print("\n\n", .{});
        }

        try writer.flush();
    }
}

fn getContoursFromTriangulateData(contour_values: []const f64, tri_data: *const TriangulateData) !std.ArrayList(ContourLine) {
    var result = std.ArrayList(ContourLine){};

    // I may want to upgrade this to an XOR linker.
    const LineEntry = struct {
        position: [2]f64,
        first_link: [2]usize,
        second_link: ?[2]usize = null,
    };
    // K = (Lower idx point, Higher idx point), V = LineEntry
    var graph = std.AutoArrayHashMap([2]usize, LineEntry).init(alloc.allocator);
    defer {
        graph.clearAndFree();
    }

    for (contour_values) |contour_value| {
        graph.clearRetainingCapacity();
        // Fill HashMap with all lines.
        for (tri_data.triangles) |triangle_| {
            const indices = [3]usize{ @intCast(triangle_[0]), @intCast(triangle_[1]), @intCast(triangle_[2]) };
            const values = [3]f64{ tri_data.values[indices[0]], tri_data.values[indices[1]], tri_data.values[indices[2]] };
            var upper_idx: usize = undefined;
            var lower_idx: usize = undefined;

            if (values[0] > values[1]) {
                upper_idx = 0;
                lower_idx = 1;
            } else {
                upper_idx = 1;
                lower_idx = 0;
            }
            if (values[2] > values[upper_idx]) {
                upper_idx = 2;
            } else if (values[2] < values[lower_idx]) {
                lower_idx = 2;
            }
            const middle_idx = (0 + 1 + 2) - upper_idx - lower_idx;

            const lower = values[lower_idx];
            const middle = values[middle_idx];
            const upper = values[upper_idx];

            if (lower < contour_value and contour_value <= upper) {
                const key1 = [2]usize{ @min(indices[lower_idx], indices[upper_idx]), @max(indices[lower_idx], indices[upper_idx]) };
                var key2: [2]usize = undefined;

                if (middle < contour_value) {
                    key2 = .{ @min(indices[middle_idx], indices[upper_idx]), @max(indices[middle_idx], indices[upper_idx]) };
                } else {
                    key2 = .{ @min(indices[lower_idx], indices[middle_idx]), @max(indices[lower_idx], indices[middle_idx]) };
                }

                {
                    const key = key1;
                    const other_key = key2;
                    const tt = (contour_value - tri_data.values[key[0]]) / (tri_data.values[key[1]] - tri_data.values[key[0]]);

                    const entry = try graph.getOrPut(key);

                    if (entry.found_existing) {
                        entry.value_ptr.second_link = other_key;
                    } else {
                        entry.value_ptr.* = .{
                            .position = .{
                                tt * tri_data.points[key[1]][0] + (1.0 - tt) * tri_data.points[key[0]][0],
                                tt * tri_data.points[key[1]][1] + (1.0 - tt) * tri_data.points[key[0]][1],
                            },
                            .first_link = other_key,
                        };
                    }
                }
                {
                    const key = key2;
                    const other_key = key1;
                    const tt = (contour_value - tri_data.values[key[0]]) / (tri_data.values[key[1]] - tri_data.values[key[0]]);
                    const entry = try graph.getOrPut(key);

                    if (entry.found_existing) {
                        entry.value_ptr.second_link = other_key;
                    } else {
                        entry.value_ptr.* = .{
                            .position = .{
                                tt * tri_data.points[key[1]][0] + (1.0 - tt) * tri_data.points[key[0]][0],
                                tt * tri_data.points[key[1]][1] + (1.0 - tt) * tri_data.points[key[0]][1],
                            },
                            .first_link = other_key,
                        };
                    }
                }
            }
        }

        // Draw contour by connecting lines.
        {
            while (graph.count() > 0) {
                // This code hinges upon:
                //     There are no self links.
                //     The first and second links are always different.
                var graph_iter = graph.iterator();
                const point = graph_iter.next() orelse unreachable; // Graph is not empty, this should be valid.

                const start_key = point.key_ptr.*;
                var previous_key = start_key;
                var current_key: [2]usize = point.value_ptr.first_link;

                // Check if circular or ends at an edge.
                const is_circular = check_edge_loop: while (true) {
                    if (std.mem.eql(usize, &current_key, &start_key)) {
                        break :check_edge_loop true;
                    }

                    // Currently this get should never fail.
                    const entry = graph.get(current_key).?;

                    if (!std.mem.eql(usize, &entry.first_link, &previous_key)) {
                        previous_key = current_key;
                        current_key = entry.first_link;
                    } else if (entry.second_link) |key| {
                        // I will assume this is different from the first key, hence different from the previous key.
                        previous_key = current_key;
                        current_key = key;
                    } else {
                        // This is an edge.
                        break :check_edge_loop false;
                    }
                };

                // We are now either at a repeat or an edge.
                // Now we are going to move the other direction.
                std.mem.swap(@TypeOf(previous_key), &previous_key, &current_key);
                var contour = ContourLine{ .contour_value = contour_value };

                try contour.points.append(alloc.allocator, graph.fetchSwapRemove(previous_key).?.value.position);

                // Retrace forwards
                while (true) {
                    if (is_circular and std.mem.eql(usize, &current_key, &start_key)) {
                        break;
                    }

                    const entry = graph.get(current_key).?;
                    if (!std.mem.eql(usize, &entry.first_link, &previous_key)) {
                        previous_key = current_key;
                        try contour.points.append(alloc.allocator, graph.fetchSwapRemove(previous_key).?.value.position);
                        current_key = entry.first_link;
                    } else if (entry.second_link) |key| {
                        // I will assume this is different from the first key, hence different from the previous key.
                        previous_key = current_key;
                        try contour.points.append(alloc.allocator, graph.fetchSwapRemove(previous_key).?.value.position);
                        current_key = key;
                    } else {
                        std.debug.assert(!is_circular);
                        // We are currently on an edge
                        break;
                    }
                }

                if (is_circular) {
                    try contour.points.append(alloc.allocator, contour.points.items[0]);
                } else {
                    try contour.points.append(alloc.allocator, graph.fetchSwapRemove(current_key).?.value.position);
                }

                try result.append(alloc.allocator, contour);
            }
        }
    }
    return result;
}

const TriangulateData = struct {
    values: []f64,
    points: [][2]f64,
    triangles: [][3]c_int,
    pub fn fromData(data: *const data_points.DataPoints) @This() {
        const triangulateio_in = triangle.struct_triangulateio{
            .pointlist = @ptrCast(data.positions.items.ptr),
            .numberofpoints = @intCast(data.positions.items.len),
            .pointattributelist = @ptrCast(data.values.items.ptr),
            .numberofpointattributes = 1,
        };

        var triangulateio_out = triangle.struct_triangulateio{};

        triangle.triangulate(
            @constCast("zQ\x00"),
            @constCast(&triangulateio_in),
            &triangulateio_out,
            null,
        );

        defer {
            triangle.trifree(@ptrCast(triangulateio_out.pointmarkerlist));
            triangle.trifree(@ptrCast(triangulateio_out.edgelist));
        }

        return .{
            .values = triangulateio_out.pointattributelist[0..@as(usize, @intCast(triangulateio_out.numberofpoints))],
            .points = @as([*c][2]f64, @ptrCast(triangulateio_out.pointlist))[0..@as(usize, @intCast(triangulateio_out.numberofpoints))],
            .triangles = @as([*c][3]c_int, @ptrCast(triangulateio_out.trianglelist))[0..@as(usize, @intCast(triangulateio_out.numberoftriangles))],
        };
    }
    pub fn deinit(self: @This()) void {
        triangle.trifree(@ptrCast(self.points));
        triangle.trifree(@ptrCast(self.triangles));
        triangle.trifree(@ptrCast(self.values));
    }
};

fn getData(source: PointsSource) (parse.ParseDataError || std.fs.File.OpenError)!data_points.DataPoints {
    var reader: *std.io.Reader = undefined;
    var buf: [8192]u8 = undefined;

    var file: ?std.fs.File = null;
    defer if (file) |file_| file_.close();
    var file_reader: std.fs.File.Reader = undefined;

    switch (source) {
        .stdin => {
            file = std.fs.File.stdin();
            file_reader = file.?.reader(&buf);
            reader = &file_reader.interface;
        },
        .file => |file_path| {
            file = try std.fs.cwd().openFile(file_path, .{ .mode = .read_only });
            file_reader = file.?.reader(&buf);
            reader = &file_reader.interface;
        },
    }

    return parse.parse_data_points(reader);
}
