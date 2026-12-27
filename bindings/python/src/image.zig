//! Python Image type; its methods live in the `image/` sub-modules and are aggregated here.

const std = @import("std");

const zignal = @import("zignal");
const Image = zignal.Image;
const DisplayFormat = zignal.image.DisplayFormat;

const color_bindings = @import("color.zig");
const color_utils = @import("color_utils.zig");
const binary = @import("image/binary.zig");
const core = @import("image/core.zig");
const filtering = @import("image/filtering.zig");
const numpy_interop = @import("image/numpy_interop.zig");
const transforms = @import("image/transforms.zig");
const makeRgbaProxy = @import("pixel_proxy.zig").makeRgbaProxy;
const makeRgbProxy = @import("pixel_proxy.zig").makeRgbProxy;
const pixel_iterator = @import("pixel_iterator.zig");
const PyImage = @import("PyImage.zig");
const python = @import("python.zig");
const allocator = python.allocator;
const c = python.c;
const stub_metadata = @import("stub_metadata.zig");

const Rgba = zignal.Rgba(u8);
const Rgb = zignal.Rgb(u8);

const image_class_doc =
    \\Image for processing and manipulation.
    \\
    \\Pixel access via indexing returns a proxy object that allows in-place
    \\modification. Use `.item()` on the proxy to extract the color value:
    \\```python
    \\  pixel = img[row, col]  # Returns pixel proxy
    \\  color = pixel.item()   # Extracts color object (Rgb/Rgba/int)
    \\```
    \\This object is iterable: iterating yields (row, col, pixel) in native
    \\dtype in row-major order. For bulk numeric work, prefer `to_numpy()`.
;

pub const ImageObject = extern struct {
    ob_base: c.PyObject,
    /// Wrapped image; null until the object is initialized.
    py_image: ?*PyImage,
    /// NumPy array whose buffer this image borrows, when created with `from_numpy`.
    numpy_ref: ?*c.PyObject,
    /// Parent Image this view borrows from, kept alive for as long as the view.
    parent_ref: ?*c.PyObject,
};

const image_new = python.genericNew(ImageObject);

/// Parses `zignal.Gray`, `zignal.Rgb`, or `zignal.Rgba` (either the class or an instance).
pub fn parseDType(obj: *c.PyObject) ?PyImage.DType {
    const is_type_obj = c.PyObject_TypeCheck(obj, &c.PyType_Type) != 0;
    inline for (.{
        .{ zignal.Gray(u8), PyImage.DType.gray },
        .{ Rgb, PyImage.DType.rgb },
        .{ Rgba, PyImage.DType.rgba },
    }) |entry| {
        const ty = color_bindings.typeObject(entry[0]);
        if (is_type_obj) {
            if (obj == @as(*c.PyObject, @ptrCast(ty))) return entry[1];
        } else {
            if (c.PyObject_IsInstance(obj, @ptrCast(ty)) == 1) return entry[1];
        }
    }
    python.setTypeError("zignal.Gray, zignal.Rgb, or zignal.Rgba", obj);
    return null;
}

const image_init_doc =
    \\Create a new Image with the specified dimensions and optional fill color.
    \\
    \\## Parameters
    \\- `rows` (int): Number of rows (height) of the image
    \\- `cols` (int): Number of columns (width) of the image
    \\- `color` (optional): Fill color. Can be:
    \\  - Integer (0-255) for grayscale
    \\  - RGB tuple (r, g, b) with values 0-255
    \\  - RGBA tuple (r, g, b, a) with values 0-255
    \\  - Any color object (Rgb, Hsl, Hsv, etc.)
    \\  - Defaults to transparent (0, 0, 0, 0)
    \\- `dtype` (type, optional): Pixel data type specifying storage type.
    \\  - `zignal.Gray` → single-channel u8 (NumPy shape (H, W, 1))
    \\  - `zignal.Rgb` (default) → 3-channel RGB (NumPy shape (H, W, 3))
    \\  - `zignal.Rgba` → 4-channel RGBA (NumPy shape (H, W, 4))
    \\
    \\## Examples
    \\```python
    \\# Create a 100x200 black image (default RGB)
    \\img = Image(100, 200)
    \\
    \\# Create a 100x200 red image (RGBA)
    \\img = Image(100, 200, (255, 0, 0, 255))
    \\
    \\# Create a 100x200 grayscale image with mid-gray fill
    \\img = Image(100, 200, 128, dtype=zignal.Gray)
    \\
    \\# Create a 100x200 RGB image (dtype overrides the color value)
    \\img = Image(100, 200, (0, 255, 0, 255), dtype=zignal.Rgb)
    \\
    \\# Create an image from numpy array dimensions
    \\img = Image(*arr.shape[:2])
    \\
    \\# Create with semi-transparent blue (requires RGBA)
    \\img = Image(100, 100, (0, 0, 255, 128), dtype=zignal.Rgba)
    \\```
;

fn image_init(self_obj: ?*c.PyObject, args: ?*c.PyObject, kwds: ?*c.PyObject) callconv(.c) c_int {
    const self = python.safeCast(ImageObject, self_obj);

    // Check if the image is already initialized (might be from load or from_numpy)
    if (self.py_image != null) {
        // Already initialized, just return success
        return 0;
    }

    // Parse arguments: rows, cols, optional color, optional dtype
    const Params = struct {
        rows: c_int,
        cols: c_int,
        color: ?*c.PyObject = null,
        dtype: ?*c.PyObject = null,
    };
    var params: Params = undefined;
    python.parseArgs(Params, args, kwds, &params) catch {
        python.setTypeError("(rows, cols, color=None, dtype=None) arguments", null);
        return -1;
    };

    const validated_rows = python.validateRange(u32, params.rows, 1, std.math.maxInt(u32), "Rows") catch return -1;
    const validated_cols = python.validateRange(u32, params.cols, 1, std.math.maxInt(u32), "Cols") catch return -1;

    const has_color = params.color != null and params.color != c.Py_None();
    const target_format: PyImage.DType = if (params.dtype) |fmt_obj|
        parseDType(fmt_obj) orelse return -1
    else if (has_color) blk: {
        const color_obj = params.color.?;
        if (c.PyLong_Check(color_obj) != 0) break :blk .gray;
        if (c.PyTuple_Check(color_obj) != 0) {
            const tuple_size = c.PyTuple_Size(color_obj);
            if (tuple_size == 3) break :blk .rgb;
            if (tuple_size == 4) break :blk .rgba;
            python.setValueError("Color tuple must have 3 or 4 elements", .{});
            return -1;
        }
        if (c.PyObject_IsInstance(color_obj, @ptrCast(color_bindings.typeObject(Rgba))) == 1) break :blk .rgba;
        break :blk .rgb;
    } else .rgb;

    // Parse color before allocating the pixel buffer, then allocate and fill.
    switch (target_format) {
        inline else => |dt| {
            const Pixel = PyImage.PixelType(dt);
            const fill_color: Pixel = if (has_color)
                color_utils.parseColor(Pixel, params.color) catch return -1
            else
                std.mem.zeroes(Pixel);

            var img = Image(Pixel).init(allocator, validated_rows, validated_cols) catch {
                python.setMemoryError("image data");
                return -1;
            };
            @memset(img.data, fill_color);

            const pimg = PyImage.createFrom(allocator, img, .owned) orelse {
                img.deinit(allocator);
                python.setMemoryError("image");
                return -1;
            };
            self.py_image = pimg;
            self.numpy_ref = null;
            self.parent_ref = null;
            return 0;
        },
    }
}

fn imageDeinit(self: *ImageObject) void {
    if (self.py_image) |pimg| {
        var tmp = pimg.*;
        tmp.deinit(python.allocator);
        python.allocator.destroy(pimg);
        self.py_image = null;
    }
    if (self.numpy_ref) |ref| {
        c.Py_DecRef(ref);
        self.numpy_ref = null;
    }
    if (self.parent_ref) |ref| {
        c.Py_DecRef(ref);
        self.parent_ref = null;
    }
}

const image_dealloc = python.genericDealloc(ImageObject, imageDeinit);

fn image_repr(self_obj: ?*c.PyObject) callconv(.c) ?*c.PyObject {
    const self = python.safeCast(ImageObject, self_obj);

    if (self.py_image) |pimg| {
        var buffer: [96]u8 = undefined;
        const fmt_name = switch (pimg.data) {
            .gray => "Gray",
            .rgb => "Rgb",
            .rgba => "Rgba",
        };
        const formatted = std.mem.printSentinel(&buffer, "Image({d}x{d}, dtype={s})", .{ pimg.rows(), pimg.cols(), fmt_name }, 0) catch return null;
        return python.create(formatted);
    } else {
        return python.create("Image(uninitialized)");
    }
}

fn image_len(self_obj: ?*c.PyObject) callconv(.c) c.Py_ssize_t {
    const self = python.safeCast(ImageObject, self_obj);

    // Check if image is initialized
    if (self.py_image) |pimg| {
        return @intCast(pimg.rows() * pimg.cols());
    }
    python.setValueError("Image not initialized", .{});
    return -1;
}

fn parsePixelCoords(pimg: *const PyImage, key: ?*c.PyObject) ?struct { usize, usize } {
    const coords = python.expectTupleLen(2, key, "tuple of (row, col)") catch return null;
    const row = python.parse(c_long, coords[0]) catch return null;
    const col = python.parse(c_long, coords[1]) catch return null;
    if (row < 0 or row >= pimg.rows()) {
        python.setIndexError("Row index out of bounds", .{});
        return null;
    }
    if (col < 0 or col >= pimg.cols()) {
        python.setIndexError("Column index out of bounds", .{});
        return null;
    }
    return .{ @intCast(row), @intCast(col) };
}

fn image_getitem(self_obj: ?*c.PyObject, key: ?*c.PyObject) callconv(.c) ?*c.PyObject {
    const pimg = python.unwrap(ImageObject, "py_image", self_obj, "Image") orelse return null;
    const row, const col = parsePixelCoords(pimg, key) orelse return null;

    return switch (pimg.data) {
        .gray => |img| python.create(img.at(row, col).*),
        .rgb => makeRgbProxy(@ptrCast(self_obj), @intCast(row), @intCast(col)),
        .rgba => makeRgbaProxy(@ptrCast(self_obj), @intCast(row), @intCast(col)),
    };
}

fn image_setitem(self_obj: ?*c.PyObject, key: ?*c.PyObject, value: ?*c.PyObject) callconv(.c) c_int {
    const dst_pimg = python.unwrap(ImageObject, "py_image", self_obj, "Image") orelse return -1;

    // Slice assignment: img[:] = other
    if (c.PySlice_Check(key) != 0) {
        var start: c.Py_ssize_t = undefined;
        var stop: c.Py_ssize_t = undefined;
        var step: c.Py_ssize_t = undefined;
        if (c.PySlice_Unpack(key, &start, &stop, &step) < 0) return -1;

        const is_full_slice = (start == 0 or start == c.PY_SSIZE_T_MIN) and
            (stop == c.PY_SSIZE_T_MAX) and
            (step == 1);
        if (!is_full_slice) {
            c.PyErr_SetString(c.PyExc_NotImplementedError, "Only full slice [:] assignment is currently supported");
            return -1;
        }

        const src_pimg = python.unwrapInstance(ImageObject, &ImageType, "py_image", value, "Image object") orelse return -1;
        if (dst_pimg.rows() != src_pimg.rows() or dst_pimg.cols() != src_pimg.cols()) {
            python.setValueError(
                "Image dimensions must match for slice assignment. Got ({d}, {d}) vs ({d}, {d})",
                .{ dst_pimg.rows(), dst_pimg.cols(), src_pimg.rows(), src_pimg.cols() },
            );
            return -1;
        }

        dst_pimg.copyFrom(src_pimg.*);
        return 0;
    }

    const row, const col = parsePixelCoords(dst_pimg, key) orelse return -1;
    const color = color_utils.parseColor(Rgba, value) catch return -1;
    dst_pimg.setPixelRgba(row, col, color);
    return 0;
}

fn image_iter(self_obj: ?*c.PyObject) callconv(.c) ?*c.PyObject {
    _ = python.unwrap(ImageObject, "py_image", self_obj, "Image") orelse return null;
    return pixel_iterator.new(self_obj);
}

fn imagesEqual(a_pimg: *const PyImage, b_pimg: *const PyImage) bool {
    const rows = a_pimg.rows();
    const cols = a_pimg.cols();
    if (rows != b_pimg.rows() or cols != b_pimg.cols()) return false;

    if (std.meta.activeTag(a_pimg.data) == std.meta.activeTag(b_pimg.data)) {
        switch (a_pimg.data) {
            inline else => |a, tag| {
                const b = @field(b_pimg.data, @tagName(tag));
                if (a.isContiguous() and b.isContiguous()) {
                    return std.mem.eql(u8, std.mem.sliceAsBytes(a.data), std.mem.sliceAsBytes(b.data));
                }
                for (0..rows) |r| {
                    const row_a = a.data[r * a.stride ..][0..cols];
                    const row_b = b.data[r * b.stride ..][0..cols];
                    if (!std.mem.eql(u8, std.mem.sliceAsBytes(row_a), std.mem.sliceAsBytes(row_b))) return false;
                }
                return true;
            },
        }
    }

    switch (a_pimg.data) {
        inline else => |a| switch (b_pimg.data) {
            inline else => |b| {
                for (0..rows) |r| {
                    for (0..cols) |col_idx| {
                        const pa = zignal.convertColor(Rgba, a.at(r, col_idx).*);
                        const pb = zignal.convertColor(Rgba, b.at(r, col_idx).*);
                        if (pa != pb) return false;
                    }
                }
                return true;
            },
        },
    }
}

fn image_richcompare(self_obj: [*c]c.PyObject, other_obj: [*c]c.PyObject, op: c_int) callconv(.c) [*c]c.PyObject {
    if (op != c.Py_EQ and op != c.Py_NE) {
        return python.notImplemented();
    }
    if (c.PyObject_TypeCheck(other_obj, @ptrCast(&ImageType)) == 0) {
        return python.notImplemented();
    }

    const self: *ImageObject = @ptrCast(self_obj);
    const other: *ImageObject = @ptrCast(other_obj);
    if (self.py_image == null or other.py_image == null) {
        return python.create(op != c.Py_EQ);
    }

    const equal = python.withoutGil(imagesEqual, .{ self.py_image.?, other.py_image.? });
    return python.create(if (op == c.Py_EQ) equal else !equal);
}

/// Parses a dimension string like "800x600", "800x", or "x600" into optional width and height.
fn parseDimensions(dims_str: []const u8) !struct { width: ?u32, height: ?u32 } {
    if (dims_str.len == 0) {
        return error.InvalidFormat;
    }

    // Find the 'x' separator
    const x_pos = std.mem.find(u8, dims_str, "x") orelse return error.InvalidFormat;

    // Parse width (before 'x')
    const width: ?u32 = if (x_pos == 0) null else blk: {
        const width_str = dims_str[0..x_pos];
        break :blk std.fmt.parseInt(u32, width_str, 10) catch return error.InvalidWidth;
    };

    // Parse height (after 'x')
    const height: ?u32 = if (x_pos + 1 >= dims_str.len) null else blk: {
        const height_str = dims_str[x_pos + 1 ..];
        break :blk std.fmt.parseInt(u32, height_str, 10) catch return error.InvalidHeight;
    };

    // At least one dimension must be specified
    if (width == null and height == null) {
        return error.InvalidFormat;
    }

    return .{ .width = width, .height = height };
}

const image_format_doc =
    \\Format image for display using various terminal graphics protocols.
    \\
    \\## Parameters
    \\- `format_spec` (str): Format specifier with optional size constraints
    \\
    \\  **Pattern:** `format` or `format:WIDTHxHEIGHT` or `format:WIDTHx` or `format:xHEIGHT`
    \\
    \\  **Formats:**
    \\  - `''` (empty): Text representation (e.g., 'Image(800x600)')
    \\  - `'auto'`: Auto-detect best format (kitty → iterm2 → sixel → sgr)
    \\  - `'sgr'`: Unicode half-blocks with 24-bit color
    \\  - `'braille'`: Braille patterns (monochrome, 2x4 resolution per character)
    \\  - `'sixel'`: Sixel graphics protocol (up to 256 colors)
    \\  - `'kitty'`: Kitty graphics protocol (full 24-bit color)
    \\  - `'iterm2'`: iTerm2 inline image protocol (full 24-bit color)
    \\
    \\  **Size constraints (optional):**
    \\  All size parameters maintain the original aspect ratio:
    \\  - `:WIDTHxHEIGHT` - Scale to fit within WIDTH×HEIGHT box
    \\  - `:WIDTHx` - Constrain width to WIDTH pixels
    \\  - `:xHEIGHT` - Constrain height to HEIGHT pixels
    \\
    \\## Examples
    \\```python
    \\img = Image.load("photo.png")  # e.g., 1920x1080
    \\
    \\# Basic display formats
    \\print(f"{img}")           # Text: Image(1920x1080)
    \\print(f"{img:sgr}")       # Display with unicode half-blocks
    \\print(f"{img:braille}")   # Display with braille patterns
    \\print(f"{img:sixel}")     # Display with sixel graphics
    \\print(f"{img:kitty}")     # Display with kitty graphics
    \\print(f"{img:iterm2}")    # Display with iTerm2 inline images
    \\print(f"{img:auto}")      # Auto-detect best format
    \\
    \\# With size constraints (aspect ratio always preserved)
    \\print(f"{img:sgr:400x300}")     # Fit within 400x300 (actual: 400x225)
    \\print(f"{img:braille:200x}")    # Width=200, height auto-calculated
    \\print(f"{img:sixel:x150}")      # Height=150, width auto-calculated
    \\print(f"{img:auto:500x500}")    # Fit within 500x500 box
    \\```
;

fn image_format(self_obj: ?*c.PyObject, args: ?*c.PyObject, kwds: ?*c.PyObject) callconv(.c) ?*c.PyObject {
    const pimg = python.unwrap(ImageObject, "py_image", self_obj, "Image") orelse return null;

    const Params = struct { format_spec: [*c]const u8 };
    var params: Params = undefined;
    python.parseArgs(Params, args, kwds, &params) catch return null;

    const spec_slice = std.mem.span(params.format_spec);
    if (spec_slice.len == 0) return image_repr(self_obj);

    const colon = std.mem.findScalar(u8, spec_slice, ':');
    const proto = if (colon) |i| spec_slice[0..i] else spec_slice;
    const tag = std.meta.stringToEnum(std.meta.Tag(DisplayFormat), proto) orelse {
        python.setValueError(
            "Invalid format spec. Use '', 'sgr', 'braille', 'sixel', 'kitty', 'iterm2', or 'auto' (optionally ':WIDTHxHEIGHT')",
            .{},
        );
        return null;
    };

    var display_format: DisplayFormat = switch (tag) {
        inline else => |t| @unionInit(DisplayFormat, @tagName(t), .default),
    };
    if (colon) |i| {
        const dims = parseDimensions(spec_slice[i + 1 ..]) catch |err| {
            switch (err) {
                error.InvalidFormat => python.setValueError("Invalid {s} format. Use '{s}:WIDTHxHEIGHT', '{s}:WIDTHx', or '{s}:xHEIGHT'", .{ proto, proto, proto, proto }),
                error.InvalidWidth => python.setValueError("Invalid width value in {s} format", .{proto}),
                error.InvalidHeight => python.setValueError("Invalid height value in {s} format", .{proto}),
            }
            return null;
        };
        display_format.setSize(dims.width, dims.height);
    }

    return switch (pimg.data) {
        inline else => |*img| {
            const formatted = allocator.print("{f}", .{img.display(python.io, display_format)}) catch |err| {
                if (err == error.OutOfMemory) c.PyErr_SetString(c.PyExc_MemoryError, "Out of memory");
                return null;
            };
            defer allocator.free(formatted);
            return python.create(formatted);
        },
    };
}

pub const threshold_mode_doc =
    \\Reference value used when deciding whether a candidate pixel joins the fill.
    \\
    \\- `SEED`: Compare each candidate against the seed pixel (default).
    \\- `NEIGHBOR`: Compare each candidate against the neighbor it spread from.
;

pub const threshold_mode_values = [_]stub_metadata.EnumValueDoc{
    .{ .name = "SEED", .doc = "Compare against the seed pixel" },
    .{ .name = "NEIGHBOR", .doc = "Compare against the neighbor pixel" },
};

pub const gaussian_method_doc =
    \\How `Image.gaussian_blur` computes the blur.
    \\
    \\FIR is the exact separable kernel (radius 3·sigma, mirrored borders); its cost grows with sigma.
    \\IIR is a recursive approximation (replicated borders) with constant cost per pixel, within a
    \\few 8-bit units of FIR; use it for large sigma. Sigma below 1 always uses FIR.
    \\AUTO picks FIR below sigma 4 and IIR from there on.
;

pub const gaussian_method_values = [_]stub_metadata.EnumValueDoc{
    .{ .name = "FIR", .doc = "Exact kernel, cost grows with sigma" },
    .{ .name = "IIR", .doc = "Recursive approximation, constant cost, for large sigma" },
    .{ .name = "AUTO", .doc = "FIR below sigma 4, IIR from there on" },
};

/// Method metadata aggregated from all sub-modules.
pub const image_methods_metadata = blk: {
    // ========================================================================
    // Core/Creation methods
    // ========================================================================
    const core_methods = [_]python.MethodWithMetadata{
        .{
            .name = "load",
            .meth = @ptrCast(&core.image_load),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS | c.METH_CLASS,
            .doc = core.image_load_doc,
            .params = "cls, path: str",
            .returns = "Image",
        },
        .{
            .name = "load_from_bytes",
            .meth = @ptrCast(&core.image_load_from_bytes),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS | c.METH_CLASS,
            .doc = core.image_load_from_bytes_doc,
            .params = "cls, data: bytes | bytearray | memoryview",
            .returns = "Image",
        },
        .{
            .name = "save",
            .meth = @ptrCast(&core.image_save),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = core.image_save_doc,
            .params = "self, path: str",
            .returns = "None",
        },
        .{
            .name = "copy",
            .meth = @ptrCast(&core.image_copy),
            .flags = c.METH_NOARGS,
            .doc = core.image_copy_doc,
            .params = "self",
            .returns = "Image",
        },
        .{
            .name = "fill",
            .meth = @ptrCast(&core.image_fill),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = core.image_fill_doc,
            .params = "self, color: Color",
            .returns = "None",
        },
        .{
            .name = "view",
            .meth = @ptrCast(&core.image_view),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = core.image_view_doc,
            .params = "self, rect: Rectangle | tuple[float, float, float, float] | None = None",
            .returns = "Image",
        },
        .{
            .name = "set_border",
            .meth = @ptrCast(&core.image_set_border),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = core.image_set_border_doc,
            .params = "self, rect: Rectangle | tuple[float, float, float, float], color: Color | None = None",
            .returns = "None",
        },
        .{
            .name = "is_contiguous",
            .meth = @ptrCast(&core.image_is_contiguous),
            .flags = c.METH_NOARGS,
            .doc = core.image_is_contiguous_doc,
            .params = "self",
            .returns = "bool",
        },
        .{
            .name = "get_rectangle",
            .meth = @ptrCast(&core.image_get_rectangle),
            .flags = c.METH_NOARGS,
            .doc = core.image_get_rectangle_doc,
            .params = "self",
            .returns = "Rectangle",
        },
        .{
            .name = "convert",
            .meth = @ptrCast(&core.image_convert),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = core.image_convert_doc,
            .params = "self, dtype: Gray | Rgb | Rgba",
            .returns = "Image",
        },
        .{
            .name = "canvas",
            .meth = @ptrCast(&core.image_canvas),
            .flags = c.METH_NOARGS,
            .doc = core.image_canvas_doc,
            .params = "self",
            .returns = "Canvas",
        },
        .{
            .name = "psnr",
            .meth = @ptrCast(&core.image_psnr),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = core.image_psnr_doc,
            .params = "self, other: Image",
            .returns = "float",
        },
        .{
            .name = "ssim",
            .meth = @ptrCast(&core.image_ssim),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = core.image_ssim_doc,
            .params = "self, other: Image",
            .returns = "float",
        },
        .{
            .name = "mean_pixel_error",
            .meth = @ptrCast(&core.image_mean_pixel_error),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = core.image_mean_pixel_error_doc,
            .params = "self, other: Image",
            .returns = "float",
        },
        .{
            .name = "flood_fill",
            .meth = @ptrCast(&core.image_flood_fill),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = core.image_flood_fill_doc,
            .params = "self, row: int, col: int, fill_value: Color, threshold: float = 0.0, connectivity: int = 4, mode: ThresholdMode = ThresholdMode.SEED",
            .returns = "None",
        },
    };

    // ========================================================================
    // NumPy interop
    // ========================================================================
    const numpy_methods = [_]python.MethodWithMetadata{
        .{
            .name = "from_numpy",
            .meth = @ptrCast(&numpy_interop.image_from_numpy),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS | c.METH_CLASS,
            .doc = numpy_interop.image_from_numpy_doc,
            .params = "cls, array: NDArray[np.uint8]",
            .returns = "Image",
        },
        .{
            .name = "to_numpy",
            .meth = @ptrCast(&numpy_interop.image_to_numpy),
            .flags = c.METH_NOARGS,
            .doc = numpy_interop.image_to_numpy_doc,
            .params = "self",
            .returns = "NDArray[np.uint8]",
        },
    };

    // ========================================================================
    // Geometric transforms
    // ========================================================================
    const transform_methods = [_]python.MethodWithMetadata{
        .{
            .name = "resize",
            .meth = @ptrCast(&transforms.image_resize),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = transforms.image_resize_doc,
            .params = "self, size: float | tuple[int, int], method: Interpolation = Interpolation.BILINEAR",
            .returns = "Image",
        },
        .{
            .name = "letterbox",
            .meth = @ptrCast(&transforms.image_letterbox),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = transforms.image_letterbox_doc,
            .params = "self, size: int | tuple[int, int], method: Interpolation = Interpolation.BILINEAR",
            .returns = "Image",
        },
        .{
            .name = "rotate",
            .meth = @ptrCast(&transforms.image_rotate),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = transforms.image_rotate_doc,
            .params = "self, angle: float, method: Interpolation = Interpolation.BILINEAR, border: BorderMode = BorderMode.ZERO, expand: bool = True",
            .returns = "Image",
        },
        .{
            .name = "warp",
            .meth = @ptrCast(&transforms.image_warp),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = transforms.image_warp_doc,
            .params = "self, transform: SimilarityTransform | AffineTransform | ProjectiveTransform, shape: tuple[int, int] | None = None, method: Interpolation = Interpolation.BILINEAR",
            .returns = "Image",
        },
        .{
            .name = "flip_left_right",
            .meth = @ptrCast(&transforms.image_flip_left_right),
            .flags = c.METH_NOARGS,
            .doc = transforms.image_flip_left_right_doc,
            .params = "self",
            .returns = "Image",
        },
        .{
            .name = "flip_top_bottom",
            .meth = @ptrCast(&transforms.image_flip_top_bottom),
            .flags = c.METH_NOARGS,
            .doc = transforms.image_flip_top_bottom_doc,
            .params = "self",
            .returns = "Image",
        },
        .{
            .name = "crop",
            .meth = @ptrCast(&transforms.image_crop),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = transforms.image_crop_doc,
            .params = "self, rect: Rectangle | tuple[float, float, float, float]",
            .returns = "Image",
        },
        .{
            .name = "extract",
            .meth = @ptrCast(&transforms.image_extract),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = transforms.image_extract_doc,
            .params = "self, rect: Rectangle | tuple[float, float, float, float], angle: float = 0.0, size: int | tuple[int, int] | None = None, method: Interpolation = Interpolation.BILINEAR, border: BorderMode = BorderMode.ZERO",
            .returns = "Image",
        },
        .{
            .name = "insert",
            .meth = @ptrCast(&transforms.image_insert),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = transforms.image_insert_doc,
            .params = "self, source: Image, rect: Rectangle | tuple[float, float, float, float], angle: float = 0.0, method: Interpolation = Interpolation.BILINEAR, blend_mode: Blending = Blending.NONE",
            .returns = "None",
        },
    };

    // ========================================================================
    // Filtering/Effects
    // ========================================================================
    const filter_methods = [_]python.MethodWithMetadata{
        .{
            .name = "box_blur",
            .meth = @ptrCast(&filtering.image_box_blur),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = filtering.image_box_blur_doc,
            .params = "self, radius: int",
            .returns = "Image",
        },
        .{
            .name = "median_blur",
            .meth = @ptrCast(&filtering.image_median_blur),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = filtering.image_median_blur_doc,
            .params = "self, radius: int",
            .returns = "Image",
        },
        .{
            .name = "min_blur",
            .meth = @ptrCast(&filtering.image_min_blur),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = filtering.image_min_blur_doc,
            .params = "self, radius: int, border: BorderMode = BorderMode.MIRROR",
            .returns = "Image",
        },
        .{
            .name = "max_blur",
            .meth = @ptrCast(&filtering.image_max_blur),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = filtering.image_max_blur_doc,
            .params = "self, radius: int, border: BorderMode = BorderMode.MIRROR",
            .returns = "Image",
        },
        .{
            .name = "midpoint_blur",
            .meth = @ptrCast(&filtering.image_midpoint_blur),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = filtering.image_midpoint_blur_doc,
            .params = "self, radius: int, border: BorderMode = BorderMode.MIRROR",
            .returns = "Image",
        },
        .{
            .name = "percentile_blur",
            .meth = @ptrCast(&filtering.image_percentile_blur),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = filtering.image_percentile_blur_doc,
            .params = "self, radius: int, percentile: float, border: BorderMode = BorderMode.MIRROR",
            .returns = "Image",
        },
        .{
            .name = "alpha_trimmed_mean_blur",
            .meth = @ptrCast(&filtering.image_alpha_trimmed_mean_blur),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = filtering.image_alpha_trimmed_mean_blur_doc,
            .params = "self, radius: int, trim_fraction: float, border: BorderMode = BorderMode.MIRROR",
            .returns = "Image",
        },
        .{
            .name = "gaussian_blur",
            .meth = @ptrCast(&filtering.image_gaussian_blur),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = filtering.image_gaussian_blur_doc,
            .params = "self, sigma: float, method: GaussianMethod = GaussianMethod.FIR",
            .returns = "Image",
        },
        .{
            .name = "sharpen",
            .meth = @ptrCast(&filtering.image_sharpen),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = filtering.image_sharpen_doc,
            .params = "self, radius: int",
            .returns = "Image",
        },
        .{
            .name = "invert",
            .meth = @ptrCast(&filtering.image_invert),
            .flags = c.METH_NOARGS,
            .doc = filtering.image_invert_doc,
            .params = "self",
            .returns = "Image",
        },
        .{
            .name = "autocontrast",
            .meth = @ptrCast(&filtering.image_autocontrast),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = filtering.image_autocontrast_doc,
            .params = "self, cutoff: float = 0.0",
            .returns = "Image",
        },
        .{
            .name = "equalize",
            .meth = @ptrCast(&filtering.image_equalize),
            .flags = c.METH_NOARGS,
            .doc = filtering.image_equalize_doc,
            .params = "self",
            .returns = "Image",
        },
        .{
            .name = "motion_blur",
            .meth = @ptrCast(&filtering.image_motion_blur),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = filtering.image_motion_blur_doc,
            .params = "self, config: MotionBlur",
            .returns = "Image",
        },
        .{
            .name = "apply_colormap",
            .meth = @ptrCast(&filtering.image_apply_colormap),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = filtering.image_apply_colormap_doc,
            .params = "self, colormap: Colormap",
            .returns = "Image",
        },
        .{
            .name = "threshold_otsu",
            .meth = @ptrCast(&binary.image_threshold_otsu),
            .flags = c.METH_NOARGS,
            .doc = binary.image_threshold_otsu_doc,
            .params = "self",
            .returns = "tuple[Image, int]",
        },
        .{
            .name = "threshold_adaptive_mean",
            .meth = @ptrCast(&binary.image_threshold_adaptive_mean),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = binary.image_threshold_adaptive_mean_doc,
            .params = "self, radius: int = 6, c: float = 5.0",
            .returns = "Image",
        },
        .{
            .name = "sobel",
            .meth = @ptrCast(&filtering.image_sobel),
            .flags = c.METH_NOARGS,
            .doc = filtering.image_sobel_doc,
            .params = "self",
            .returns = "Image",
        },
        .{
            .name = "shen_castan",
            .meth = @ptrCast(&filtering.image_shen_castan),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = filtering.image_shen_castan_doc,
            .params = "self, smooth: float = 0.9, window_size: int = 7, high_ratio: float = 0.99, low_rel: float = 0.5, hysteresis: bool = True, use_nms: bool = False",
            .returns = "Image",
        },
        .{
            .name = "canny",
            .meth = @ptrCast(&filtering.image_canny),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = filtering.image_canny_doc,
            .params = "self, sigma: float = 1.4, low: float = 50, high: float = 150",
            .returns = "Image",
        },
        .{
            .name = "blend",
            .meth = @ptrCast(&filtering.image_blend),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = filtering.image_blend_doc,
            .params = "self, overlay: Image, mode: Blending = Blending.NORMAL",
            .returns = "None",
        },
        .{
            .name = "composite",
            .meth = @ptrCast(&filtering.image_composite),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = filtering.image_composite_doc,
            .params = "self, overlay: Image, op: Compositing = Compositing.SRC_OVER",
            .returns = "None",
        },
        .{
            .name = "dilate_binary",
            .meth = @ptrCast(&binary.image_dilate_binary),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = binary.image_dilate_binary_doc,
            .params = "self, kernel_size: int = 3, iterations: int = 1",
            .returns = "Image",
        },
        .{
            .name = "erode_binary",
            .meth = @ptrCast(&binary.image_erode_binary),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = binary.image_erode_binary_doc,
            .params = "self, kernel_size: int = 3, iterations: int = 1",
            .returns = "Image",
        },
        .{
            .name = "open_binary",
            .meth = @ptrCast(&binary.image_open_binary),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = binary.image_open_binary_doc,
            .params = "self, kernel_size: int = 3, iterations: int = 1",
            .returns = "Image",
        },
        .{
            .name = "close_binary",
            .meth = @ptrCast(&binary.image_close_binary),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = binary.image_close_binary_doc,
            .params = "self, kernel_size: int = 3, iterations: int = 1",
            .returns = "Image",
        },
    };

    // ========================================================================
    // Special Python methods
    // ========================================================================
    const special_methods = [_]python.MethodWithMetadata{
        .{
            .name = "__format__",
            .meth = @ptrCast(&image_format),
            .flags = c.METH_VARARGS | c.METH_KEYWORDS,
            .doc = image_format_doc,
            .params = "self, format_spec: str",
            .returns = "str",
        },
    };

    // Combine all methods
    break :blk core_methods ++ numpy_methods ++ transform_methods ++ filter_methods ++ special_methods;
};

var image_methods = python.toPyMethodDefArray(&image_methods_metadata);

pub const image_properties_metadata = [_]python.PropertyWithMetadata{
    .{
        .name = "rows",
        .get = @ptrCast(&core.image_get_rows),
        .set = null,
        .doc = "Number of rows (height) in the image",
        .type = "int",
    },
    .{
        .name = "cols",
        .get = @ptrCast(&core.image_get_cols),
        .set = null,
        .doc = "Number of columns (width) in the image",
        .type = "int",
    },
    .{
        .name = "dtype",
        .get = @ptrCast(&core.image_get_dtype),
        .set = null,
        .doc = "Pixel data type (Gray, Rgb, or Rgba)",
        .type = "Gray | Rgb | Rgba",
    },
};

var image_getset = python.toPyGetSetDefArray(&image_properties_metadata);

/// Special methods metadata for stub generation.
pub const image_special_methods_metadata = [_]stub_metadata.MethodInfo{
    .{
        .name = "__init__",
        .params = "self, rows: int, cols: int, color: Color | None = None, dtype = Gray | Rgb | Rgba",
        .returns = "None",
        .doc = image_init_doc,
    },
    .{
        .name = "__len__",
        .params = "self",
        .returns = "int",
    },
    .{
        .name = "__iter__",
        .params = "self",
        .returns = "PixelIterator",
        .doc = "Iterate over pixels in row-major order, yielding (row, col, pixel) in native dtype (int|Rgb|Rgba).",
    },
    .{
        .name = "__getitem__",
        .params = "self, key: tuple[int, int]",
        .returns = "int | Rgb | Rgba",
    },
    .{
        .name = "__setitem__",
        .params = "self, key: tuple[int, int] | slice, value: Color | Image",
        .returns = "None",
    },
    .{
        .name = "__eq__",
        .params = "self, other: object",
        .returns = "bool",
        .doc = "Check equality with another Image by comparing dimensions and pixel data.",
    },
    .{
        .name = "__ne__",
        .params = "self, other: object",
        .returns = "bool",
        .doc = "Check inequality with another Image.",
    },
};

var image_as_mapping = c.PyMappingMethods{
    .mp_length = image_len,
    .mp_subscript = image_getitem,
    .mp_ass_subscript = image_setitem,
};

/// Creates a Python Image object by moving ownership from a Zignal image.
/// The input must be an initialized, owned `zignal.Image(T)` with `T` in `u8`, `Rgb`, `Rgba`.
/// On success, returns the newly allocated Image instance; on failure, sets a Python exception,
/// deinitializes the input image, and returns null.
pub fn moveImageToPython(owned_img: anytype) ?*ImageObject {
    comptime switch (@TypeOf(owned_img)) {
        zignal.Image(u8),
        zignal.Image(Rgb),
        zignal.Image(Rgba),
        => {},
        else => @compileError("moveImageToPython expects zignal.Image(u8|Rgb|Rgba)"),
    };

    const py_obj = c.PyType_GenericAlloc(@ptrCast(&ImageType), 0) orelse {
        var tmp = owned_img;
        tmp.deinit(allocator);
        c.PyErr_SetString(c.PyExc_MemoryError, "Failed to allocate Image object");
        return null;
    };
    const result: *ImageObject = @ptrCast(py_obj);

    const pnew = PyImage.createFrom(allocator, owned_img, .owned) orelse {
        var tmp = owned_img;
        tmp.deinit(allocator);
        c.Py_DecRef(py_obj);
        c.PyErr_SetString(c.PyExc_MemoryError, "Failed to allocate image data");
        return null;
    };

    result.py_image = pnew;
    result.numpy_ref = null;
    result.parent_ref = null;
    return result;
}

/// Wraps an existing PyImage in a Python Image object.
/// If `parent` is given, the new object holds a reference to it to keep it alive.
pub fn wrapPyImage(pimg: *PyImage, parent: ?*c.PyObject) ?*c.PyObject {
    const new_obj = c.PyType_GenericAlloc(@ptrCast(&ImageType), 0) orelse {
        pimg.deinit(allocator);
        allocator.destroy(pimg);
        return null;
    };
    const new_self = python.safeCast(ImageObject, new_obj);
    new_self.py_image = pimg;
    new_self.numpy_ref = null;
    if (parent) |p| {
        c.Py_IncRef(p);
        new_self.parent_ref = p;
    } else {
        new_self.parent_ref = null;
    }
    return new_obj;
}

pub var ImageType = python.buildTypeObject(.{
    .name = "zignal.Image",
    .basicsize = @sizeOf(ImageObject),
    .doc = image_class_doc,
    .methods = @ptrCast(&image_methods),
    .getset = @ptrCast(&image_getset),
    .as_mapping = @ptrCast(&image_as_mapping),
    .as_buffer = &numpy_interop.image_as_buffer,
    .new = image_new,
    .init = image_init,
    .dealloc = image_dealloc,
    .repr = image_repr,
    .iter = image_iter,
    .richcompare = @ptrCast(&image_richcompare),
});
