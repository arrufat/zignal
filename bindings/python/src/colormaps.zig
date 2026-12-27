//! Python Colormap type: factory methods, properties, and stub metadata.

const std = @import("std");

const python = @import("python.zig");
const c = python.c;
const stub_metadata = @import("stub_metadata.zig");
const zignal = @import("zignal");

// ============================================================================
// Colormap Type Enum
// ============================================================================

const ColormapVariant = enum(u8) {
    jet,
    heat,
    turbo,
    viridis,
    inferno,
};

// ============================================================================
// Colormap Object
// ============================================================================

pub const ColormapObject = extern struct {
    ob_base: c.PyObject,
    map_type: ColormapVariant,
    min: f64,
    max: f64,
    has_min: bool,
    has_max: bool,
};

// ============================================================================
// Colormap Implementation
// ============================================================================

// Using genericDealloc since there's no heap allocation to clean up
const colormap_dealloc = python.genericDealloc(ColormapObject, null);

fn colormap_new(type_obj: ?*c.PyTypeObject, args: ?*c.PyObject, kwds: ?*c.PyObject) callconv(.c) ?*c.PyObject {
    _ = args;
    _ = kwds;

    const self: ?*ColormapObject = @ptrCast(c.PyType_GenericAlloc(type_obj, 0));
    if (self) |obj| {
        // Initialize with defaults (no range set)
        obj.map_type = .jet;
        obj.min = 0.0;
        obj.max = 0.0;
        obj.has_min = false;
        obj.has_max = false;
    }
    return @ptrCast(self);
}

fn colormap_init(self_obj: ?*c.PyObject, args: ?*c.PyObject, kwds: ?*c.PyObject) callconv(.c) c_int {
    _ = self_obj;
    _ = args;
    _ = kwds;
    // This should not be called directly - factory methods handle initialization
    python.setTypeError("Colormap factory methods", null);
    return -1;
}

fn colormap_repr(self_obj: ?*c.PyObject) callconv(.c) ?*c.PyObject {
    const self = python.safeCast(ColormapObject, self_obj);
    var buf: [256]u8 = undefined;

    const type_name = @tagName(self.map_type);

    var min_str: [32]u8 = undefined;
    var max_str: [32]u8 = undefined;

    const min_part = if (self.has_min) std.mem.print(&min_str, "{d}", .{self.min}) catch "..." else "None";
    const max_part = if (self.has_max) std.mem.print(&max_str, "{d}", .{self.max}) catch "..." else "None";

    const str = std.mem.printSentinel(
        &buf,
        "Colormap.{s}(min={s}, max={s})",
        .{ type_name, min_part, max_part },
        0,
    ) catch return null;

    return python.create(str);
}

// ============================================================================
// Internal Factory Helper
// ============================================================================

fn parseOptionalFloat(obj: ?*c.PyObject) !?f64 {
    const o = obj orelse return null;
    if (o == c.Py_None()) return null;
    const val = c.PyFloat_AsDouble(o);
    if (val == -1.0 and c.PyErr_Occurred() != null) return error.InvalidFloat;
    return val;
}

fn colormapFactory(comptime variant: ColormapVariant) fn (?*c.PyObject, ?*c.PyObject, ?*c.PyObject) callconv(.c) ?*c.PyObject {
    return struct {
        fn create(_: ?*c.PyObject, args: ?*c.PyObject, kwds: ?*c.PyObject) callconv(.c) ?*c.PyObject {
            const Params = struct {
                min: ?*c.PyObject = null,
                max: ?*c.PyObject = null,
            };
            var params: Params = undefined;
            python.parseArgs(Params, args, kwds, &params) catch return null;

            const min_val = parseOptionalFloat(params.min) catch return null;
            const max_val = parseOptionalFloat(params.max) catch return null;

            const self: ?*ColormapObject = @ptrCast(c.PyType_GenericAlloc(&ColormapType, 0));
            if (self) |obj| {
                obj.map_type = variant;
                obj.has_min = min_val != null;
                obj.min = min_val orelse 0.0;
                obj.has_max = max_val != null;
                obj.max = max_val orelse 0.0;
            }
            return @ptrCast(self);
        }
    }.create;
}

fn hasMin(self: *ColormapObject) bool {
    return self.has_min;
}

fn hasMax(self: *ColormapObject) bool {
    return self.has_max;
}

// ============================================================================
// Property Getters
// ============================================================================
fn get_type(self_obj: ?*c.PyObject, closure: ?*anyopaque) callconv(.c) ?*c.PyObject {
    _ = closure;
    const self = python.safeCast(ColormapObject, self_obj);
    return python.create(@tagName(self.map_type));
}

// ============================================================================
// Type Definition
// ============================================================================

pub const colormap_doc =
    \\Colormap configuration for visualization.
    \\
    \\Use the static factory methods to create colormap configurations:
    \\- `Colormap.jet(min=None, max=None)` - Classic rainbow (blue->cyan->yellow->red)
    \\- `Colormap.heat(min=None, max=None)` - Heat map (black->red->yellow->white)
    \\- `Colormap.turbo(min=None, max=None)` - Improved smooth rainbow
    \\- `Colormap.viridis(min=None, max=None)` - Perceptually uniform (purple->green->yellow)
    \\- `Colormap.inferno(min=None, max=None)` - Perceptually uniform (black->purple->orange->yellow)
    \\
    \\If `min` or `max` are not provided, they will be automatically calculated from the image content.
    \\
    \\## Examples
    \\```python
    \\from zignal import Image, Colormap
    \\
    \\img = Image.load("depth_map.png")
    \\
    \\# Use auto-scaling
    \\vis = img.apply_colormap(Colormap.turbo())
    \\
    \\# Use fixed range
    \\heatmap = img.apply_colormap(Colormap.heat(min=0.0, max=100.0))
    \\```
;

var colormap_methods = python.toPyMethodDefArray(&colormap_methods_metadata);

var colormap_getset = python.toPyGetSetDefArray(&colormap_properties_metadata);

pub var ColormapType = python.buildTypeObject(.{
    .name = "zignal.Colormap",
    .basicsize = @sizeOf(ColormapObject),
    .doc = colormap_doc,
    .methods = &colormap_methods,
    .getset = &colormap_getset,
    .new = colormap_new,
    .init = colormap_init,
    .dealloc = colormap_dealloc,
    .repr = colormap_repr,
});

// ============================================================================
// Metadata for stub generation
// ============================================================================

pub const colormap_properties_metadata = [_]python.PropertyWithMetadata{
    .{
        .name = "type",
        .get = get_type,
        .set = null,
        .doc = "Type of colormap",
        .type = "Literal['jet', 'heat', 'turbo', 'viridis', 'inferno']",
    },
    .{
        .name = "min",
        .get = @ptrCast(@alignCast(python.getterOptionalFieldWhere(ColormapObject, "min", hasMin))),
        .set = null,
        .doc = "Minimum value for scaling (or None for auto)",
        .type = "float | None",
    },
    .{
        .name = "max",
        .get = @ptrCast(@alignCast(python.getterOptionalFieldWhere(ColormapObject, "max", hasMax))),
        .set = null,
        .doc = "Maximum value for scaling (or None for auto)",
        .type = "float | None",
    },
};

pub const colormap_methods_metadata = [_]python.MethodWithMetadata{
    .{
        .name = "jet",
        .meth = @ptrCast(&colormapFactory(.jet)),
        .flags = c.METH_VARARGS | c.METH_KEYWORDS | c.METH_STATIC,
        .params = "min: float | None = None, max: float | None = None",
        .returns = "Colormap",
        .doc = "Create jet colormap configuration.",
    },
    .{
        .name = "heat",
        .meth = @ptrCast(&colormapFactory(.heat)),
        .flags = c.METH_VARARGS | c.METH_KEYWORDS | c.METH_STATIC,
        .params = "min: float | None = None, max: float | None = None",
        .returns = "Colormap",
        .doc = "Create heat colormap configuration.",
    },
    .{
        .name = "turbo",
        .meth = @ptrCast(&colormapFactory(.turbo)),
        .flags = c.METH_VARARGS | c.METH_KEYWORDS | c.METH_STATIC,
        .params = "min: float | None = None, max: float | None = None",
        .returns = "Colormap",
        .doc = "Create turbo colormap configuration.",
    },
    .{
        .name = "viridis",
        .meth = @ptrCast(&colormapFactory(.viridis)),
        .flags = c.METH_VARARGS | c.METH_KEYWORDS | c.METH_STATIC,
        .params = "min: float | None = None, max: float | None = None",
        .returns = "Colormap",
        .doc = "Create viridis colormap configuration.",
    },
    .{
        .name = "inferno",
        .meth = @ptrCast(&colormapFactory(.inferno)),
        .flags = c.METH_VARARGS | c.METH_KEYWORDS | c.METH_STATIC,
        .params = "min: float | None = None, max: float | None = None",
        .returns = "Colormap",
        .doc = "Create inferno colormap configuration.",
    },
};

pub const colormap_special_methods_metadata = [_]stub_metadata.MethodInfo{
    .{
        .name = "__repr__",
        .params = "self",
        .returns = "str",
        .doc = null,
    },
};

// ============================================================================
// Helper to convert Python ColormapObject to Zig Colormap union
// ============================================================================

pub fn toZigColormap(obj: *ColormapObject) zignal.image.Colormap {
    const range = zignal.image.Colormap.Range{
        .min = if (obj.has_min) obj.min else null,
        .max = if (obj.has_max) obj.max else null,
    };

    return switch (obj.map_type) {
        inline else => |tag| @unionInit(zignal.image.Colormap, @tagName(tag), range),
    };
}
