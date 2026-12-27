//! Geometric transformation methods for Image objects.

const std = @import("std");

const zignal = @import("zignal");
const Interpolation = zignal.image.Interpolation;
const Blending = zignal.Blending;

const enum_utils = @import("../enum_utils.zig");
const moveImageToPython = @import("../image.zig").moveImageToPython;
const ImageObject = @import("../image.zig").ImageObject;
const ImageType = &@import("../image.zig").ImageType;
const PyImage = @import("../PyImage.zig").PyImage;
const python = @import("../python.zig");
const allocator = python.allocator;
const c = python.c;
const transforms = @import("../transforms.zig");

const Rgba = zignal.Rgba(u8);
const Rgb = zignal.Rgb(u8);

const InterpTag = @typeInfo(Interpolation).@"union".tag_type.?;
fn tagToInterpolation(tag: InterpTag) Interpolation {
    return switch (tag) {
        .nearest => .nearest,
        .bilinear => .bilinear,
        .bicubic => .bicubic,
        .catmull_rom => .catmull_rom,
        .mitchell => .{ .mitchell = .default },
        .lanczos => .lanczos,
    };
}

fn validateF32(val: f64, name: []const u8) bool {
    if (std.math.isNan(val) or std.math.isInf(val) or val < -3.402823466e+38 or val > 3.402823466e+38) {
        python.setValueError("{s} must be a finite number within f32 range", .{name});
        return false;
    }
    return true;
}

fn image_scale(self: *ImageObject, scale: f32, method: Interpolation) !*ImageObject {
    python.ensureInitialized(self, "py_image", "Image not initialized") catch return error.ImageNotInitialized;
    return self.py_image.?.dispatch(.{ scale, method }, struct {
        fn apply(img: anytype, s: f32, m: Interpolation) !*ImageObject {
            const out = try python.withoutGil(@TypeOf(img.*).scale, .{ img.*, python.io, allocator, s, m });
            return moveImageToPython(out) orelse error.OutOfMemory;
        }
    }.apply);
}

fn image_reshape(self: *ImageObject, rows: u32, cols: u32, method: Interpolation) !*ImageObject {
    python.ensureInitialized(self, "py_image", "Image not initialized") catch return error.ImageNotInitialized;
    return self.py_image.?.dispatch(.{ rows, cols, method }, struct {
        fn apply(img: anytype, r: u32, col: u32, m: Interpolation) !*ImageObject {
            const out = @TypeOf(img.*).init(allocator, r, col) catch return error.OutOfMemory;
            python.withoutGil(@TypeOf(img.*).resize, .{ img.*, python.io, allocator, out, m });
            return moveImageToPython(out) orelse error.OutOfMemory;
        }
    }.apply);
}

fn parseShapeTuple(obj: ?*c.PyObject, comptime err_msg: []const u8) !struct { u32, u32 } {
    if (obj == null or c.PyTuple_Check(obj) == 0) {
        python.setTypeError(err_msg, obj);
        return error.InvalidShape;
    }
    if (c.PyTuple_Size(obj) != 2) {
        python.setValueError(err_msg, .{});
        return error.InvalidShape;
    }
    const rows = python.parse(c_long, c.PyTuple_GetItem(obj, 0)) catch return error.InvalidShape;
    const cols = python.parse(c_long, c.PyTuple_GetItem(obj, 1)) catch return error.InvalidShape;
    return .{
        python.validatePositive(u32, rows, "Rows") catch return error.InvalidShape,
        python.validatePositive(u32, cols, "Cols") catch return error.InvalidShape,
    };
}

fn parseSquareOrShape(obj: ?*c.PyObject, comptime name: []const u8) !struct { u32, u32 } {
    if (obj != null and c.PyLong_Check(obj) != 0) {
        const sq_raw = python.parse(c_long, obj) catch return error.InvalidShape;
        const sq = python.validatePositive(u32, sq_raw, name) catch return error.InvalidShape;
        return .{ sq, sq };
    }
    if (obj != null and c.PyTuple_Check(obj) != 0) {
        return parseShapeTuple(obj, "size must be a 2-tuple of (rows, cols)");
    }
    python.setTypeError("int or 2-tuple of (rows, cols)", obj);
    return error.InvalidShape;
}

fn image_letterbox_shape(self: *ImageObject, rows: u32, cols: u32, method: Interpolation) !*ImageObject {
    python.ensureInitialized(self, "py_image", "Image not initialized") catch return error.ImageNotInitialized;
    return self.py_image.?.dispatch(.{ rows, cols, method }, struct {
        fn apply(img: anytype, r: u32, col: u32, m: Interpolation) !*ImageObject {
            const out = @TypeOf(img.*).init(allocator, r, col) catch return error.OutOfMemory;
            _ = python.withoutGil(@TypeOf(img.*).letterbox, .{ img.*, python.io, allocator, out, m });
            return moveImageToPython(out) orelse error.OutOfMemory;
        }
    }.apply);
}

// Transform functions
pub const image_resize_doc =
    \\Resize the image to the specified size.
    \\
    \\## Parameters
    \\- `size` (float or tuple[int, int]):
    \\  - If float: scale factor (e.g., 0.5 for half size, 2.0 for double size)
    \\  - If tuple: target dimensions as (rows, cols)
    \\- `method` (`Interpolation`, optional): Interpolation method to use. Default is `Interpolation.BILINEAR`.
;

pub fn image_resize(self_obj: ?*c.PyObject, args: ?*c.PyObject, kwds: ?*c.PyObject) callconv(.c) ?*c.PyObject {
    const self = python.safeCast(ImageObject, self_obj);

    // Parse arguments
    const Params = struct {
        size: ?*c.PyObject,
        method: c_long = 1,
    };
    var params: Params = undefined;
    python.parseArgs(Params, args, kwds, &params) catch return null;

    const shape_or_scale = params.size;
    const method_value = params.method;

    if (shape_or_scale == null) {
        python.setTypeError("size argument", null);
        return null;
    }

    const tag_resize = enum_utils.longToEnum(Interpolation, method_value) catch return null;
    const method = tagToInterpolation(tag_resize);

    // Check if argument is a number (scale) or tuple (dimensions)
    if (c.PyFloat_Check(shape_or_scale) != 0 or c.PyLong_Check(shape_or_scale) != 0) {
        // It's a scale factor
        const scale = c.PyFloat_AsDouble(shape_or_scale);
        if (scale == -1.0 and c.PyErr_Occurred() != null) {
            return null;
        }
        if (!validateF32(scale, "Scale factor")) return null;
        const scale_pos = python.validatePositive(f64, scale, "Scale factor") catch return null;

        const result = image_scale(self, @floatCast(scale_pos), method) catch |err| {
            python.mapZigError(err, "image scale");
            return null;
        };
        return @ptrCast(result);
    } else if (c.PyTuple_Check(shape_or_scale) != 0) {
        const rows_pos, const cols_pos = parseShapeTuple(shape_or_scale, "Size must be a 2-tuple of (rows, cols)") catch return null;
        const result = image_reshape(self, rows_pos, cols_pos, method) catch |err| {
            python.mapZigError(err, "image reshape");
            return null;
        };
        return @ptrCast(result);
    } else {
        python.setTypeError("number or tuple", shape_or_scale);
        return null;
    }
}

pub const image_letterbox_doc =
    \\Resize image to fit within the specified size while preserving aspect ratio.
    \\
    \\The image is scaled to fit within the target dimensions and centered with
    \\black borders (letterboxing) to maintain the original aspect ratio.
    \\
    \\## Parameters
    \\- `size` (int or tuple[int, int]):
    \\  - If int: creates a square output of size x size
    \\  - If tuple: target dimensions as (rows, cols)
    \\- `method` (`Interpolation`, optional): Interpolation method to use. Default is `Interpolation.BILINEAR`.
;

pub fn image_letterbox(self_obj: ?*c.PyObject, args: ?*c.PyObject, kwds: ?*c.PyObject) callconv(.c) ?*c.PyObject {
    const self = python.safeCast(ImageObject, self_obj);

    // Parse arguments
    const Params = struct {
        size: ?*c.PyObject,
        method: c_long = 1,
    };
    var params: Params = undefined;
    python.parseArgs(Params, args, kwds, &params) catch return null;

    const size = params.size;
    const method_value = params.method;

    if (size == null) {
        python.setTypeError("size argument", null);
        return null;
    }

    const tag_letterbox = enum_utils.longToEnum(Interpolation, method_value) catch return null;
    const method = tagToInterpolation(tag_letterbox);

    const rows_pos, const cols_pos = parseSquareOrShape(size, "Size") catch return null;
    const result = image_letterbox_shape(self, rows_pos, cols_pos, method) catch |err| {
        python.mapZigError(err, "letterbox");
        return null;
    };
    return @ptrCast(result);
}

pub const image_rotate_doc =
    \\Rotate the image by the specified angle around its center.
    \\
    \\By default the output grows to fit the entire rotated image without clipping; pass
    \\`expand=False` to keep the input size and clip the corners, like Pillow.
    \\
    \\## Parameters
    \\- `angle` (float): Rotation angle in radians counter-clockwise.
    \\- `method` (`Interpolation`, optional): Interpolation method to use. Default is `Interpolation.BILINEAR`.
    \\- `border` (`BorderMode`, optional): Border handling mode. Default is `BorderMode.ZERO`.
    \\- `expand` (bool, optional): Grow the canvas to fit the rotated content. Default is `True`.
    \\
    \\## Examples
    \\```python
    \\import math
    \\img = Image.load("photo.png")
    \\
    \\# Rotate 45 degrees with default bilinear interpolation and zero padding
    \\rotated = img.rotate(math.radians(45))
    \\
    \\# Rotate 90 degrees with nearest neighbor
    \\rotated = img.rotate(math.radians(90), Interpolation.NEAREST)
    \\
    \\# Rotate with mirror border
    \\rotated = img.rotate(math.radians(45), border=BorderMode.MIRROR)
    \\
    \\# Keep the original size and clip the corners
    \\rotated = img.rotate(math.radians(45), expand=False)
    \\```
;

pub fn image_rotate(self_obj: ?*c.PyObject, args: ?*c.PyObject, kwds: ?*c.PyObject) callconv(.c) ?*c.PyObject {
    const self = python.safeCast(ImageObject, self_obj);
    python.ensureInitialized(self, "py_image", "Image not initialized") catch return null;

    // Parse arguments
    const Params = struct {
        angle: f64,
        method: c_long = 1,
        border: c_long = 0,
        expand: ?*c.PyObject = null,
    };
    var params: Params = undefined;
    python.parseArgs(Params, args, kwds, &params) catch return null;

    const angle = params.angle;
    const output: zignal.image.RotateSize = if (params.expand) |obj| blk: {
        const truth = c.PyObject_IsTrue(obj);
        if (truth < 0) return null;
        break :blk if (truth == 1) .expand else .crop;
    } else .expand;
    const method_value = params.method;
    const border_value = params.border;

    const tag_rotate = enum_utils.longToEnum(Interpolation, method_value) catch return null;
    const method = tagToInterpolation(tag_rotate);

    const border = enum_utils.longToEnum(zignal.image.BorderMode, border_value) catch return null;

    if (!validateF32(angle, "Angle")) return null;

    return self.py_image.?.dispatch(.{ angle, method, border, output }, struct {
        fn apply(img: anytype, a: f64, m: Interpolation, b: zignal.image.BorderMode, o: zignal.image.RotateSize) ?*c.PyObject {
            const out = python.withoutGil(@TypeOf(img.*).rotate, .{ img.*, python.io, allocator, @as(f32, @floatCast(a)), m, b, o }) catch {
                python.setMemoryError("image rotate");
                return null;
            };
            return @ptrCast(moveImageToPython(out) orelse return null);
        }
    }.apply);
}

pub const image_warp_doc =
    \\Apply a geometric transform to the image.
    \\
    \\This method warps an image using a geometric transform (Similarity, Affine, or Projective).
    \\For each pixel in the output image, it applies the transform to find the corresponding
    \\location in the source image and samples using the specified interpolation method.
    \\
    \\## Parameters
    \\- `transform`: A geometric transform object (SimilarityTransform, AffineTransform, or ProjectiveTransform)
    \\- `shape` (optional): Output image shape as (rows, cols) tuple. Defaults to input image shape.
    \\- `method` (optional): Interpolation method. Defaults to Interpolation.BILINEAR.
    \\
    \\## Examples
    \\```python
    \\# Apply similarity transform
    \\from_points = [(0, 0), (100, 0), (100, 100)]
    \\to_points = [(10, 10), (110, 20), (105, 115)]
    \\transform = SimilarityTransform(from_points, to_points)
    \\warped = img.warp(transform)
    \\
    \\# Apply with custom output size and interpolation
    \\warped = img.warp(transform, shape=(512, 512), method=Interpolation.BICUBIC)
    \\```
;

pub fn image_warp(self_obj: ?*c.PyObject, args: ?*c.PyObject, kwds: ?*c.PyObject) callconv(.c) ?*c.PyObject {
    const self = python.safeCast(ImageObject, self_obj);
    python.ensureInitialized(self, "py_image", "Image not initialized") catch return null;

    // Parse arguments
    const Params = struct {
        transform: ?*c.PyObject,
        shape: ?*c.PyObject = null,
        method: c_long = 1,
    };
    var params: Params = undefined;
    python.parseArgs(Params, args, kwds, &params) catch return null;

    const transform_obj = params.transform;
    const shape_obj = params.shape;
    const method_value = params.method;

    const tag_warp = enum_utils.longToEnum(Interpolation, @intCast(method_value)) catch return null;
    const method = tagToInterpolation(tag_warp);

    // Determine output dimensions
    var out_rows = self.py_image.?.rows();
    var out_cols = self.py_image.?.cols();

    if (shape_obj != null and shape_obj != c.Py_None()) {
        out_rows, out_cols = parseShapeTuple(shape_obj, "shape must be a 2-tuple of (rows, cols)") catch return null;
    }

    const TransformKind = enum { similarity, affine, projective };
    const transform_kind: TransformKind = if (c.PyObject_IsInstance(transform_obj, @ptrCast(&transforms.SimilarityTransformType)) > 0)
        .similarity
    else if (c.PyObject_IsInstance(transform_obj, @ptrCast(&transforms.AffineTransformType)) > 0)
        .affine
    else if (c.PyObject_IsInstance(transform_obj, @ptrCast(&transforms.ProjectiveTransformType)) > 0)
        .projective
    else {
        c.PyErr_SetString(c.PyExc_TypeError, "transform must be a SimilarityTransform, AffineTransform, or ProjectiveTransform");
        return null;
    };

    return self.py_image.?.dispatch(.{ transform_obj, transform_kind, method, out_rows, out_cols }, struct {
        fn apply(img: anytype, t_obj: ?*c.PyObject, kind: TransformKind, m: Interpolation, orows: u32, ocols: u32) ?*c.PyObject {
            const warped_img: @TypeOf(img.*) = @TypeOf(img.*).init(allocator, orows, ocols) catch {
                python.setMemoryError("warped image");
                return null;
            };

            switch (kind) {
                .similarity => {
                    const transform: *transforms.SimilarityTransformObject = @ptrCast(t_obj);
                    python.withoutGil(@TypeOf(img.*).warp, .{ img.*, python.io, warped_img, transform.toZig(zignal.geometry.SimilarityTransform, f32), m });
                },
                .affine => {
                    const transform: *transforms.AffineTransformObject = @ptrCast(t_obj);
                    python.withoutGil(@TypeOf(img.*).warp, .{ img.*, python.io, warped_img, transform.toZig(zignal.geometry.AffineTransform, f32), m });
                },
                .projective => {
                    const transform: *transforms.ProjectiveTransformObject = @ptrCast(t_obj);
                    python.withoutGil(@TypeOf(img.*).warp, .{ img.*, python.io, warped_img, transform.toZig(f32), m });
                },
            }

            return @ptrCast(moveImageToPython(warped_img) orelse return null);
        }
    }.apply);
}

pub const image_flip_left_right_doc =
    \\Flip image left-to-right (horizontal mirror).
    \\
    \\Returns a new image that is a horizontal mirror of the original.
    \\```python
    \\flipped = img.flip_left_right()
    \\```
;

fn flipImage(self_obj: ?*c.PyObject, comptime method: []const u8) ?*c.PyObject {
    const pimg = python.unwrap(ImageObject, "py_image", self_obj, "Image") orelse return null;
    return pimg.dispatch(.{}, struct {
        fn apply(img: anytype) ?*c.PyObject {
            const out = @TypeOf(img.*).initLike(allocator, img.*) catch |err| {
                python.mapZigError(err, "flip image");
                return null;
            };
            python.withoutGil(@field(@TypeOf(img.*), method), .{ img.*, python.io, out });
            return @ptrCast(moveImageToPython(out) orelse return null);
        }
    }.apply);
}

pub fn image_flip_left_right(self_obj: ?*c.PyObject, _: ?*c.PyObject) callconv(.c) ?*c.PyObject {
    return flipImage(self_obj, "flipLeftRightInto");
}

pub const image_flip_top_bottom_doc =
    \\Flip image top-to-bottom (vertical mirror).
    \\
    \\Returns a new image that is a vertical mirror of the original.
    \\```python
    \\flipped = img.flip_top_bottom()
    \\```
;

pub fn image_flip_top_bottom(self_obj: ?*c.PyObject, _: ?*c.PyObject) callconv(.c) ?*c.PyObject {
    return flipImage(self_obj, "flipTopBottomInto");
}

pub const image_crop_doc =
    \\Extract a rectangular region from the image.
    \\
    \\Returns a new Image containing the cropped region. Pixels outside the original
    \\image bounds are filled with transparent black (0, 0, 0, 0).
    \\
    \\## Parameters
    \\- `rect` (Rectangle): The rectangular region to extract
    \\
    \\## Examples
    \\```python
    \\img = Image.load("photo.png")
    \\rect = Rectangle(10, 10, 110, 110)  # 100x100 region starting at (10, 10)
    \\cropped = img.crop(rect)
    \\print(cropped.rows, cropped.cols)  # 100 100
    \\```
;

pub fn image_crop(self_obj: ?*c.PyObject, args: ?*c.PyObject, kwds: ?*c.PyObject) callconv(.c) ?*c.PyObject {
    const self = python.safeCast(ImageObject, self_obj);
    python.ensureInitialized(self, "py_image", "Image not initialized") catch return null;

    // Parse Rectangle argument
    const Params = struct {
        rect: ?*c.PyObject,
    };
    var params: Params = undefined;
    python.parseArgs(Params, args, kwds, &params) catch return null;

    // Parse the Rectangle object
    const rect = python.parse(zignal.Rectangle(f32), params.rect) catch return null;

    return self.py_image.?.dispatch(.{rect}, struct {
        fn apply(img: anytype, r: zignal.Rectangle(f32)) ?*c.PyObject {
            const out = python.withoutGil(@TypeOf(img.*).crop, .{ img.*, python.io, allocator, r }) catch |err| {
                python.mapZigError(err, "crop image");
                return null;
            };
            return @ptrCast(moveImageToPython(out) orelse return null);
        }
    }.apply);
}

pub const image_extract_doc =
    \\Extract a rotated rectangular region from the image and resample it.
    \\
    \\Returns a new Image containing the extracted and resampled region.
    \\
    \\## Parameters
    \\- `rect` (Rectangle): The rectangular region to extract (before rotation). Half-open like
    \\  `crop`: `Rectangle(1, 1, 3, 3)` covers pixels 1 and 2 in each direction.
    \\- `angle` (float, optional): Rotation angle in radians (counter-clockwise). Default: 0.0
    \\- `size` (int or tuple[int, int], optional). If not specified, uses the rectangle's dimensions.
    \\  - If int: output is a square of side `size`
    \\  - If tuple: output size as (rows, cols)
    \\- `method` (Interpolation, optional): Interpolation method. Default: BILINEAR
    \\- `border` (BorderMode, optional): Border handling mode. Default: ZERO
    \\
    \\## Examples
    \\```python
    \\import math
    \\img = Image.load("photo.png")
    \\rect = Rectangle(10, 10, 110, 110)
    \\
    \\# Extract without rotation
    \\extracted = img.extract(rect)
    \\
    \\# Extract with 45-degree rotation and zero padding
    \\rotated = img.extract(rect, angle=math.radians(45))
    \\
    \\# Extract with mirror border
    \\rotated = img.extract(rect, angle=math.radians(45), border=BorderMode.MIRROR)
    \\```
;

pub fn image_extract(self_obj: ?*c.PyObject, args: ?*c.PyObject, kwds: ?*c.PyObject) callconv(.c) ?*c.PyObject {
    const self = python.safeCast(ImageObject, self_obj);
    python.ensureInitialized(self, "py_image", "Image not initialized") catch return null;

    // Parse arguments
    const Params = struct {
        rect: ?*c.PyObject,
        angle: f64 = 0.0,
        size: ?*c.PyObject = null,
        method: c_long = 1,
        border: c_long = 0,
    };
    var params: Params = undefined;
    python.parseArgs(Params, args, kwds, &params) catch return null;

    const rect_obj = params.rect;
    const angle = params.angle;
    const size_obj = params.size;
    const method_value = params.method;
    const border_value = params.border;

    // Parse the Rectangle object
    const rect = python.parse(zignal.Rectangle(f32), rect_obj) catch return null;

    const tag_extract = enum_utils.longToEnum(Interpolation, method_value) catch return null;
    const method = tagToInterpolation(tag_extract);

    const border = enum_utils.longToEnum(zignal.image.BorderMode, border_value) catch return null;

    if (!validateF32(angle, "Angle")) return null;

    // Determine output size
    var out_rows: u32 = @round(rect.height());
    var out_cols: u32 = @round(rect.width());

    if (size_obj != null and size_obj != c.Py_None()) {
        out_rows, out_cols = parseSquareOrShape(size_obj, "size") catch return null;
    }

    return self.py_image.?.dispatch(.{ rect, angle, out_rows, out_cols, method, border }, struct {
        fn apply(img: anytype, r: zignal.Rectangle(f32), a: f64, orows: u32, ocols: u32, m: Interpolation, b: zignal.image.BorderMode) ?*c.PyObject {
            const out = @TypeOf(img.*).init(allocator, orows, ocols) catch |err| {
                python.mapZigError(err, "extract image");
                return null;
            };
            python.withoutGil(@TypeOf(img.*).extract, .{ img.*, python.io, out, r, @as(f32, @floatCast(a)), m, b });
            return @ptrCast(moveImageToPython(out) orelse return null);
        }
    }.apply);
}

pub const image_insert_doc =
    \\Insert a source image into this image at a specified rectangle with optional rotation.
    \\
    \\This method modifies the image in-place.
    \\
    \\## Parameters
    \\- `source` (Image): The image to insert
    \\- `rect` (Rectangle): Destination rectangle where the source will be placed (half-open, like `extract`)
    \\- `angle` (float, optional): Rotation angle in radians (counter-clockwise). Default: 0.0
    \\- `method` (Interpolation, optional): Interpolation method. Default: BILINEAR
    \\- `blend_mode` (Blending, optional): Compositing mode for RGBA images. Default: NONE
    \\
    \\## Examples
    \\```python
    \\import math
    \\canvas = Image(500, 500)
    \\logo = Image.load("logo.png")
    \\
    \\# Insert at top-left
    \\rect = Rectangle(10, 10, 110, 110)
    \\canvas.insert(logo, rect)
    \\
    \\# Insert with rotation
    \\rect2 = Rectangle(200, 200, 300, 300)
    \\canvas.insert(logo, rect2, angle=math.radians(45))
    \\```
;

pub fn image_insert(self_obj: ?*c.PyObject, args: ?*c.PyObject, kwds: ?*c.PyObject) callconv(.c) ?*c.PyObject {
    const self = python.safeCast(ImageObject, self_obj);
    python.ensureInitialized(self, "py_image", "Image not initialized") catch return null;

    // Parse arguments
    const Params = struct {
        source: ?*c.PyObject,
        rect: ?*c.PyObject,
        angle: f64 = 0.0,
        method: c_long = 1,
        blend_mode: ?*c.PyObject = null,
    };
    var params: Params = undefined;
    python.parseArgs(Params, args, kwds, &params) catch return null;

    const source_obj = params.source;
    const rect_obj = params.rect;
    const angle = params.angle;
    const method_value = params.method;
    const blend_obj = params.blend_mode;

    // Check if source is an Image object
    if (c.PyObject_IsInstance(source_obj, @ptrCast(ImageType)) <= 0) {
        python.setTypeError("Image object", source_obj);
        return null;
    }

    const source = python.safeCast(ImageObject, source_obj);

    // Parse the Rectangle object
    const rect = python.parse(zignal.Rectangle(f32), rect_obj) catch return null;

    const tag_insert = enum_utils.longToEnum(Interpolation, method_value) catch return null;
    const method = tagToInterpolation(tag_insert);

    const blend_mode = enum_utils.pyToEnumOpt(Blending, blend_obj, .{ .missing = .none, .none = .none }) catch return null;

    if (!validateF32(angle, "Angle")) return null;

    // Variant-aware in-place insert
    const src_pimg = source.py_image orelse {
        python.setTypeError("initialized Image", source_obj);
        return null;
    };
    const angle_f32: f32 = @floatCast(angle);
    switch (self.py_image.?.data) {
        inline else => |*dst, dst_tag| {
            const DstPixel = PyImage.PixelType(dst_tag);
            switch (src_pimg.data) {
                inline else => |src_img, src_tag| {
                    if (src_tag == dst_tag) {
                        python.withoutGil(@TypeOf(dst.*).insert, .{ dst, python.io, src_img, rect, angle_f32, method, blend_mode });
                    } else {
                        var src_converted = python.withoutGil(@TypeOf(src_img).convert, .{ src_img, python.io, allocator, DstPixel }) catch |err| {
                            python.mapZigError(err, "convert image");
                            return null;
                        };
                        defer src_converted.deinit(allocator);
                        python.withoutGil(@TypeOf(dst.*).insert, .{ dst, python.io, src_converted, rect, angle_f32, method, blend_mode });
                    }
                },
            }
        },
    }
    return python.none();
}
