//! Python SimilarityTransform, AffineTransform, and ProjectiveTransform types.

const std = @import("std");

const zignal = @import("zignal");
const SimilarityTransform = zignal.geometry.SimilarityTransform;
const AffineTransform = zignal.geometry.AffineTransform;
const ProjectiveTransform = zignal.geometry.ProjectiveTransform;

const python = @import("python.zig");
const c = python.c;
const allocator = python.allocator;
const stub_metadata = @import("stub_metadata.zig");

const Linear2DTransformObject = extern struct {
    ob_base: c.PyObject,
    /// 2x2 linear part.
    matrix: [2][2]f64,
    /// Translation vector.
    bias: [2]f64,

    pub fn toZig(self: *const @This(), comptime Transform: fn (type) type, comptime T: type) Transform(T) {
        return .{
            .matrix = .init(.{
                .{ @floatCast(self.matrix[0][0]), @floatCast(self.matrix[0][1]) },
                .{ @floatCast(self.matrix[1][0]), @floatCast(self.matrix[1][1]) },
            }),
            .bias = .init(.{
                .{@floatCast(self.bias[0])},
                .{@floatCast(self.bias[1])},
            }),
        };
    }
};

pub const SimilarityTransformObject = Linear2DTransformObject;
pub const AffineTransformObject = Linear2DTransformObject;

inline fn applyLinear2D(self: *const Linear2DTransformObject, x: f64, y: f64) [2]f64 {
    return .{
        self.matrix[0][0] * x + self.matrix[0][1] * y + self.bias[0],
        self.matrix[1][0] * x + self.matrix[1][1] * y + self.bias[1],
    };
}

fn Linear2DTransformBinding(comptime kind: enum { similarity, affine }) type {
    const class_name = if (kind == .similarity) "SimilarityTransform" else "AffineTransform";
    const label = if (kind == .similarity) "similarity" else "affine";
    const min_points: usize = if (kind == .similarity) 2 else 3;
    const ZigTransform = if (kind == .similarity) SimilarityTransform else AffineTransform;

    return struct {
        fn new(type_obj: ?*c.PyTypeObject, _: ?*c.PyObject, _: ?*c.PyObject) callconv(.c) ?*c.PyObject {
            const self: ?*Linear2DTransformObject = @ptrCast(c.PyType_GenericAlloc(type_obj, 0));
            if (self) |obj| {
                obj.matrix = .{ .{ 1.0, 0.0 }, .{ 0.0, 1.0 } };
                obj.bias = .{ 0.0, 0.0 };
            }
            return @ptrCast(self);
        }

        fn init(self_obj: ?*c.PyObject, args: ?*c.PyObject, kwds: ?*c.PyObject) callconv(.c) c_int {
            const self = python.safeCast(Linear2DTransformObject, self_obj);
            const Params = struct { from_points: ?*c.PyObject, to_points: ?*c.PyObject };
            var params: Params = undefined;
            python.parseArgs(Params, args, kwds, &params) catch return -1;

            var pairs = python.parsePointPairs(
                f64,
                params.from_points,
                params.to_points,
                min_points,
                std.fmt.comptimePrint("Need at least {d} point correspondences for {s} transform", .{ min_points, label }),
            ) catch return -1;
            defer pairs.deinit();

            const transform = (if (kind == .similarity)
                ZigTransform(f64).init(pairs.from_points, pairs.to_points)
            else
                ZigTransform(f64).init(allocator, pairs.from_points, pairs.to_points)) catch |err| {
                const any_err: anyerror = err;
                switch (any_err) {
                    error.OutOfMemory => python.setMemoryError(label ++ " transform"),
                    error.DimensionMismatch => python.setValueError("Point arrays must be 2D coordinates", .{}),
                    error.NotConverged => python.setValueError("SVD failed to converge; cannot fit " ++ label ++ " transform", .{}),
                    error.Singular, error.RankDeficient => python.setValueError("Point correspondences are rank deficient; cannot fit " ++ label ++ " transform", .{}),
                    else => python.setRuntimeError("Failed to compute " ++ label ++ " transform: {s}", .{@errorName(any_err)}),
                }
                return -1;
            };

            inline for (0..2) |i| {
                inline for (0..2) |j| {
                    self.matrix[i][j] = transform.matrix.at(i, j).*;
                }
                self.bias[i] = transform.bias.at(i, 0).*;
            }
            return 0;
        }

        fn project(self_obj: ?*c.PyObject, args: ?*c.PyObject, kwds: ?*c.PyObject) callconv(.c) ?*c.PyObject {
            const self = python.safeCast(Linear2DTransformObject, self_obj);
            const Params = struct { points: ?*c.PyObject };
            var params: Params = undefined;
            python.parseArgs(Params, args, kwds, &params) catch return null;
            return python.projectPoints2D(params.points, self, applyLinear2D);
        }

        fn repr(self_obj: ?*c.PyObject) callconv(.c) ?*c.PyObject {
            const self = python.safeCast(Linear2DTransformObject, self_obj);
            var buffer: [512]u8 = undefined;
            const str = std.mem.printSentinel(
                &buffer,
                class_name ++ "(matrix=[[{d:.6}, {d:.6}], [{d:.6}, {d:.6}]], bias=({d:.6}, {d:.6}))",
                .{ self.matrix[0][0], self.matrix[0][1], self.matrix[1][0], self.matrix[1][1], self.bias[0], self.bias[1] },
                0,
            ) catch return null;
            return python.create(str);
        }

        pub const properties_metadata = [_]python.PropertyWithMetadata{
            .{
                .name = "matrix",
                .get = python.getterMatrixNested(Linear2DTransformObject, "matrix", 2, 2),
                .set = null,
                .type = "list[list[float]]",
                .doc = "2x2 transformation matrix",
            },
            .{
                .name = "bias",
                .get = python.getterTuple2FromArrayField(Linear2DTransformObject, "bias", 0, 1),
                .set = null,
                .type = "tuple[float, float]",
                .doc = "Translation vector (x, y)",
            },
        };

        pub const methods_metadata = [_]python.MethodWithMetadata{
            .{
                .name = "project",
                .meth = @ptrCast(&project),
                .flags = c.METH_VARARGS | c.METH_KEYWORDS,
                .params = "self, points: tuple[float, float] | list[tuple[float, float]]",
                .returns = "tuple[float, float] | list[tuple[float, float]]",
                .doc = "Transform point(s). Returns same type as input.",
            },
        };

        pub const special_methods_metadata = [_]stub_metadata.MethodInfo{
            .{
                .name = "__init__",
                .params = "self, from_points: list[tuple[float, float]], to_points: list[tuple[float, float]]",
                .returns = "None",
                .doc = "Create " ++ label ++ " transform from point correspondences.",
            },
        };
    };
}

const SimilarityBinding = Linear2DTransformBinding(.similarity);
const AffineBinding = Linear2DTransformBinding(.affine);

pub const similarity_properties_metadata = SimilarityBinding.properties_metadata;
pub const similarity_methods_metadata = SimilarityBinding.methods_metadata;
pub const similarity_special_methods_metadata = SimilarityBinding.special_methods_metadata;
var similarity_methods = python.toPyMethodDefArray(&similarity_methods_metadata);
var similarity_getset = python.toPyGetSetDefArray(&similarity_properties_metadata);

pub var SimilarityTransformType = python.buildTypeObject(.{
    .name = "zignal.SimilarityTransform",
    .basicsize = @sizeOf(Linear2DTransformObject),
    .doc =
    \\Similarity transform (rotation + uniform scale + translation).
    \\Raises ValueError when the point correspondences are rank deficient or the fit fails to converge.
    ,
    .methods = @ptrCast(&similarity_methods),
    .getset = @ptrCast(&similarity_getset),
    .new = SimilarityBinding.new,
    .init = SimilarityBinding.init,
    .dealloc = python.genericDealloc(Linear2DTransformObject, null),
    .repr = SimilarityBinding.repr,
});

pub const affine_properties_metadata = AffineBinding.properties_metadata;
pub const affine_methods_metadata = AffineBinding.methods_metadata;
pub const affine_special_methods_metadata = AffineBinding.special_methods_metadata;
var affine_methods = python.toPyMethodDefArray(&affine_methods_metadata);
var affine_getset = python.toPyGetSetDefArray(&affine_properties_metadata);

pub var AffineTransformType = python.buildTypeObject(.{
    .name = "zignal.AffineTransform",
    .basicsize = @sizeOf(Linear2DTransformObject),
    .doc =
    \\Affine transform (general 2D linear transform).
    \\Raises ValueError when correspondences are rank deficient or the fit fails to converge.
    ,
    .methods = @ptrCast(&affine_methods),
    .getset = @ptrCast(&affine_getset),
    .new = AffineBinding.new,
    .init = AffineBinding.init,
    .dealloc = python.genericDealloc(Linear2DTransformObject, null),
    .repr = AffineBinding.repr,
});

// ============================================================================
// PROJECTIVE TRANSFORM
// ============================================================================

pub const ProjectiveTransformObject = extern struct {
    ob_base: c.PyObject,
    /// 3x3 homogeneous matrix.
    matrix: [3][3]f64,

    pub fn toZig(self: *const @This(), comptime T: type) ProjectiveTransform(T) {
        return .{
            .matrix = .init(.{
                .{ @floatCast(self.matrix[0][0]), @floatCast(self.matrix[0][1]), @floatCast(self.matrix[0][2]) },
                .{ @floatCast(self.matrix[1][0]), @floatCast(self.matrix[1][1]), @floatCast(self.matrix[1][2]) },
                .{ @floatCast(self.matrix[2][0]), @floatCast(self.matrix[2][1]), @floatCast(self.matrix[2][2]) },
            }),
        };
    }
};

fn projective_new(type_obj: ?*c.PyTypeObject, _: ?*c.PyObject, _: ?*c.PyObject) callconv(.c) ?*c.PyObject {
    const self: ?*ProjectiveTransformObject = @ptrCast(c.PyType_GenericAlloc(type_obj, 0));
    if (self) |obj| {
        obj.matrix = .{
            .{ 1.0, 0.0, 0.0 },
            .{ 0.0, 1.0, 0.0 },
            .{ 0.0, 0.0, 1.0 },
        };
    }
    return @ptrCast(self);
}

fn projective_init(self_obj: ?*c.PyObject, args: ?*c.PyObject, kwds: ?*c.PyObject) callconv(.c) c_int {
    const self = python.safeCast(ProjectiveTransformObject, self_obj);
    const Params = struct { from_points: ?*c.PyObject, to_points: ?*c.PyObject };
    var params: Params = undefined;
    python.parseArgs(Params, args, kwds, &params) catch return -1;

    var pairs = python.parsePointPairs(
        f64,
        params.from_points,
        params.to_points,
        4,
        "Need at least 4 point correspondences for projective transform",
    ) catch return -1;
    defer pairs.deinit();

    const transform = ProjectiveTransform(f64).init(pairs.from_points, pairs.to_points) catch |err| {
        switch (err) {
            error.NotConverged => python.setValueError("SVD failed to converge; cannot fit projective transform", .{}),
            error.RankDeficient => python.setValueError("Point correspondences are rank deficient; cannot fit projective transform", .{}),
        }
        return -1;
    };

    for (0..3) |i| {
        for (0..3) |j| {
            self.matrix[i][j] = transform.matrix.at(i, j).*;
        }
    }
    return 0;
}

fn projective_project(self_obj: ?*c.PyObject, args: ?*c.PyObject, kwds: ?*c.PyObject) callconv(.c) ?*c.PyObject {
    const self = python.safeCast(ProjectiveTransformObject, self_obj);
    const Params = struct { points: ?*c.PyObject };
    var params: Params = undefined;
    python.parseArgs(Params, args, kwds, &params) catch return null;
    return python.projectPoints2D(params.points, self, applyProjective);
}

fn applyProjective(self: *ProjectiveTransformObject, x: f64, y: f64) [2]f64 {
    const new_x = self.matrix[0][0] * x + self.matrix[0][1] * y + self.matrix[0][2];
    const new_y = self.matrix[1][0] * x + self.matrix[1][1] * y + self.matrix[1][2];
    const w = self.matrix[2][0] * x + self.matrix[2][1] * y + self.matrix[2][2];

    if (w == 0) {
        const inf = std.math.inf(f64);
        return .{
            std.math.copysign(inf, new_x),
            std.math.copysign(inf, new_y),
        };
    }
    return .{ new_x / w, new_y / w };
}

fn projective_inverse(self_obj: ?*c.PyObject, _: ?*c.PyObject) callconv(.c) ?*c.PyObject {
    const self = python.safeCast(ProjectiveTransformObject, self_obj);
    const inverse_transform = self.toZig(f64).inv() orelse return python.none();

    const py_obj = c.PyType_GenericAlloc(@ptrCast(&ProjectiveTransformType), 0) orelse return null;
    const result = python.safeCast(ProjectiveTransformObject, py_obj);
    for (0..3) |i| {
        for (0..3) |j| {
            result.matrix[i][j] = inverse_transform.matrix.at(i, j).*;
        }
    }
    return py_obj;
}

fn projective_repr(self_obj: ?*c.PyObject) callconv(.c) ?*c.PyObject {
    const self = python.safeCast(ProjectiveTransformObject, self_obj);
    var buffer: [1024]u8 = undefined;
    const str = std.mem.printSentinel(
        &buffer,
        "ProjectiveTransform(matrix=[[{d:.6}, {d:.6}, {d:.6}], [{d:.6}, {d:.6}, {d:.6}], [{d:.6}, {d:.6}, {d:.6}]])",
        .{ self.matrix[0][0], self.matrix[0][1], self.matrix[0][2], self.matrix[1][0], self.matrix[1][1], self.matrix[1][2], self.matrix[2][0], self.matrix[2][1], self.matrix[2][2] },
        0,
    ) catch return null;
    return python.create(str);
}

pub const projective_properties_metadata = [_]python.PropertyWithMetadata{
    .{
        .name = "matrix",
        .get = python.getterMatrixNested(ProjectiveTransformObject, "matrix", 3, 3),
        .set = null,
        .type = "list[list[float]]",
        .doc = "3x3 homogeneous transformation matrix",
    },
};

pub const projective_methods_metadata = [_]python.MethodWithMetadata{
    .{
        .name = "project",
        .meth = @ptrCast(&projective_project),
        .flags = c.METH_VARARGS | c.METH_KEYWORDS,
        .params = "self, points: tuple[float, float] | list[tuple[float, float]]",
        .returns = "tuple[float, float] | list[tuple[float, float]]",
        .doc = "Transform point(s). Returns same type as input.",
    },
    .{
        .name = "inv",
        .meth = @ptrCast(&projective_inverse),
        .flags = c.METH_NOARGS,
        .params = "self",
        .returns = "ProjectiveTransform | None",
        .doc = "Get inverse transform, or None if not invertible.",
    },
};

pub const projective_special_methods_metadata = [_]stub_metadata.MethodInfo{
    .{
        .name = "__init__",
        .params = "self, from_points: list[tuple[float, float]], to_points: list[tuple[float, float]]",
        .returns = "None",
        .doc = "Create projective transform from point correspondences.",
    },
};

var projective_methods = python.toPyMethodDefArray(&projective_methods_metadata);
var projective_getset = python.toPyGetSetDefArray(&projective_properties_metadata);

pub var ProjectiveTransformType = python.buildTypeObject(.{
    .name = "zignal.ProjectiveTransform",
    .basicsize = @sizeOf(ProjectiveTransformObject),
    .doc =
    \\Projective transform (homography/perspective transform).
    \\Raises ValueError when correspondences are rank deficient or the fit fails to converge.
    ,
    .methods = @ptrCast(&projective_methods),
    .getset = @ptrCast(&projective_getset),
    .new = projective_new,
    .init = projective_init,
    .dealloc = python.genericDealloc(ProjectiveTransformObject, null),
    .repr = projective_repr,
});
