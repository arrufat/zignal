//! Binary image methods: thresholding and morphology.

const std = @import("std");
const zignal = @import("zignal");
const Image = zignal.Image;
const BinaryKernel = zignal.image.BinaryKernel;

const python = @import("../python.zig");
const allocator = python.allocator;
const c = python.c;

const ImageObject = @import("../image.zig").ImageObject;
const PyImage = @import("../PyImage.zig");
const moveImageToPython = @import("../image.zig").moveImageToPython;

const GrayscaleHandle = union(enum) {
    borrowed: Image(u8),
    owned: Image(u8),

    fn image(self: GrayscaleHandle) Image(u8) {
        return switch (self) {
            inline else => |img| img,
        };
    }

    fn deinit(self: *GrayscaleHandle) void {
        switch (self.*) {
            .owned => |*img| img.deinit(allocator),
            .borrowed => {},
        }
    }
};

fn prepareGrayscale(pimg: *PyImage) ?GrayscaleHandle {
    return switch (pimg.data) {
        .gray => |img| .{ .borrowed = img },
        inline .rgb, .rgba => |img| .{
            .owned = python.withoutGil(@TypeOf(img).convert, .{ img, python.io, allocator, u8 }) catch {
                python.setMemoryError("image conversion");
                return null;
            },
        },
    };
}

fn squareKernel(kernel_size: usize) ?struct {
    storage: []u8,
    kernel: BinaryKernel,
} {
    if (kernel_size == 0 or kernel_size % 2 == 0) {
        python.setValueError("kernel_size must be a positive odd integer", .{});
        return null;
    }
    const data = allocator.alloc(u8, kernel_size * kernel_size) catch {
        python.setMemoryError("kernel allocation");
        return null;
    };
    @memset(data, 1);
    const kernel = BinaryKernel.init(kernel_size, kernel_size, data) catch {
        allocator.free(data);
        python.setValueError("kernel_size must be a positive odd integer", .{});
        return null;
    };
    return .{ .storage = data, .kernel = kernel };
}

pub const image_threshold_otsu_doc =
    \\Binarize the image using Otsu's method.
    \\
    \\The input is converted to grayscale if needed. Returns a tuple containing the
    \\binary image (0 or 255 values) and the threshold chosen by the algorithm.
    \\
    \\## Returns
    \\- `tuple[Image, int]`: (binary image, threshold)
    \\
    \\## Examples
    \\```python
    \\binary, threshold = img.threshold_otsu()
    \\print(threshold)
    \\```
;

pub fn image_threshold_otsu(self_obj: ?*c.PyObject, _: ?*c.PyObject) callconv(.c) ?*c.PyObject {
    const pimg = python.unwrap(ImageObject, "py_image", self_obj, "Image") orelse return null;
    var handle = prepareGrayscale(pimg) orelse return null;
    defer handle.deinit();

    const src = handle.image();
    var out = Image(u8).initLike(allocator, src) catch {
        python.setMemoryError("threshold operation");
        return null;
    };
    const threshold = python.withoutGil(Image(u8).thresholdOtsu, .{ src, allocator, out }) catch {
        out.deinit(allocator);
        python.setMemoryError("threshold operation");
        return null;
    };

    const binary_obj = moveImageToPython(out) orelse return null;
    const tuple = c.Py_BuildValue("(Ni)", @as(*c.PyObject, @ptrCast(binary_obj)), @as(c_int, threshold));
    return tuple;
}

pub const image_threshold_adaptive_mean_doc =
    \\Adaptive mean thresholding producing a binary image.
    \\
    \\Pixels are compared to the mean of a local window (square of size `2*radius+1`).
    \\Values greater than `mean - c` become 255, others become 0.
    \\
    \\## Parameters
    \\- `radius` (int, optional): Neighborhood radius. Must be > 0. Default: 6.
    \\- `c` (float, optional): Subtracted constant. Default: 5.0.
    \\
    \\## Returns
    \\- `Image`: Binary image with values 0 or 255.
;

pub fn image_threshold_adaptive_mean(self_obj: ?*c.PyObject, args: ?*c.PyObject, kwds: ?*c.PyObject) callconv(.c) ?*c.PyObject {
    const pimg = python.unwrap(ImageObject, "py_image", self_obj, "Image") orelse return null;

    const Params = struct {
        radius: c_long = 6,
        c: f64 = 5.0,
    };
    var params: Params = undefined;
    python.parseArgs(Params, args, kwds, &params) catch return null;

    if (!std.math.isFinite(params.c)) {
        python.setValueError("c must be finite", .{});
        return null;
    }
    const radius = python.validatePositive(usize, params.radius, "radius") catch return null;

    var handle = prepareGrayscale(pimg) orelse return null;
    defer handle.deinit();

    const src = handle.image();
    var out = Image(u8).initLike(allocator, src) catch {
        python.setMemoryError("adaptive threshold operation");
        return null;
    };
    python.withoutGil(Image(u8).thresholdAdaptiveMean, .{ src, allocator, out, radius, @as(f32, @floatCast(params.c)) }) catch |err| {
        out.deinit(allocator);
        switch (err) {
            error.InvalidRadius => python.setValueError("radius must be > 0", .{}),
            else => python.setMemoryError("threshold operation"),
        }
        return null;
    };

    return @ptrCast(moveImageToPython(out) orelse return null);
}

fn morphologyMethod(comptime op: enum { dilate, erode, open, close }) fn (?*c.PyObject, ?*c.PyObject, ?*c.PyObject) callconv(.c) ?*c.PyObject {
    return struct {
        fn call(self_obj: ?*c.PyObject, args: ?*c.PyObject, kwds: ?*c.PyObject) callconv(.c) ?*c.PyObject {
            const pimg = python.unwrap(ImageObject, "py_image", self_obj, "Image") orelse return null;

            const Params = struct {
                kernel_size: c_long = 3,
                iterations: c_long = 1,
            };
            var params: Params = undefined;
            python.parseArgs(Params, args, kwds, &params) catch return null;

            const kernel_size = python.validatePositive(usize, params.kernel_size, "kernel_size") catch return null;
            const iterations = python.validateNonNegative(usize, params.iterations, "iterations") catch return null;

            const kernel_bundle = squareKernel(kernel_size) orelse return null;
            defer allocator.free(kernel_bundle.storage);

            var handle = prepareGrayscale(pimg) orelse return null;
            defer handle.deinit();

            const src = handle.image();
            var out = Image(u8).initLike(allocator, src) catch {
                python.setMemoryError("morphological operation");
                return null;
            };
            const method = switch (op) {
                .dilate => Image(u8).dilateBinary,
                .erode => Image(u8).erodeBinary,
                .open => Image(u8).openBinary,
                .close => Image(u8).closeBinary,
            };
            python.withoutGil(method, .{ src, allocator, out, kernel_bundle.kernel, iterations }) catch {
                out.deinit(allocator);
                python.setMemoryError("morphological operation");
                return null;
            };

            return @ptrCast(moveImageToPython(out) orelse return null);
        }
    }.call;
}

pub const image_dilate_binary_doc =
    \\Dilate a binary image using a square structuring element.
    \\
    \\## Parameters
    \\- `kernel_size` (int, optional): Side length of the square element (odd, >= 1). Default: 3.
    \\- `iterations` (int, optional): Number of passes. Default: 1.
    \\
    \\## Returns
    \\- `Image`: Dilated binary image.
;

pub const image_dilate_binary = morphologyMethod(.dilate);

pub const image_erode_binary_doc =
    \\Erode a binary image using a square structuring element.
    \\
    \\Same parameters as `dilate_binary`.
;

pub const image_erode_binary = morphologyMethod(.erode);

pub const image_open_binary_doc =
    \\Perform binary opening (erosion followed by dilation).
    \\
    \\Useful for removing isolated noise while preserving overall shapes.
;

pub const image_open_binary = morphologyMethod(.open);

pub const image_close_binary_doc =
    \\Perform binary closing (dilation followed by erosion).
    \\
    \\Useful for filling small holes and connecting nearby components.
;

pub const image_close_binary = morphologyMethod(.close);
