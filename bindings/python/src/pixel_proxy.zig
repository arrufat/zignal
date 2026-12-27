//! Rgb and Rgba pixel proxy types: color-like views of a single Image pixel.

const zignal = @import("zignal");

const color = @import("color.zig");
const color_registry = @import("color_registry.zig");
const color_utils = @import("color_utils.zig");
const enum_utils = @import("enum_utils.zig");
const ImageObject = @import("image.zig").ImageObject;
const PyImage = @import("PyImage.zig");
const python = @import("python.zig");
const c = python.c;

const Rgb = zignal.Rgb(u8);
const Rgba = zignal.Rgba(u8);

const PixelProxyObject = extern struct {
    ob_base: c.PyObject,
    parent: ?*c.PyObject,
    row: c.Py_ssize_t,
    col: c.Py_ssize_t,
};

fn unwrapParentImage(self_obj: ?*c.PyObject) ?*PyImage {
    const proxy: *PixelProxyObject = @ptrCast(@alignCast(self_obj.?));
    const parent_obj = proxy.parent orelse {
        c.PyErr_SetString(c.PyExc_RuntimeError, "Invalid pixel proxy");
        return null;
    };
    const parent: *ImageObject = @ptrCast(@alignCast(parent_obj));
    return parent.py_image orelse {
        c.PyErr_SetString(c.PyExc_RuntimeError, "Invalid pixel proxy");
        return null;
    };
}

fn PixelProxyBinding(comptime ColorType: type) type {
    const fields = zignal.meta.structFields(ColorType);

    return struct {
        const Self = @This();

        fn wrapColor(rgba: Rgba) ?*c.PyObject {
            return if (ColorType == Rgb)
                color.createColorPyObject(Rgb{ .r = rgba.r, .g = rgba.g, .b = rgba.b })
            else
                color.createColorPyObject(rgba);
        }

        fn delegateToColorMethod(self_obj: ?*c.PyObject, method_name: [*c]const u8, args: ?*c.PyObject) ?*c.PyObject {
            const color_raw = itemMethodImpl(self_obj) orelse return null;
            defer c.Py_DecRef(color_raw);
            return python.callMethod(color_raw, method_name, args);
        }

        fn repr(self_obj: ?*c.PyObject) callconv(.c) ?*c.PyObject {
            return delegateToColorMethod(self_obj, "__repr__", null);
        }

        fn dealloc(self_obj: [*c]c.PyObject) callconv(.c) void {
            const self: *PixelProxyObject = @ptrCast(self_obj);
            if (self.parent) |parent| c.Py_DecRef(parent);
            python.typeOf(self_obj).*.tp_free.?(self_obj);
        }

        fn richcompare(self_obj: [*c]c.PyObject, other_obj: [*c]c.PyObject, op: c_int) callconv(.c) [*c]c.PyObject {
            if (op != c.Py_EQ and op != c.Py_NE) {
                return python.notImplemented();
            }
            const proxy: *PixelProxyObject = @ptrCast(self_obj);
            const parent: ?*ImageObject = if (proxy.parent) |p| @ptrCast(@alignCast(p)) else null;
            if (parent == null or parent.?.py_image == null) {
                return python.create(op != c.Py_EQ);
            }
            const px = parent.?.py_image.?.getPixelRgba(@intCast(proxy.row), @intCast(proxy.col));
            const rgba = color_utils.parseColor(Rgba, @ptrCast(other_obj)) catch return python.notImplemented();

            const equal = if (ColorType == Rgb)
                (px.r == rgba.r and px.g == rgba.g and px.b == rgba.b and rgba.a == 255)
            else
                (px == rgba);
            return python.create(if (op == c.Py_EQ) equal else !equal);
        }

        fn getField(comptime index: usize) fn (?*c.PyObject, ?*anyopaque) callconv(.c) ?*c.PyObject {
            return struct {
                fn getter(self_obj: ?*c.PyObject, _: ?*anyopaque) callconv(.c) ?*c.PyObject {
                    const pimg = unwrapParentImage(self_obj) orelse return null;
                    const proxy: *PixelProxyObject = @ptrCast(@alignCast(self_obj.?));
                    const rgba = pimg.getPixelRgba(@intCast(proxy.row), @intCast(proxy.col));
                    return python.create(@field(rgba, fields[index].name));
                }
            }.getter;
        }

        fn setField(comptime index: usize) fn (?*c.PyObject, ?*c.PyObject, ?*anyopaque) callconv(.c) c_int {
            return struct {
                fn setter(self_obj: ?*c.PyObject, value: ?*c.PyObject, _: ?*anyopaque) callconv(.c) c_int {
                    if (value == null) {
                        c.PyErr_SetString(c.PyExc_TypeError, "Cannot delete attribute");
                        return -1;
                    }
                    const T = fields[index].type;
                    const field_name = fields[index].name;
                    const validator = struct {
                        fn validate(comptime _: []const u8, val: anytype) bool {
                            return color_registry.validateColorComponent(ColorType, field_name, val);
                        }
                    }.validate;
                    const parsed = python.convertWithValidation(
                        T,
                        value,
                        field_name,
                        validator,
                        "Value must be between 0 and 255",
                    ) catch return -1;

                    const pimg = unwrapParentImage(self_obj) orelse return -1;
                    const proxy: *PixelProxyObject = @ptrCast(@alignCast(self_obj.?));
                    var px = pimg.getPixelRgba(@intCast(proxy.row), @intCast(proxy.col));
                    @field(px, field_name) = parsed;
                    pimg.setPixelRgba(@intCast(proxy.row), @intCast(proxy.col), px);
                    return 0;
                }
            }.setter;
        }

        pub fn generateGetSet() [fields.len + 1]c.PyGetSetDef {
            var arr: [fields.len + 1]c.PyGetSetDef = undefined;
            inline for (fields, 0..) |f, i| {
                arr[i] = .{
                    .name = f.name ++ "",
                    .get = Self.getField(i),
                    .set = Self.setField(i),
                    .doc = f.name ++ " component",
                    .closure = null,
                };
            }
            arr[fields.len] = .{ .name = null, .get = null, .set = null, .doc = null, .closure = null };
            return arr;
        }

        fn formatMethod(self_obj: ?*c.PyObject, args: ?*c.PyObject) callconv(.c) ?*c.PyObject {
            return delegateToColorMethod(self_obj, "__format__", args);
        }

        fn toMethod(self_obj: ?*c.PyObject, args: ?*c.PyObject) callconv(.c) ?*c.PyObject {
            return delegateToColorMethod(self_obj, "to", args);
        }

        fn itemMethodImpl(self_obj: ?*c.PyObject) ?*c.PyObject {
            const pimg = unwrapParentImage(self_obj) orelse return null;
            const proxy: *PixelProxyObject = @ptrCast(@alignCast(self_obj.?));
            return wrapColor(pimg.getPixelRgba(@intCast(proxy.row), @intCast(proxy.col)));
        }

        fn itemMethod(self_obj: ?*c.PyObject, _: ?*c.PyObject) callconv(.c) ?*c.PyObject {
            return itemMethodImpl(self_obj);
        }

        fn blendMethod(self_obj: ?*c.PyObject, args: ?*c.PyObject, kwds: ?*c.PyObject) callconv(.c) ?*c.PyObject {
            const Params = struct {
                overlay: ?*c.PyObject,
                mode: ?*c.PyObject = null,
            };
            var params: Params = undefined;
            python.parseArgs(Params, args, kwds, &params) catch return null;

            const pimg = unwrapParentImage(self_obj) orelse return null;
            const proxy: *PixelProxyObject = @ptrCast(@alignCast(self_obj.?));
            const overlay = color_utils.parseColor(Rgba, params.overlay) catch return null;
            const mode = enum_utils.pyToEnumOpt(zignal.Blending, params.mode, .{ .missing = .normal, .none = .normal }) catch return null;

            const current = pimg.getPixelRgba(@intCast(proxy.row), @intCast(proxy.col));
            const blended = current.blend(overlay, mode);
            pimg.setPixelRgba(@intCast(proxy.row), @intCast(proxy.col), blended);
            return wrapColor(blended);
        }

        pub const methods = [_]c.PyMethodDef{
            .{
                .ml_name = "__format__",
                .ml_meth = @ptrCast(&formatMethod),
                .ml_flags = c.METH_VARARGS,
                .ml_doc = "Format the pixel with optional format specifier (supports 'sgr')",
            },
            .{
                .ml_name = "blend",
                .ml_meth = @ptrCast(&blendMethod),
                .ml_flags = c.METH_VARARGS | c.METH_KEYWORDS,
                .ml_doc = "Blend with another color using the specified blend mode",
            },
            .{
                .ml_name = "item",
                .ml_meth = @ptrCast(&itemMethod),
                .ml_flags = c.METH_NOARGS,
                .ml_doc = "Extract the pixel value as a color object",
            },
            .{
                .ml_name = "to",
                .ml_meth = @ptrCast(&toMethod),
                .ml_flags = c.METH_VARARGS,
                .ml_doc = "Convert to the given color type (pass the class, e.g. zignal.Rgb)",
            },
            .{ .ml_name = null, .ml_meth = null, .ml_flags = 0, .ml_doc = null },
        };
    };
}

const RgbProxyBinding = PixelProxyBinding(Rgb);
const RgbaProxyBinding = PixelProxyBinding(Rgba);

var rgb_proxy_getset = RgbProxyBinding.generateGetSet();
var rgba_proxy_getset = RgbaProxyBinding.generateGetSet();
var rgb_proxy_methods = RgbProxyBinding.methods;
var rgba_proxy_methods = RgbaProxyBinding.methods;

pub var RgbPixelProxyType = python.buildTypeObject(.{
    .name = "zignal.RgbPixelProxy",
    .basicsize = @sizeOf(PixelProxyObject),
    .doc = "Proxy object for RGB pixel access",
    .methods = @ptrCast(&rgb_proxy_methods),
    .getset = @ptrCast(&rgb_proxy_getset),
    .dealloc = RgbProxyBinding.dealloc,
    .repr = RgbProxyBinding.repr,
    .richcompare = RgbProxyBinding.richcompare,
});

pub var RgbaPixelProxyType = python.buildTypeObject(.{
    .name = "zignal.RgbaPixelProxy",
    .basicsize = @sizeOf(PixelProxyObject),
    .doc = "Proxy object for RGBA pixel access",
    .methods = @ptrCast(&rgba_proxy_methods),
    .getset = @ptrCast(&rgba_proxy_getset),
    .dealloc = RgbaProxyBinding.dealloc,
    .repr = RgbaProxyBinding.repr,
    .richcompare = RgbaProxyBinding.richcompare,
});

fn makeProxy(type_obj: *c.PyTypeObject, parent: ?*c.PyObject, row: c.Py_ssize_t, col: c.Py_ssize_t) ?*c.PyObject {
    const proxy_obj = c.PyType_GenericAlloc(type_obj, 0) orelse return null;
    const proxy: *PixelProxyObject = @ptrCast(proxy_obj);
    proxy.parent = parent;
    proxy.row = row;
    proxy.col = col;
    if (parent) |p| c.Py_IncRef(p);
    return proxy_obj;
}

pub fn makeRgbProxy(parent: ?*c.PyObject, row: c.Py_ssize_t, col: c.Py_ssize_t) ?*c.PyObject {
    return makeProxy(&RgbPixelProxyType, parent, row, col);
}

pub fn makeRgbaProxy(parent: ?*c.PyObject, row: c.Py_ssize_t, col: c.Py_ssize_t) ?*c.PyObject {
    return makeProxy(&RgbaPixelProxyType, parent, row, col);
}
