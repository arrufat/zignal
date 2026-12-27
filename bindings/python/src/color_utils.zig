//! Parsing of Python color arguments (ints, tuples, color objects) into Zig colors.

const zignal = @import("zignal");

const color = @import("color.zig");
const color_factory = @import("color_factory.zig");
const color_registry = @import("color_registry.zig");
const python = @import("python.zig");
const c = python.c;

const Gray = zignal.Gray(u8);
const Rgb = zignal.Rgb(u8);
const Rgba = zignal.Rgba(u8);

fn parseFromZignalColorTypes(comptime T: type, color_obj: *c.PyObject) ?T {
    const tp = python.typeOf(color_obj);
    inline for (color_registry.color_types) |ColorType| {
        if (tp == color.typeObject(ColorType)) {
            const zig_color = color_factory.ColorBinding(ColorType).objectToZigColor(@ptrCast(@alignCast(color_obj)));
            return zignal.convertColor(T, zig_color);
        }
    }
    return null;
}

fn tryParseViaToMethod(comptime T: type, color_obj: *c.PyObject) !?T {
    const method = c.PyObject_GetAttrString(color_obj, "to");
    if (method == null) {
        python.clearError();
        return null;
    }
    defer c.Py_DecRef(method);

    const target_type_obj: *c.PyTypeObject = switch (T) {
        u8 => color.typeObject(Gray),
        Rgb => color.typeObject(Rgb),
        Rgba => color.typeObject(Rgba),
        else => unreachable,
    };

    const args = c.PyTuple_New(1) orelse return error.InvalidColor;
    defer c.Py_DecRef(args);

    // PyTuple_SetItem steals a reference, so INCREF first.
    c.Py_IncRef(@ptrCast(target_type_obj));
    if (c.PyTuple_SetItem(args, 0, @ptrCast(target_type_obj)) < 0) {
        return error.InvalidColor;
    }

    const converted = c.PyObject_CallObject(method, args) orelse return error.InvalidColor;
    defer c.Py_DecRef(converted);

    return switch (T) {
        u8 => blk: {
            const y_val = extractColorAttribute(converted, "y") orelse {
                c.PyErr_SetString(c.PyExc_TypeError, "Converted Gray color is missing 'y' attribute");
                return error.InvalidColor;
            };
            break :blk try python.validateRange(u8, y_val, 0, 255, "y");
        },
        Rgb => try extractRgbFromObject(converted),
        Rgba => try extractRgbaFromObject(converted),
        else => unreachable,
    };
}

/// Extracts an integer color component attribute from a Python object.
/// Returns null if the attribute is missing or not an integer; never sets a Python exception.
fn extractColorAttribute(obj: *c.PyObject, name: [*c]const u8) ?c_long {
    const attr = c.PyObject_GetAttrString(obj, name) orelse return null;
    defer c.Py_DecRef(attr);

    return python.parse(c_long, attr) catch null;
}

/// Extracts the `r`, `g`, `b` attributes of a Python object.
fn extractRgbFromObject(obj: *c.PyObject) !Rgb {
    const r_val = extractColorAttribute(obj, "r") orelse return error.InvalidColor;
    const g_val = extractColorAttribute(obj, "g") orelse return error.InvalidColor;
    const b_val = extractColorAttribute(obj, "b") orelse return error.InvalidColor;

    return .{
        .r = python.validateRange(u8, r_val, 0, 255, "r") catch return error.OutOfRange,
        .g = python.validateRange(u8, g_val, 0, 255, "g") catch return error.OutOfRange,
        .b = python.validateRange(u8, b_val, 0, 255, "b") catch return error.OutOfRange,
    };
}

/// Extracts the `r`, `g`, `b`, `a` attributes of a Python object.
fn extractRgbaFromObject(obj: *c.PyObject) !Rgba {
    const rgb = try extractRgbFromObject(obj);
    const a_val = extractColorAttribute(obj, "a") orelse return error.InvalidColor;
    const a = python.validateRange(u8, a_val, 0, 255, "a") catch return error.OutOfRange;
    return .{ .r = rgb.r, .g = rgb.g, .b = rgb.b, .a = a };
}

/// Parses a Python color object into `T`: `u8` (grayscale), `Rgb`, or `Rgba`.
pub fn parseColor(comptime T: type, color_obj: ?*c.PyObject) !T {
    const obj = color_obj orelse return error.InvalidColor;

    // Fast paths for the most common inputs (int and tuple) before checking all 14 color types.
    if (c.PyTuple_Check(obj) != 0) {
        const rgba = try parseColorTuple(obj);
        return switch (T) {
            u8 => rgba.to(.gray).y,
            Rgb => rgba.to(.rgb),
            Rgba => rgba,
            else => unreachable,
        };
    }

    if (c.PyLong_Check(obj) != 0) {
        const gray_value = python.parse(c_long, obj) catch return error.InvalidColor;
        if (gray_value < 0 or gray_value > 255) {
            c.PyErr_SetString(c.PyExc_ValueError, "Gray value must be in range 0-255");
            return error.InvalidColor;
        }
        const v: u8 = @intCast(gray_value);
        return switch (T) {
            u8 => v,
            Rgb => .{ .r = v, .g = v, .b = v },
            Rgba => .{ .r = v, .g = v, .b = v, .a = 255 },
            else => unreachable,
        };
    }

    if (parseFromZignalColorTypes(T, obj)) |converted| {
        return converted;
    }

    if (try tryParseViaToMethod(T, obj)) |via_to| {
        return via_to;
    }

    // Duck-typed object with r, g, b[, a] attributes; read rgb once even for Rgba fallback.
    if (extractRgbFromObject(obj)) |rgb| {
        return switch (T) {
            u8 => rgb.to(.gray).y,
            Rgb => rgb,
            Rgba => blk: {
                const a: u8 = if (extractColorAttribute(obj, "a")) |a_val|
                    python.validateRange(u8, a_val, 0, 255, "a") catch return error.OutOfRange
                else
                    255;
                python.clearError();
                break :blk .{ .r = rgb.r, .g = rgb.g, .b = rgb.b, .a = a };
            },
            else => unreachable,
        };
    } else |err| {
        if (err == error.OutOfRange) return err;
        python.clearError();
    }

    const error_msg = switch (T) {
        u8 => "Color must be an integer (0-255), a tuple of RGB values, or an object with r,g,b attributes",
        Rgb => "Color must be an integer (0-255), a tuple of (r, g, b) or (r, g, b, a), or an object with r,g,b attributes",
        Rgba => "Color must be an integer (0-255), a tuple of (r, g, b) or (r, g, b, a), or an object with r,g,b,a attributes",
        else => unreachable,
    };
    c.PyErr_SetString(c.PyExc_TypeError, error_msg);
    return error.InvalidColor;
}

/// Parses a Python tuple of 3 or 4 ints into an `Rgba` with components in 0-255.
pub fn parseColorTuple(color_obj: ?*c.PyObject) !Rgba {
    const obj = color_obj orelse return error.InvalidColor;

    const size = c.PyTuple_Size(obj);
    if (size != 3 and size != 4) {
        c.PyErr_SetString(c.PyExc_ValueError, "Color tuple must have 3 or 4 elements");
        return error.InvalidColor;
    }

    const r = python.parse(c_long, c.PyTuple_GetItem(obj, 0)) catch return error.InvalidColor;
    const g = python.parse(c_long, c.PyTuple_GetItem(obj, 1)) catch return error.InvalidColor;
    const b = python.parse(c_long, c.PyTuple_GetItem(obj, 2)) catch return error.InvalidColor;
    const a: c_long = if (size == 4)
        python.parse(c_long, c.PyTuple_GetItem(obj, 3)) catch return error.InvalidColor
    else
        255;

    if (r < 0 or r > 255 or g < 0 or g > 255 or b < 0 or b > 255 or a < 0 or a > 255) {
        c.PyErr_SetString(c.PyExc_ValueError, "Color components must be in range 0-255");
        return error.InvalidColor;
    }

    return .{
        .r = @intCast(r),
        .g = @intCast(g),
        .b = @intCast(b),
        .a = @intCast(a),
    };
}
