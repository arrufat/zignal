//! Generates the `.pyi` type stubs from the bindings' comptime metadata.

const std = @import("std");
const Io = std.Io;
const zignal = @import("zignal");
const python = @import("python.zig");
const color_registry = @import("color_registry.zig");
const enum_utils = @import("enum_utils.zig");
const stub_metadata = @import("stub_metadata.zig");
const enums = @import("enums.zig");

// Import modules that contain metadata
const image_module = @import("image.zig");
const canvas_module = @import("canvas.zig");
const main_module = @import("main.zig");
const matrix_module = @import("matrix.zig");
const motion_blur_module = @import("motion_blur.zig");
const colormaps_module = @import("colormaps.zig");
const fdm_module = @import("fdm.zig");
const pca_module = @import("pca.zig");
const rectangle_module = @import("rectangle.zig");
const convex_hull_module = @import("convex_hull.zig");
const font_module = @import("font.zig");
const pixel_iter_module = @import("pixel_iterator.zig");
const qrcode_module = @import("qrcode.zig");
const optimization_module = @import("optimization.zig");
const transforms_module = @import("transforms.zig");
const running_stats_module = @import("running_stats.zig");

const GeneratedStub = struct {
    content: std.ArrayList(u8),
    allocator: std.mem.Allocator,

    fn init(gpa: std.mem.Allocator) GeneratedStub {
        return .{
            .allocator = gpa,
            .content = .empty,
        };
    }

    fn deinit(self: *GeneratedStub) void {
        self.content.deinit(self.allocator);
    }

    fn write(self: *GeneratedStub, text: []const u8) !void {
        try self.content.appendSlice(self.allocator, text);
    }

    fn writef(self: *GeneratedStub, comptime fmt: []const u8, args: anytype) !void {
        try self.content.print(self.allocator, fmt, args);
    }
};

/// Single source of truth for class stubs in `_zignal.pyi` and re-exports in `__init__.pyi`.
const ClassStubSpec = struct {
    name: []const u8,
    doc: *const [*c]const u8,
    methods: []const python.MethodWithMetadata = &.{},
    properties: []const python.PropertyWithMetadata = &.{},
    special_methods: ?[]const stub_metadata.MethodInfo = null,
    export_in_init: bool = true,
};

const class_specs = [_]ClassStubSpec{
    .{
        .name = "PixelIterator",
        .doc = &pixel_iter_module.PixelIteratorType.tp_doc,
        .special_methods = &pixel_iter_module.pixel_iterator_special_methods_metadata,
        .export_in_init = false,
    },
    .{
        .name = "Rectangle",
        .doc = &rectangle_module.RectangleType.tp_doc,
        .methods = &rectangle_module.rectangle_methods_metadata,
        .properties = &rectangle_module.rectangle_properties_metadata,
        .special_methods = &rectangle_module.rectangle_special_methods_metadata,
    },
    .{
        .name = "Font",
        .doc = &font_module.FontType.tp_doc,
        .methods = &font_module.font_methods_metadata,
        .properties = &font_module.font_properties_metadata,
    },
    .{
        .name = "MotionBlur",
        .doc = &motion_blur_module.MotionBlurType.tp_doc,
        .methods = &motion_blur_module.motion_blur_methods_metadata,
        .properties = &motion_blur_module.motion_blur_properties_metadata,
        .special_methods = &motion_blur_module.motion_blur_special_methods_metadata,
    },
    .{
        .name = "Colormap",
        .doc = &colormaps_module.ColormapType.tp_doc,
        .methods = &colormaps_module.colormap_methods_metadata,
        .properties = &colormaps_module.colormap_properties_metadata,
        .special_methods = &colormaps_module.colormap_special_methods_metadata,
    },
    .{
        .name = "Assignment",
        .doc = &optimization_module.AssignmentType.tp_doc,
        .properties = &optimization_module.assignment_properties_metadata,
    },
    .{
        .name = "QrDecodeResult",
        .doc = &qrcode_module.QrDecodeResultType.tp_doc,
        .properties = &qrcode_module.qr_decode_result_properties_metadata,
    },
    .{
        .name = "Image",
        .doc = &image_module.ImageType.tp_doc,
        .methods = &image_module.image_methods_metadata,
        .properties = &image_module.image_properties_metadata,
        .special_methods = &image_module.image_special_methods_metadata,
    },
    .{
        .name = "Matrix",
        .doc = &matrix_module.MatrixType.tp_doc,
        .methods = &matrix_module.matrix_methods_metadata,
        .properties = &matrix_module.matrix_properties_metadata,
        .special_methods = &matrix_module.matrix_special_methods_metadata,
    },
    .{
        .name = "Canvas",
        .doc = &canvas_module.CanvasType.tp_doc,
        .methods = &canvas_module.canvas_methods_metadata,
        .properties = &canvas_module.canvas_properties_metadata,
        .special_methods = &canvas_module.canvas_special_methods_metadata,
    },
    .{
        .name = "FeatureDistributionMatching",
        .doc = &fdm_module.FeatureDistributionMatchingType.tp_doc,
        .methods = &fdm_module.fdm_methods_metadata,
        .special_methods = &fdm_module.fdm_special_methods_metadata,
    },
    .{
        .name = "PCA",
        .doc = &pca_module.PCAType.tp_doc,
        .methods = &pca_module.pca_methods_metadata,
        .properties = &pca_module.pca_properties_metadata,
        .special_methods = &pca_module.pca_special_methods_metadata,
    },
    .{
        .name = "RunningStats",
        .doc = &running_stats_module.RunningStatsType.tp_doc,
        .methods = &running_stats_module.running_stats_methods_metadata,
        .properties = &running_stats_module.running_stats_properties_metadata,
        .special_methods = &running_stats_module.running_stats_special_methods_metadata,
    },
    .{
        .name = "ConvexHull",
        .doc = &convex_hull_module.ConvexHullType.tp_doc,
        .methods = &convex_hull_module.convex_hull_methods_metadata,
        .properties = &convex_hull_module.convex_hull_properties_metadata,
        .special_methods = &convex_hull_module.convex_hull_special_methods_metadata,
    },
    .{
        .name = "SimilarityTransform",
        .doc = &transforms_module.SimilarityTransformType.tp_doc,
        .methods = &transforms_module.similarity_methods_metadata,
        .properties = &transforms_module.similarity_properties_metadata,
        .special_methods = &transforms_module.similarity_special_methods_metadata,
    },
    .{
        .name = "AffineTransform",
        .doc = &transforms_module.AffineTransformType.tp_doc,
        .methods = &transforms_module.affine_methods_metadata,
        .properties = &transforms_module.affine_properties_metadata,
        .special_methods = &transforms_module.affine_special_methods_metadata,
    },
    .{
        .name = "ProjectiveTransform",
        .doc = &transforms_module.ProjectiveTransformType.tp_doc,
        .methods = &transforms_module.projective_methods_metadata,
        .properties = &transforms_module.projective_properties_metadata,
        .special_methods = &transforms_module.projective_special_methods_metadata,
    },
};

/// Maps a Zig type to a Python type hint.
fn getPythonType(comptime ZigType: type) []const u8 {
    return switch (ZigType) {
        u8, u16, u32, u64, i8, i16, i32, i64, c_int => "int",
        f16, f32, f64 => "float",
        bool => "bool",
        []const u8, []u8 => "str",
        else => "Any",
    };
}

/// Comptime `|`-joined union of all registered color class names.
const all_color_names_union = blk: {
    var out: []const u8 = "";
    for (color_registry.color_types, 0..) |ColorType, i| {
        if (i > 0) out = out ++ " | ";
        out = out ++ zignal.meta.getGenericBaseName(ColorType);
    }
    break :blk out;
};

/// Writes a complete color class stub.
fn generateColorClass(stub: *GeneratedStub, comptime ColorType: type) !void {
    const class_name = comptime zignal.meta.getGenericBaseName(ColorType);
    const doc_string = color_registry.getDocumentationString(ColorType);
    const type_info = @typeInfo(ColorType).@"struct";

    try stub.writef("\nclass {s}:\n", .{class_name});
    try stub.writef("    \"\"\"{s}\"\"\"\n", .{doc_string});

    // Constructor
    try stub.write("    def __init__(self");
    inline for (type_info.field_names, type_info.field_types) |field_name, field_type| {
        try stub.writef(", {s}: {s}", .{ field_name, getPythonType(field_type) });
    }
    try stub.write(") -> None: ...\n");

    // Properties (getters and setters)
    inline for (type_info.field_names, type_info.field_types) |field_name, field_type| {
        const python_type = getPythonType(field_type);
        try stub.writef("    @property\n    def {s}(self) -> {s}: ...\n", .{ field_name, python_type });
        try stub.writef("    @{s}.setter\n    def {s}(self, value: {s}) -> None: ...\n", .{ field_name, field_name, python_type });
    }

    // to(self, space) accepting a color class
    try stub.writef(
        \\    def to(self, ColorSpace: {s}) -> {s}:
        \\        """Convert to the given color type (pass the class, e.g., zignal.Rgb)."""
        \\        ...
        \\
    , .{ all_color_names_union, all_color_names_union });

    if (@hasDecl(ColorType, "invert")) {
        try stub.writef(
            \\    def invert(self) -> {s}:
            \\        """Return a new color with inverted components while preserving alpha (if present)."""
            \\        ...
            \\
        , .{class_name});
    }

    if (@hasDecl(ColorType, "luma")) {
        try stub.write(
            \\    def luma(self) -> float:
            \\        """Calculate the perceptual luminance (0.0 to 1.0) using ITU-R BT.709 coefficients."""
            \\        ...
            \\
        );
    }

    if (@hasDecl(ColorType, "apcaContrast")) {
        try stub.write(
            \\    def apca_contrast(self, background: Color) -> float:
            \\        """APCA lightness contrast (Lc) of this color as text on `background`: positive for dark on light."""
            \\        ...
            \\
        );
    }

    if (@hasDecl(ColorType, "wcagContrast")) {
        try stub.write(
            \\    def wcag_contrast(self, other: Color) -> float:
            \\        """WCAG 2 contrast ratio between this color and `other`, from 1 to 21."""
            \\        ...
            \\
        );
    }

    if (@hasDecl(ColorType, "hex")) {
        try stub.write(
            \\    def hex(self) -> int:
            \\        """Return the hexadecimal representation of the color (e.g., 0xRRGGBB or 0xRRGGBBAA)."""
            \\        ...
            \\
        );
    }

    if (@hasDecl(ColorType, "initHex")) {
        try stub.writef(
            \\    @staticmethod
            \\    def from_hex(hex_code: int) -> {s}:
            \\        """Create a color from a hexadecimal value (e.g., 0xRRGGBB or 0xRRGGBBAA)."""
            \\        ...
            \\
        , .{class_name});
    }

    if (@hasDecl(ColorType, "withAlpha")) {
        try stub.write(
            \\    def with_alpha(self, alpha: int | float) -> Rgba:
            \\        """Return a new Rgba color with the specified alpha channel value."""
            \\        ...
            \\
        );
    }

    if (@hasDecl(ColorType, "blend")) {
        try stub.writef(
            \\    def blend(self, overlay: Rgba | tuple[int, int, int, int], mode: Blending = Blending.NORMAL) -> {s}:
            \\        """Blend with `overlay` (tuple interpreted as RGBA) using the specified `mode`."""
            \\        ...
            \\
        , .{class_name});
    }

    if (@hasDecl(ColorType, "composite")) {
        try stub.writef(
            \\    def composite(self, overlay: Rgba | tuple[int, int, int, int], op: Compositing = Compositing.SRC_OVER) -> {s}:
            \\        """Composite `overlay` (tuple interpreted as RGBA) onto this color with the Porter-Duff `op`."""
            \\        ...
            \\
        , .{class_name});
    }

    try stub.write("    def __repr__(self) -> str: ...\n");
    try stub.write("    def __str__(self) -> str: ...\n");
    try stub.write("    __hash__ = None\n");
}

fn writeMethodStub(stub: *GeneratedStub, method: stub_metadata.MethodInfo) !void {
    if (method.is_classmethod) {
        try stub.write("    @classmethod\n");
    } else if (method.is_staticmethod) {
        try stub.write("    @staticmethod\n");
    }

    try stub.writef("    def {s}({s}) -> {s}:", .{
        method.name,
        method.params,
        method.returns,
    });

    if (method.doc) |doc| {
        try stub.writef("\n        \"\"\"{s}\"\"\"\n        ...\n", .{doc});
    } else {
        try stub.write(" ...\n");
    }
}

/// Writes a class stub from its metadata.
fn generateClassFromMetadata(stub: *GeneratedStub, class_info: stub_metadata.ClassInfo) !void {
    try stub.writef("\nclass {s}:\n", .{class_info.name});
    try stub.writef("    \"\"\"{s}\n    \"\"\"\n", .{class_info.doc});

    for (class_info.methods) |method| {
        try writeMethodStub(stub, method);
    }

    for (class_info.properties) |prop| {
        try stub.writef("    @property\n    def {s}(self) -> {s}: ...\n", .{ prop.name, prop.type });
        if (!prop.readonly) {
            try stub.writef("    @{s}.setter\n    def {s}(self, value: {s}) -> None: ...\n", .{ prop.name, prop.name, prop.type });
        }
    }

    if (class_info.special_methods) |special_methods| {
        for (special_methods) |method| {
            try writeMethodStub(stub, method);
        }
    }
}

/// Writes an IntEnum stub from Zig type metadata.
fn generateEnumFromMetadata(stub: *GeneratedStub, enum_info: stub_metadata.EnumInfo) !void {
    const enum_type_info = enum_utils.getEnumInfo(enum_info.zig_type);

    try stub.writef("\nclass {s}({s}):\n", .{ enum_info.name, enum_info.base });
    try stub.writef("    \"\"\"{s}\"\"\"\n", .{enum_info.doc});

    inline for (enum_type_info.field_names, enum_type_info.field_values) |field_name, field_value| {
        var uppercase_name: [128]u8 = undefined;
        const name_len = field_name.len;
        if (name_len > uppercase_name.len) {
            return error.NameTooLong;
        }
        _ = std.ascii.upperString(uppercase_name[0..name_len], field_name);

        try stub.writef("    {s} = {d}\n", .{ uppercase_name[0..name_len], field_value });

        if (enum_info.value_docs) |docs| {
            for (docs) |doc| {
                if (std.mem.eql(u8, doc.name, uppercase_name[0..name_len])) {
                    try stub.writef("    \"\"\"{s}\"\"\"", .{doc.doc});
                    break;
                }
            }
        }

        try stub.write("\n");
    }
}

/// Writes module-level function stubs from metadata.
fn generateModuleFunctionsFromMetadata(stub: *GeneratedStub, functions: []const stub_metadata.FunctionInfo) !void {
    for (functions) |func| {
        try stub.writef("\ndef {s}({s}) -> {s}:\n", .{ func.name, func.params, func.returns });
        try stub.writef("    \"\"\"{s}\"\"\"\n", .{func.doc});
        try stub.write("    ...\n");
    }
}

/// Writes the complete `_zignal.pyi` stub file.
fn generateStubFile(gpa: std.mem.Allocator) ![]u8 {
    var stub = GeneratedStub.init(gpa);
    defer stub.deinit();

    try stub.write(
        \\# Auto-generated Python type stubs for zignal
        \\# Generated from Zig source code using compile-time reflection
        \\# Do not modify manually - regenerate using: zig build stubs
        \\
        \\from __future__ import annotations
        \\
        \\from enum import IntEnum
        \\from typing import Callable, Iterable, Literal, Sequence, TypeAlias
        \\
        \\import numpy as np
        \\from numpy.typing import NDArray
        \\
        \\# Type aliases for common patterns
        \\Point: TypeAlias = tuple[float, float]
        \\Size: TypeAlias = tuple[int, int]
        \\RgbTuple: TypeAlias = tuple[int, int, int]
        \\RgbaTuple: TypeAlias = tuple[int, int, int, int]
        \\
        \\
    );

    inline for (enums.registry) |entry| {
        try generateEnumFromMetadata(&stub, .{
            .name = comptime enums.pythonName(entry.type),
            .base = "IntEnum",
            .doc = entry.doc,
            .zig_type = entry.type,
            .value_docs = entry.values,
        });
    }

    inline for (color_registry.color_types) |ColorType| {
        try generateColorClass(&stub, ColorType);
    }

    try stub.writef("\n# Union type for any color value\nColor: TypeAlias = int | RgbTuple | RgbaTuple | {s}\n", .{all_color_names_union});

    inline for (class_specs) |spec| {
        const methods = stub_metadata.extractMethodInfo(spec.methods);
        const properties = stub_metadata.extractPropertyInfo(spec.properties);
        try generateClassFromMetadata(&stub, .{
            .name = spec.name,
            .doc = std.mem.span(spec.doc.*),
            .methods = &methods,
            .properties = &properties,
            .special_methods = spec.special_methods,
        });
    }

    const module_functions = stub_metadata.extractFunctionInfo(&main_module.module_functions_metadata);
    try generateModuleFunctionsFromMetadata(&stub, &module_functions);

    try stub.write("\n__version__: str\n");
    try stub.write("__all__: list[str]\n");

    return try stub.content.toOwnedSlice(gpa);
}

/// Writes the `__init__.pyi` stub for the package.
fn generateInitStub(gpa: std.mem.Allocator) ![]u8 {
    var stub = GeneratedStub.init(gpa);
    defer stub.deinit();

    try stub.write(
        \\# Type stubs for zignal package
        \\# This file helps LSPs understand the module structure
        \\# ruff: noqa: I001
        \\
        \\from __future__ import annotations
        \\
        \\# Re-export all types from _zignal
        \\from ._zignal import (
        \\
    );

    inline for (color_registry.color_types) |ColorType| {
        const class_name = comptime zignal.meta.getGenericBaseName(ColorType);
        try stub.writef("    {s} as {s},\n", .{ class_name, class_name });
    }

    inline for (enums.registry) |entry| {
        const name = comptime enums.pythonName(entry.type);
        try stub.writef("    {s} as {s},\n", .{ name, name });
    }

    inline for (class_specs) |spec| {
        if (spec.export_in_init) {
            try stub.writef("    {s} as {s},\n", .{ spec.name, spec.name });
        }
    }

    inline for (main_module.module_functions_metadata) |func| {
        try stub.writef("    {s} as {s},\n", .{ func.name, func.name });
    }

    try stub.write(
        \\    # Type aliases
        \\    Point as Point,
        \\    Size as Size,
        \\    RgbTuple as RgbTuple,
        \\    RgbaTuple as RgbaTuple,
        \\    Color as Color,
        \\)
        \\
        \\__version__: str
        \\__all__: list[str]
        \\
    );

    return try stub.content.toOwnedSlice(gpa);
}

/// Generates and writes both stub files.
pub fn main() !void {
    const allocator = python.allocator;
    const io = python.io;

    const main_stub_content = try generateStubFile(allocator);
    defer allocator.free(main_stub_content);

    const init_stub_content = try generateInitStub(allocator);
    defer allocator.free(init_stub_content);

    {
        const file = try Io.Dir.cwd().createFile(io, "_zignal.pyi", .{});
        defer file.close(io);
        try file.writeStreamingAll(io, main_stub_content);
    }

    {
        const file = try Io.Dir.cwd().createFile(io, "__init__.pyi", .{});
        defer file.close(io);
        try file.writeStreamingAll(io, init_stub_content);
    }

    std.debug.print("Generated stub files:\n", .{});
    std.debug.print("  _zignal.pyi: {} bytes\n", .{main_stub_content.len});
    std.debug.print("  __init__.pyi: {} bytes\n", .{init_stub_content.len});
}
