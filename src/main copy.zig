const std = @import("std");
const get_contour = @import("get_contour");

pub fn main() !void {
    var args = std.process.args();

    // This is just the executable name.
    _ = args.next();

    var data: get_contour.DataPoints = undefined;
    var timer = try std.time.Timer.start();

    {
        const file_name = args.next() orelse {
            return error.InsufficientArguments;
        };
        var file = try std.fs.cwd().openFile(file_name, .{ .mode = .read_only });
        var file_buffer: [8192]u8 = undefined;
        var file_reader = file.reader(&file_buffer);
        defer {
            file.close();
        }
        data = try get_contour.parse.parse_data_points(&file_reader.interface);
    }
    defer {
        data.deinit();
    }
    std.debug.print("Parse Bench: {e}ns\n", .{@as(f64, @floatFromInt(timer.read()))});

    const triangulateio_in = get_contour.triangle.struct_triangulateio{
        .pointlist = @ptrCast(data.positions.items.ptr),
        .numberofpoints = @intCast(data.positions.items.len),
        .pointattributelist = @ptrCast(data.values.items.ptr),
        .numberofpointattributes = 1,
    };

    var triangulateio_out = get_contour.triangle.struct_triangulateio{};

    timer.reset();
    get_contour.triangle.triangulate(
        @constCast("zQ\x00"),
        @constCast(&triangulateio_in),
        &triangulateio_out,
        null,
    );

    defer {
        get_contour.triangle.trifree(@ptrCast(triangulateio_out.pointmarkerlist));
        get_contour.triangle.trifree(@ptrCast(triangulateio_out.pointattributelist));
        get_contour.triangle.trifree(@ptrCast(triangulateio_out.pointlist));
        get_contour.triangle.trifree(@ptrCast(triangulateio_out.edgelist));
        get_contour.triangle.trifree(@ptrCast(triangulateio_out.trianglelist));
    }

    std.debug.print("Triangulate Bench: {e}ns\n", .{@as(f64, @floatFromInt(timer.read()))});

    // These are indexes to the points.
    const triangles = @as([*c]const [3]c_int, @ptrCast(triangulateio_out.trianglelist))[0..@as(usize, @intCast(triangulateio_out.numberoftriangles))];

    var max_value = std.math.floatMin(f64);
    var min_value = std.math.floatMax(f64);

    for (data.values.items) |value| {
        max_value = @max(max_value, value);
        min_value = @min(min_value, value);
    }

    const LineEntry = struct {
        position: [2]f64,
        links: [2]?[2]usize = .{ null, null },
    };

    // K = Edge Index, V =
    var graph = std.array_hash_map.ArrayHashMapWithAllocator([2]usize, LineEntry, std.array_hash_map.AutoContext([2]usize), false).init(get_contour.alloc.allocator);
    defer {
        graph.clearAndFree();
    }

    const Contour = struct {
        contour_height: f64,
        lines: std.array_list.Managed([2]f64),
    };

    const contours = std.array_list.Managed(Contour).init(get_contour.alloc.allocator);
    const CONTOURS = 10;

    var file = try std.fs.cwd().createFile("debug.dat", .{
        .truncate = false,
        .exclusive = false,
        .read = false,
    });
    var file_buffer: [8192]u8 = undefined;
    var file_writer = file.writer(&file_buffer);
    var writer = &file_writer.interface;
    try writer.writeAll("# Test Data\n");
    defer {
        file.close();
    }

    timer.reset();
    for (1..CONTOURS) |i| {
        graph.clearRetainingCapacity();
        const t = @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(CONTOURS));
        const contour_value = t * max_value + (1.0 - t) * min_value;
        // Search edges
        for (triangles) |triangle| {
            const indices = [3]usize{ @intCast(triangle[0]), @intCast(triangle[1]), @intCast(triangle[2]) };
            const values = [3]f64{ data.values.items[indices[0]], data.values.items[indices[1]], data.values.items[indices[2]] };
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
                const key1 = [2]usize{ indices[lower_idx], indices[upper_idx] };
                var key2: [2]usize = undefined;

                if (middle < contour_value) {
                    key2 = .{ indices[middle_idx], indices[upper_idx] };
                } else {
                    key2 = .{ indices[lower_idx], indices[middle_idx] };
                }

                {
                    const key = key1;
                    const other_key = key2;
                    const tt = (contour_value - data.values.items[key[0]]) / (data.values.items[key[1]] - data.values.items[key[0]]);

                    const entry = try graph.getOrPut(key);

                    if (entry.found_existing) {
                        entry.value_ptr.links[1] = other_key;
                    } else {
                        entry.value_ptr.* = .{
                            .position = .{
                                tt * data.positions.items[key[1]][0] + (1.0 - tt) * data.positions.items[key[0]][0],
                                tt * data.positions.items[key[1]][1] + (1.0 - tt) * data.positions.items[key[0]][1],
                            },
                            .links = .{ other_key, null },
                        };
                    }
                }
                {
                    const key = key2;
                    const other_key = key1;
                    const tt = (contour_value - data.values.items[key[0]]) / (data.values.items[key[1]] - data.values.items[key[0]]);
                    const entry = try graph.getOrPut(key);

                    if (entry.found_existing) {
                        entry.value_ptr.links[1] = other_key;
                    } else {
                        entry.value_ptr.* = .{
                            .position = .{
                                tt * data.positions.items[key[1]][0] + (1.0 - tt) * data.positions.items[key[0]][0],
                                tt * data.positions.items[key[1]][1] + (1.0 - tt) * data.positions.items[key[0]][1],
                            },
                            .links = .{ other_key, null },
                        };
                    }
                }
            }
        }

        {
            var iter = graph.iterator();

            while (iter.next()) |entry| {
                if (entry.value_ptr.links[0]) |link| {
                    if (graph.getEntry(link)) |connected| {
                        try writer.print("{e} {e}\n{e} {e}\n\n", .{
                            entry.value_ptr.position[0],
                            entry.value_ptr.position[1],
                            connected.value_ptr.position[0],
                            connected.value_ptr.position[1],
                        });
                    }
                }

                if (entry.value_ptr.links[1]) |link| {
                    if (graph.getEntry(link)) |connected| {
                        try writer.print("{e} {e}\n{e} {e}\n\n", .{
                            entry.value_ptr.position[0],
                            entry.value_ptr.position[1],
                            connected.value_ptr.position[0],
                            connected.value_ptr.position[1],
                        });
                    }
                }
            }

            try writer.flush();
        }
    }

    std.debug.print("Contour Bench: {e}ns\n", .{@as(f64, @floatFromInt(timer.read()))});

    _ = contours;
}
