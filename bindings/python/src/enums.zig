//! Every enum the module exports. `main.zig` registers them at import and
//! `generate_stubs.zig` writes their stub classes and re-exports from the same
//! table, so an enum cannot exist in one and be missing from the other.

const zignal = @import("zignal");

const stub_metadata = @import("stub_metadata.zig");
const canvas = @import("canvas.zig");
const image = @import("image.zig");
const optimization = @import("optimization.zig");
const qrcode = @import("qrcode.zig");

const border_mode_doc =
    \\Border handling strategies used by convolution and order-statistic filters.
    \\
    \\- `ZERO`: Pad with zeros outside the source image.
    \\- `REPLICATE`: Repeat the nearest edge pixel.
    \\- `MIRROR`: Reflect pixels at the border (default).
    \\- `WRAP`: Wrap around to the opposite edge.
;

const border_mode_values = [_]stub_metadata.EnumValueDoc{
    .{ .name = "ZERO", .doc = "Pad with zeros outside the image" },
    .{ .name = "REPLICATE", .doc = "Repeat the nearest edge pixel" },
    .{ .name = "MIRROR", .doc = "Reflect pixels across the border" },
    .{ .name = "WRAP", .doc = "Wrap around to the opposite edge" },
};

const interpolation_doc =
    \\Interpolation methods for image resizing.
    \\
    \\Performance and quality comparison:
    \\
    \\| Method      | Quality | Speed | Best Use Case       | Overshoot |
    \\|-------------|---------|-------|---------------------|-----------|
    \\| NEAREST     | ★☆☆☆☆   | ★★★★★ | Pixel art, masks    | No        |
    \\| BILINEAR    | ★★☆☆☆   | ★★★★☆ | Real-time, preview  | No        |
    \\| BICUBIC     | ★★★☆☆   | ★★★☆☆ | General purpose     | Yes       |
    \\| CATMULL_ROM | ★★★★☆   | ★★★☆☆ | Natural images      | No        |
    \\| MITCHELL    | ★★★★☆   | ★★☆☆☆ | Balanced quality    | Yes       |
    \\| LANCZOS     | ★★★★★   | ★☆☆☆☆ | High-quality resize | Yes       |
    \\
    \\Note: "Overshoot" means the filter can create values outside the input range,
    \\which can cause ringing artifacts but may also enhance sharpness.
;

const interpolation_values = [_]stub_metadata.EnumValueDoc{
    .{ .name = "NEAREST", .doc = "Fastest, pixelated, good for pixel art" },
    .{ .name = "BILINEAR", .doc = "Fast, smooth, good for real-time" },
    .{ .name = "BICUBIC", .doc = "Balanced quality/speed, general purpose" },
    .{ .name = "CATMULL_ROM", .doc = "Sharp, good for natural images" },
    .{ .name = "MITCHELL", .doc = "High quality, reduces ringing" },
    .{ .name = "LANCZOS", .doc = "Highest quality, slowest, for final output" },
};

const blending_doc =
    \\Blending modes for color composition.
    \\
    \\## Overview
    \\These modes determine how colors are combined when blending. Each mode produces
    \\different visual effects useful for various image compositing operations.
    \\
    \\## Blend Modes
    \\
    \\| Mode        | Description                                            | Best Use Case     |
    \\|-------------|--------------------------------------------------------|-------------------|
    \\| NONE        | No blending; overlay replaces base pixel               | Direct copy       |
    \\| NORMAL      | Standard alpha blending with transparency              | Layering images   |
    \\| MULTIPLY    | Darkens by multiplying colors (white has no effect)    | Shadows, darkening|
    \\| SCREEN      | Lightens by inverting, multiplying, then inverting     | Highlights, glow  |
    \\| OVERLAY     | Combines multiply and screen based on base color       | Contrast enhance  |
    \\| SOFT_LIGHT  | Gentle contrast adjustment                             | Subtle lighting   |
    \\| HARD_LIGHT  | Like overlay but uses overlay color to determine blend | Strong contrast   |
    \\| COLOR_DODGE | Brightens base color based on overlay                  | Bright highlights |
    \\| COLOR_BURN  | Darkens base color based on overlay                    | Deep shadows      |
    \\| DARKEN      | Selects darker color per channel                       | Remove white      |
    \\| LIGHTEN     | Selects lighter color per channel                      | Remove black      |
    \\| DIFFERENCE  | Subtracts darker from lighter color                    | Invert/compare    |
    \\| EXCLUSION   | Similar to difference but with lower contrast          | Soft inversion    |
    \\
    \\## Examples
    \\```python
    \\base = zignal.Rgb(100, 100, 100)
    \\overlay = zignal.Rgba(200, 50, 150, 128)
    \\
    \\# Apply different blend modes
    \\normal = base.blend(overlay, zignal.Blending.NORMAL)
    \\multiply = base.blend(overlay, zignal.Blending.MULTIPLY)
    \\screen = base.blend(overlay, zignal.Blending.SCREEN)
    \\```
    \\
    \\## Notes
    \\- `NONE` performs a direct copy and is the default for APIs that accept blending
    \\- All other blend modes respect alpha channel for proper compositing
    \\- Result color type matches the base color type
    \\- Overlay must be RGBA or convertible to RGBA
;

const blending_values = [_]stub_metadata.EnumValueDoc{
    .{ .name = "NONE", .doc = "No blending; overlay replaces base pixel" },
    .{ .name = "NORMAL", .doc = "Standard alpha blending with transparency" },
    .{ .name = "MULTIPLY", .doc = "Darkens by multiplying colors" },
    .{ .name = "SCREEN", .doc = "Lightens by inverting, multiplying, inverting" },
    .{ .name = "OVERLAY", .doc = "Combines multiply and screen for contrast" },
    .{ .name = "SOFT_LIGHT", .doc = "Gentle contrast adjustment" },
    .{ .name = "HARD_LIGHT", .doc = "Strong contrast, like overlay but reversed" },
    .{ .name = "COLOR_DODGE", .doc = "Brightens base color, creates glow effects" },
    .{ .name = "COLOR_BURN", .doc = "Darkens base color, creates deep shadows" },
    .{ .name = "DARKEN", .doc = "Selects darker color per channel" },
    .{ .name = "LIGHTEN", .doc = "Selects lighter color per channel" },
    .{ .name = "DIFFERENCE", .doc = "Subtracts colors for inversion effect" },
    .{ .name = "EXCLUSION", .doc = "Like difference but with lower contrast" },
};

const compositing_doc =
    \\Porter-Duff compositing operators.
    \\
    \\## Overview
    \\Each operator decides which parts of the overlay (source) and the base
    \\(destination) survive, based on their alpha coverage. `SRC_OVER` is ordinary
    \\alpha compositing; the others mask, cut out or clip one image by the other.
    \\
    \\## Examples
    \\```python
    \\base = zignal.Rgba(255, 0, 0, 255)
    \\overlay = zignal.Rgba(0, 0, 255, 128)
    \\
    \\base.composite(overlay, zignal.Compositing.SRC_ATOP)
    \\base.composite(overlay, zignal.Compositing.DST_OUT)
    \\```
;

const compositing_values = [_]stub_metadata.EnumValueDoc{
    .{ .name = "CLEAR", .doc = "Fully transparent result" },
    .{ .name = "SRC", .doc = "Overlay only" },
    .{ .name = "DST", .doc = "Base only" },
    .{ .name = "SRC_OVER", .doc = "Overlay over base (normal alpha compositing)" },
    .{ .name = "DST_OVER", .doc = "Base over overlay" },
    .{ .name = "SRC_IN", .doc = "Overlay where the base is opaque" },
    .{ .name = "DST_IN", .doc = "Base where the overlay is opaque" },
    .{ .name = "SRC_OUT", .doc = "Overlay where the base is transparent" },
    .{ .name = "DST_OUT", .doc = "Base where the overlay is transparent" },
    .{ .name = "SRC_ATOP", .doc = "Overlay over base, clipped to the base" },
    .{ .name = "DST_ATOP", .doc = "Base over overlay, clipped to the overlay" },
    .{ .name = "XOR", .doc = "Overlay and base where they do not overlap" },
    .{ .name = "PLUS", .doc = "Additive sum, saturated" },
};

/// The Python class is named after the Zig type (`zignal.meta.getSimpleTypeName`) unless
/// `name` overrides it.
pub const Entry = struct {
    type: type,
    name: ?[]const u8 = null,
    doc: []const u8,
    values: []const stub_metadata.EnumValueDoc,
};

pub const registry = [_]Entry{
    .{ .type = zignal.canvas.DrawMode, .doc = canvas.draw_mode_doc, .values = &canvas.draw_mode_values },
    .{ .type = zignal.font.TextAlign, .doc = canvas.text_align_doc, .values = &canvas.text_align_values },
    .{ .type = zignal.font.VerticalAlign, .doc = canvas.vertical_align_doc, .values = &canvas.vertical_align_values },
    .{ .type = zignal.Blending, .doc = blending_doc, .values = &blending_values },
    .{ .type = zignal.Compositing, .doc = compositing_doc, .values = &compositing_values },
    .{ .type = zignal.image.Interpolation, .doc = interpolation_doc, .values = &interpolation_values },
    .{ .type = zignal.image.BorderMode, .doc = border_mode_doc, .values = &border_mode_values },
    .{ .type = zignal.image.FloodFillOptions.ThresholdMode, .doc = image.threshold_mode_doc, .values = &image.threshold_mode_values },
    .{ .type = zignal.image.GaussianMethod, .doc = image.gaussian_method_doc, .values = &image.gaussian_method_values },
    .{ .type = zignal.optimization.Policy, .name = "OptimizationPolicy", .doc = optimization.optimization_policy_doc, .values = &optimization.optimization_policy_values },
    .{ .type = zignal.qrcode.EcLevel, .doc = qrcode.ec_level_doc, .values = &qrcode.ec_level_values },
};

/// The Python name of `E`: its registry override, else the Zig type's simple name.
pub fn pythonName(comptime E: type) []const u8 {
    inline for (registry) |entry| {
        if (entry.type == E) if (entry.name) |name| return name;
    }
    return zignal.meta.getSimpleTypeName(E);
}
