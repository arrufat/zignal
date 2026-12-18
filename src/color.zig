//! # Color Module
//!
//! Unified interface for color manipulation, conversion, and management within Zignal.
//! Supports standard display formats, cylindrical spaces, and perceptual models.
//!
//! ## Key Features
//!
//! - **Generic Component Types**: All color structures are generic over component type `T`
//!   (e.g., `Rgb(u8)`, `Lab(f32)`), handling value scaling automatically (0-255 vs 0-1).
//! - **Unified Conversion Architecture**: A "Hub & Spoke" system ensures accurate conversion
//!   between any two color spaces, using CIE XYZ and sRGB as central hubs.
//! - **Extensive Color Space Support**:
//!   - **Display**: sRGB (`Rgb`), sRGB with Alpha (`Rgba`), Grayscale (`Gray`)
//!   - **Cylindrical**: Hue-Saturation-Value (`Hsv`), Hue-Saturation-Lightness (`Hsl`)
//!   - **Scientific (CIE)**: CIE 1931 XYZ (`Xyz`), CIELAB (`Lab`), CIELCh (`Lch`)
//!   - **Perceptual (Next-Gen)**: Oklab (`Oklab`), Oklch (`Oklch`)
//!   - **Specialized**: LMS Cone Response (`Lms`), JPEG XL XYB (`Xyb`), YCbCr BT.601 (`Ycbcr`),
//!     uncalibrated device CMYK (`Cmyk`)
//! - **Utilities**:
//!   - Hexadecimal parsing and formatting (`initHex`, `hex`).
//!   - Color blending operations (`blendColors`).
//!   - Terminal output formatting for easy debugging.
//!   - Runtime dynamic color handling via the `Color(T)` union.
//!
//! ## Usage Examples
//!
//! ```zig
//! const zignal = @import("zignal");
//! const Rgb = zignal.color.Rgb;
//! const Lab = zignal.color.Lab;
//!
//! // Create a color from hex
//! const red = Rgb(u8).initHex(0xFF0000);
//!
//! // Convert to Lab (automatically handles 0-255 to 0-1 scaling if needed)
//! const red_lab = red.to(.lab);
//!
//! // Create a float-based RGB color
//! const blue = Rgb(f32){ .r = 0.0, .g = 0.0, .b = 1.0 };
//!
//! // Convert to HSV
//! const blue_hsv = blue.to(.hsv);
//! ```

const std = @import("std");
const Io = std.Io;
const assert = std.debug.assert;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualDeep = std.testing.expectEqualDeep;
const expectApproxEqAbs = std.testing.expectApproxEqAbs;
const expectEqualStrings = std.testing.expectEqualStrings;
const clamp = std.math.clamp;
const lerp = std.math.lerp;
const pow = std.math.pow;

const blending = @import("blending.zig");
pub const Blending = blending.Blending;
pub const blendColors = blending.blendColors;
pub const Compositing = blending.Compositing;
const getSimpleTypeName = @import("meta.zig").getSimpleTypeName;
const structFields = @import("meta.zig").structFields;

// Rec.709 Luma coefficients (used for Grayscale/Luma)
const luma_r = 0.2126;
const luma_g = 0.7152;
const luma_b = 0.0722;

// XYB Biases (JPEG XL)
const xyb_bias = 0.00379307325527544933;
const xyb_cbrt_bias_encode = 0.15595420054924863;
const xyb_cbrt_bias_decode = 0.15594113236791331;

// CIE D65 White Point (IEC 61966-2-1: x = 0.3127, y = 0.3290, Y = 100)
const d65_x = 3127.0 / 32.9;
const d65_y = 100.0;
const d65_z = 3583.0 / 32.9;

// CIELAB Constants (exact CIE standard rational values)
const lab_epsilon = 216.0 / 24389.0;
const lab_kappa_div_116 = 24389.0 / 3132.0;
const lab_delta = 16.0 / 116.0;

// Linear sRGB -> CIE XYZ (D65), exact rational values from IEC 61966-2-1 primaries
const srgb_to_xyz: [3][3]f64 = .{
    .{ 506752.0 / 1228815.0, 87881.0 / 245763.0, 12673.0 / 70218.0 },
    .{ 87098.0 / 409605.0, 175762.0 / 245763.0, 12673.0 / 175545.0 },
    .{ 7918.0 / 409605.0, 87881.0 / 737289.0, 1001167.0 / 1053270.0 },
};

// CIE XYZ (D65) -> Linear sRGB, exact inverse of srgb_to_xyz
const xyz_to_srgb: [3][3]f64 = .{
    .{ 12831.0 / 3959.0, -329.0 / 214.0, -1974.0 / 3959.0 },
    .{ -851781.0 / 878810.0, 1648619.0 / 878810.0, 36519.0 / 878810.0 },
    .{ 705.0 / 12673.0, -2585.0 / 12673.0, 705.0 / 667.0 },
};

// sRGB gamma transfer (IEC 61966-2-1)
const srgb_linear_threshold = 0.0031308;
const srgb_gamma_threshold = 0.04045;
const srgb_gamma_offset = 0.055;
const srgb_gamma_scale = 1.055;
const srgb_linear_slope = 12.92;
const srgb_gamma_exponent = 2.4;

/// Returns true if `T` can be interpreted as a color by Zignal APIs.
///
/// This includes:
/// - Color structs that declare `pub const space: ColorSpace`
/// - Scalar grayscale values (`u8` in [0, 255] and any float in [0, 1])
pub fn isColor(comptime T: type) bool {
    if (T == u8) return true;
    if (@typeInfo(T) == .float) return true;
    if (@typeInfo(T) != .@"struct") return false;
    if (!@hasDecl(T, "space")) return false;
    return @TypeOf(T.space) == ColorSpace;
}

/// Converts a color from one type and/or space to another.
///
/// When converting from a scalar to a color struct, the scalar is interpreted
/// as a grayscale luminance value.
pub fn convertColor(comptime DestType: type, source: anytype) DestType {
    const SrcType = @TypeOf(source);
    if (DestType == SrcType) return source;

    // Scalar <-> Scalar
    if (SrcType == u8 and @typeInfo(DestType) == .float) return @as(DestType, source) / @as(DestType, 255.0);
    if (@typeInfo(SrcType) == .float and DestType == u8) {
        // Use f64 for precision with smaller floats, but SrcType if it's larger.
        const P = if (@typeInfo(SrcType).float.bits < 64) f64 else SrcType;
        return @round(clamp(@as(P, source), 0.0, 1.0) * @as(P, 255.0));
    }
    if (@typeInfo(SrcType) == .float and @typeInfo(DestType) == .float) return @floatCast(source);

    // Scalar -> Color
    if (SrcType == u8 or @typeInfo(SrcType) == .float) {
        const DestT = switch (@typeInfo(DestType)) {
            .@"struct" => |info| info.field_types[0],
            else => @compileError("Destination type must be a color struct"),
        };
        // Interpret scalar as grayscale
        const gray = Gray(SrcType){ .y = source };
        if (DestType.space == .gray) return gray.as(DestT);
        return gray.as(DestT).to(DestType.space).as(DestT);
    }

    // Color -> Scalar (Luminance)
    if (DestType == u8 or @typeInfo(DestType) == .float) {
        return source.to(.gray).as(DestType).y;
    }

    // Color -> Color
    const DestT = switch (@typeInfo(DestType)) {
        .@"struct" => |info| info.field_types[0],
        else => @compileError("Destination type must be a color struct"),
    };

    // If destination expects floats and the source supports casting, coerce before converting.
    if (@hasDecl(SrcType, "as") and @typeInfo(DestT) == .float) {
        const coerced = source.as(DestT);
        return coerced.to(DestType.space).as(DestT);
    }

    return source.to(DestType.space).as(DestT);
}

/// Internal helper to format color structs with ANSI colors for terminal output.
fn formatColor(comptime T: type, self: T, writer: *Io.Writer) !void {
    // Get the short type name
    const type_name = comptime getSimpleTypeName(T);

    // Convert to RGB for terminal display
    const rgb = convertColor(Rgb(u8), self);

    // Determine text color based on background darkness
    const fg: u8 = if (rgb.as(f32).to(.oklab).l < 0.5) 255 else 0;

    // Start with the SGR sequence
    try writer.print(
        "\x1b[1m\x1b[38;2;{d};{d};{d}m\x1b[48;2;{d};{d};{d}m{s}{{ ",
        .{ fg, fg, fg, rgb.r, rgb.g, rgb.b, type_name },
    );

    // Print each field
    const fields = comptime structFields(T);
    inline for (fields, 0..) |field, i| {
        try writer.print(".{s} = ", .{field.name});

        // Format the field value appropriately
        const value = @field(self, field.name);
        switch (field.type) {
            u8 => try writer.print("{d}", .{value}),
            f64, f32 => try writer.print("{d:.2}", .{value}),
            else => try writer.print("{any}", .{value}),
        }

        if (i < fields.len - 1) {
            try writer.print(", ", .{});
        }
    }

    // Close and reset
    try writer.print(" }}\x1b[0m", .{});
}

/// Defines the available color spaces and their conversion relationships.
///
/// # Conversion Graph
/// The system uses a "Hub & Spoke" architecture for conversions to ensure consistency
/// and maintainability.
///
/// **Display Hub (RGB)**             **Scientific Hub (XYZ)**
///            Gray                         Lms
///             |                            |
///            Rgb <---------------------> Xyz <----> Xyb
///     /   /   |   \   \                 /   \
///  Rgba Hsl Hsv Ycbcr Cmyk           Oklab  Lab
///                                      |     |
///                                    Oklch  Lch
///
/// - **Direct conversions** exist between a space and its parent hub.
/// - **Cross-conversions** (e.g., Hsl -> Lab) travel through the bridge:
///   `Hsl -> Rgb -> Xyz -> Lab`
pub const ColorSpace = enum {
    cmyk,
    gray,
    hsl,
    hsv,
    lab,
    lch,
    lms,
    oklab,
    oklch,
    rgb,
    rgba,
    xyb,
    xyz,
    ycbcr,

    /// Returns the ColorSpace tag for a given color type.
    pub fn tag(comptime S: type) ColorSpace {
        if (@hasDecl(S, "space")) return S.space;
        @compileError("Type " ++ @typeName(S) ++ " is not a ColorSpace type");
    }

    /// Returns the color type for a given space and component type.
    pub fn Type(self: ColorSpace, comptime T: type) type {
        return switch (self) {
            .cmyk => Cmyk(T),
            .gray => Gray(T),
            .hsl => Hsl(T),
            .hsv => Hsv(T),
            .lab => Lab(T),
            .lch => Lch(T),
            .lms => Lms(T),
            .oklab => Oklab(T),
            .oklch => Oklch(T),
            .rgba => Rgba(T),
            .rgb => Rgb(T),
            .xyb => Xyb(T),
            .xyz => Xyz(T),
            .ycbcr => Ycbcr(T),
        };
    }
};

/// Tagged union holding any supported color type with component type `T`.
/// Useful for APIs that accept dynamic color spaces at runtime.
pub fn Color(comptime T: type) type {
    return union(ColorSpace) {
        cmyk: Cmyk(T),
        gray: Gray(T),
        hsl: Hsl(T),
        hsv: Hsv(T),
        lab: Lab(T),
        lch: Lch(T),
        lms: Lms(T),
        oklab: Oklab(T),
        oklch: Oklch(T),
        rgb: Rgb(T),
        rgba: Rgba(T),
        xyb: Xyb(T),
        xyz: Xyz(T),
        ycbcr: Ycbcr(T),

        /// Converts this dynamic color to a specific target color space.
        pub fn to(self: @This(), comptime target_space: ColorSpace) target_space.Type(T) {
            return switch (self) {
                inline else => |c| c.to(target_space),
            };
        }
    };
}

/// A color in the [sRGB](https://en.wikipedia.org/wiki/SRGB) colorspace, with all components
/// within the range 0-255 when `T` is `u8` and within 0-1 when `T` is float.
pub fn Rgb(comptime T: type) type {
    switch (@typeInfo(T)) {
        .float => {},
        .int => if (T != u8) @compileError("Unsupported backing type " ++ @typeName(T) ++ " for color space"),
        else => @compileError("Unsupported backing type " ++ @typeName(T) ++ " for color space"),
    }
    return struct {
        pub const space: ColorSpace = .rgb;
        r: T,
        g: T,
        b: T,
        pub const black = Rgb(T).initHex(0x000000);
        pub const white = Rgb(T).initHex(0xffffff);
        pub const red = Rgb(T).initHex(0xff0000);
        pub const green = Rgb(T).initHex(0x00ff00);
        pub const blue = Rgb(T).initHex(0x0000ff);

        /// Creates RGB from 24-bit hexadecimal value (0xRRGGBB format).
        pub fn initHex(hex_code: u24) Rgb(T) {
            const r: u8 = @intCast((hex_code >> 16) & 0xFF);
            const g: u8 = @intCast((hex_code >> 8) & 0xFF);
            const b: u8 = @intCast(hex_code & 0xFF);

            if (T == u8) {
                return .{ .r = r, .g = g, .b = b };
            } else {
                return .{
                    .r = @as(T, r) / 255.0,
                    .g = @as(T, g) / 255.0,
                    .b = @as(T, b) / 255.0,
                };
            }
        }

        /// Converts RGB to 24-bit hexadecimal representation (0xRRGGBB format).
        pub fn hex(self: Rgb(T)) u24 {
            const c = self.clamp();
            const r: u8 = if (T == u8) c.r else @round(c.r * 255);
            const g: u8 = if (T == u8) c.g else @round(c.g * 255);
            const b: u8 = if (T == u8) c.b else @round(c.b * 255);
            return (@as(u24, r) << 16) | (@as(u24, g) << 8) | @as(u24, b);
        }

        /// Returns the color with an added alpha channel.
        pub fn withAlpha(self: Rgb(T), alpha: T) Rgba(T) {
            return .{ .r = self.r, .g = self.g, .b = self.b, .a = alpha };
        }

        /// Inverts the color.
        pub fn invert(self: Rgb(T)) Rgb(T) {
            const max = if (T == u8) 255 else 1.0;
            return .{ .r = max - self.r, .g = max - self.g, .b = max - self.b };
        }

        /// Clamps float channels to [0, 1]. No-op for `u8`.
        pub fn clamp(self: Rgb(T)) Rgb(T) {
            if (T == u8) return self;
            return .{
                .r = std.math.clamp(self.r, 0, 1),
                .g = std.math.clamp(self.g, 0, 1),
                .b = std.math.clamp(self.b, 0, 1),
            };
        }

        /// Calculates the perceptual luminance using ITU-R BT.709 coefficients.
        pub fn luma(self: Rgb(T)) f64 {
            return rgbLuma(self.r, self.g, self.b);
        }

        /// [APCA](https://github.com/Myndex/apca-w3) lightness contrast (Lc) of `self` as text on
        /// `background`: about 106 for black on white, -108 for white on black, positive for dark
        /// text on light, 0 below |Lc| 10.
        pub fn apcaContrast(self: Rgb(T), background: Rgb(T)) f64 {
            return apcaLc(apcaLuminance(self.r, self.g, self.b), apcaLuminance(background.r, background.g, background.b));
        }

        /// [WCAG 2](https://en.wikipedia.org/wiki/Web_Content_Accessibility_Guidelines) contrast
        /// ratio between `self` and `other`, from 1 to 21; order doesn't matter.
        /// AA asks for 4.5 for normal text and 3 for large text.
        pub fn wcagContrast(self: Rgb(T), other: Rgb(T)) f64 {
            const a = wcagLuminance(self.r, self.g, self.b);
            const b = wcagLuminance(other.r, other.g, other.b);
            return (@max(a, b) + 0.05) / (@min(a, b) + 0.05);
        }

        /// Blends the color with an overlay.
        pub fn blend(self: Rgb(T), overlay: Rgba(T), mode: Blending) Rgb(T) {
            const blended = blendColors(T, self.withAlpha(if (T == u8) 255 else 1.0), overlay, mode);
            return .{ .r = blended.r, .g = blended.g, .b = blended.b };
        }

        /// Formats the color for terminal output.
        pub fn format(self: Rgb(T), writer: *Io.Writer) !void {
            return formatColor(Rgb(T), self, writer);
        }

        /// Converts the color to another color space.
        pub fn to(self: Rgb(T), comptime color_space: ColorSpace) color_space.Type(T) {
            return switch (color_space) {
                .cmyk => rgbToCmyk(T, self),
                .gray => rgbToGray(T, self),
                .hsl => rgbToHsl(T, self),
                .hsv => rgbToHsv(T, self),
                .rgb => self,
                .rgba => .{ .r = self.r, .g = self.g, .b = self.b, .a = if (T == u8) 255 else 1.0 },
                .xyb => rgbToXyb(T, self),
                .xyz => rgbToXyz(T, self),
                .ycbcr => rgbToYcbcr(T, self),
                else => self.to(.xyz).to(color_space),
            };
        }

        /// Converts the backing component type.
        pub fn as(self: Rgb(T), comptime U: type) Rgb(U) {
            return switch (T) {
                u8 => switch (U) {
                    u8 => self,
                    else => .{
                        .r = @as(U, self.r) / 255,
                        .g = @as(U, self.g) / 255,
                        .b = @as(U, self.b) / 255,
                    },
                },
                else => switch (U) {
                    u8 => blk: {
                        const c = self.clamp();
                        break :blk .{
                            .r = @round(255 * c.r),
                            .g = @round(255 * c.g),
                            .b = @round(255 * c.b),
                        };
                    },
                    else => .{
                        .r = @floatCast(self.r),
                        .g = @floatCast(self.g),
                        .b = @floatCast(self.b),
                    },
                },
            };
        }
    };
}

/// A color in the [sRGB](https://en.wikipedia.org/wiki/SRGB) colorspace, with all components
/// within the range 0-255 when `T` is `u8` and within 0-1 when `T` is float.
pub fn Rgba(comptime T: type) type {
    switch (@typeInfo(T)) {
        .float => {},
        .int => if (T != u8) @compileError("Unsupported backing type " ++ @typeName(T) ++ " for color space"),
        else => @compileError("Unsupported backing type " ++ @typeName(T) ++ " for color space"),
    }
    return bitpack struct {
        pub const space: ColorSpace = .rgba;
        r: T,
        g: T,
        b: T,
        a: T = 0,
        pub const transparent = Rgba(T).initHex(0x00000000);
        pub const white = Rgba(T).initHex(0xffffffff);
        pub const black = Rgba(T).initHex(0x000000ff);
        pub const red = Rgba(T).initHex(0xff0000ff);
        pub const green = Rgba(T).initHex(0x00ff00ff);
        pub const blue = Rgba(T).initHex(0x0000ffff);

        /// Creates RGBA from 32-bit hexadecimal value (0xRRGGBBAA format).
        pub fn initHex(hex_code: u32) Rgba(T) {
            const r: u8 = @intCast((hex_code >> 24) & 0xFF);
            const g: u8 = @intCast((hex_code >> 16) & 0xFF);
            const b: u8 = @intCast((hex_code >> 8) & 0xFF);
            const a: u8 = @intCast(hex_code & 0xFF);
            if (T == u8) {
                return .{ .r = r, .g = g, .b = b, .a = a };
            } else {
                return .{
                    .r = @as(T, r) / 255.0,
                    .g = @as(T, g) / 255.0,
                    .b = @as(T, b) / 255.0,
                    .a = @as(T, a) / 255.0,
                };
            }
        }

        /// Converts RGBA to 32-bit hexadecimal representation (0xRRGGBBAA format).
        pub fn hex(self: Rgba(T)) u32 {
            const c = self.clamp();
            const r: u8 = if (T == u8) c.r else @round(c.r * 255);
            const g: u8 = if (T == u8) c.g else @round(c.g * 255);
            const b: u8 = if (T == u8) c.b else @round(c.b * 255);
            const a: u8 = if (T == u8) c.a else @round(c.a * 255);
            return (@as(u32, r) << 24) | (@as(u32, g) << 16) | (@as(u32, b) << 8) | @as(u32, a);
        }

        /// Inverts the color (alpha is preserved).
        pub fn invert(self: Rgba(T)) Rgba(T) {
            const max = if (T == u8) 255 else 1.0;
            return .{ .r = max - self.r, .g = max - self.g, .b = max - self.b, .a = self.a };
        }

        /// Clamps float channels (including alpha) to [0, 1]. No-op for `u8`.
        pub fn clamp(self: Rgba(T)) Rgba(T) {
            if (T == u8) return self;
            return .{
                .r = std.math.clamp(self.r, 0, 1),
                .g = std.math.clamp(self.g, 0, 1),
                .b = std.math.clamp(self.b, 0, 1),
                .a = std.math.clamp(self.a, 0, 1),
            };
        }

        /// Returns a copy with alpha scaled by `alpha` in [0, 1].
        pub fn fade(self: Rgba(T), alpha: f32) Rgba(T) {
            const scale = std.math.clamp(alpha, 0, 1);
            if (T == u8) {
                const new_a: u8 = @trunc(@as(f32, self.a) * scale);
                return .{ .r = self.r, .g = self.g, .b = self.b, .a = new_a };
            } else {
                const s: T = @as(T, scale);
                return .{ .r = self.r, .g = self.g, .b = self.b, .a = self.a * s };
            }
        }

        /// Calculates the perceptual luminance using ITU-R BT.709 coefficients (ignores alpha).
        pub fn luma(self: Rgba(T)) f64 {
            return rgbLuma(self.r, self.g, self.b);
        }

        /// APCA lightness contrast (Lc) of `self` as text on `background`, both taken as opaque.
        /// See `Rgb.apcaContrast`.
        pub fn apcaContrast(self: Rgba(T), background: Rgba(T)) f64 {
            return apcaLc(apcaLuminance(self.r, self.g, self.b), apcaLuminance(background.r, background.g, background.b));
        }

        /// WCAG 2 contrast ratio between `self` and `other`, both taken as opaque.
        /// See `Rgb.wcagContrast`.
        pub fn wcagContrast(self: Rgba(T), other: Rgba(T)) f64 {
            const a = wcagLuminance(self.r, self.g, self.b);
            const b = wcagLuminance(other.r, other.g, other.b);
            return (@max(a, b) + 0.05) / (@min(a, b) + 0.05);
        }

        /// Blends the color with an overlay.
        pub fn blend(self: Rgba(T), overlay: Rgba(T), mode: Blending) Rgba(T) {
            return blendColors(T, self, overlay, mode);
        }

        /// Composites an overlay onto the color with a Porter-Duff operator.
        pub fn composite(self: Rgba(T), overlay: Rgba(T), op: Compositing) Rgba(T) {
            return blending.compositeColors(T, self, overlay, op);
        }

        /// Formats the color for terminal output.
        pub fn format(self: Rgba(T), writer: *Io.Writer) !void {
            return formatColor(Rgba(T), self, writer);
        }

        /// Converts the color to another color space.
        /// Note: The alpha channel is discarded during conversion to non-alpha spaces.
        pub fn to(self: Rgba(T), comptime color_space: ColorSpace) color_space.Type(T) {
            return switch (color_space) {
                .rgba => self,
                .rgb => .{ .r = self.r, .g = self.g, .b = self.b },
                else => self.to(.rgb).to(color_space),
            };
        }

        /// Converts the backing component type.
        pub fn as(self: Rgba(T), comptime U: type) Rgba(U) {
            return switch (T) {
                u8 => switch (U) {
                    u8 => self,
                    else => .{
                        .r = @as(U, self.r) / 255,
                        .g = @as(U, self.g) / 255,
                        .b = @as(U, self.b) / 255,
                        .a = @as(U, self.a) / 255,
                    },
                },
                else => switch (U) {
                    u8 => blk: {
                        const c = self.clamp();
                        break :blk .{
                            .r = @round(255 * c.r),
                            .g = @round(255 * c.g),
                            .b = @round(255 * c.b),
                            .a = @round(255 * c.a),
                        };
                    },
                    else => .{
                        .r = @floatCast(self.r),
                        .g = @floatCast(self.g),
                        .b = @floatCast(self.b),
                        .a = @floatCast(self.a),
                    },
                },
            };
        }
    };
}

/// A grayscale color using sRGB Luminance (BT.709):
/// Y = 0.2126 R + 0.7152 G + 0.0722 B. Supports `u8` and float backings.
pub fn Gray(comptime T: type) type {
    switch (@typeInfo(T)) {
        .float => {},
        .int => if (T != u8) @compileError("Unsupported backing type " ++ @typeName(T) ++ " for color space"),
        else => @compileError("Unsupported backing type " ++ @typeName(T) ++ " for color space"),
    }

    return struct {
        pub const space: ColorSpace = .gray;
        y: T,

        /// Formats the color for terminal output.
        pub fn format(self: Gray(T), writer: *Io.Writer) !void {
            return formatColor(Gray(T), self, writer);
        }

        /// Converts the color to another color space.
        pub fn to(self: Gray(T), comptime color_space: ColorSpace) color_space.Type(T) {
            return switch (color_space) {
                .gray => self,
                else => grayToRgb(T, self).to(color_space),
            };
        }

        /// Converts the backing component type.
        pub fn as(self: Gray(T), comptime U: type) Gray(U) {
            switch (@typeInfo(U)) {
                .float => {},
                .int => |info| if (info.bits != 8 or info.signedness != .unsigned) @compileError("Unsupported backing type " ++ @typeName(U) ++ " for color space"),
                else => @compileError("Unsupported backing type " ++ @typeName(U) ++ " for color space"),
            }

            return switch (T) {
                u8 => switch (U) {
                    u8 => .{ .y = self.y },
                    else => .{ .y = @as(U, self.y) / 255 },
                },
                else => switch (U) {
                    u8 => .{ .y = @round(255 * self.clamp().y) },
                    else => .{ .y = @floatCast(self.y) },
                },
            };
        }

        /// Inverts the color.
        pub fn invert(self: Gray(T)) Gray(T) {
            const max = if (T == u8) 255 else 1.0;
            return .{ .y = max - self.y };
        }

        /// Clamps float luminance to [0, 1]. No-op for `u8`.
        pub fn clamp(self: Gray(T)) Gray(T) {
            if (T == u8) return self;
            return .{ .y = std.math.clamp(self.y, 0, 1) };
        }
    };
}

/// A color in the [HSV](https://en.wikipedia.org/wiki/HSL_and_HSV) colorspace.
pub fn Hsv(comptime T: type) type {
    if (@typeInfo(T) != .float) @compileError("Unsupported backing type " ++ @typeName(T) ++ " for color space");
    return struct {
        pub const space: ColorSpace = .hsv;
        /// Hue, in degrees (0-360, though often normalized to 0-359).
        h: T,
        /// Saturation, as a percentage (0-100).
        s: T,
        /// Value, as a percentage (0-100).
        v: T,

        /// Formats the color for terminal output.
        pub fn format(self: Hsv(T), writer: *Io.Writer) !void {
            return formatColor(Hsv(T), self, writer);
        }

        /// Converts the color to another color space.
        pub fn to(self: Hsv(T), comptime color_space: ColorSpace) color_space.Type(T) {
            return switch (color_space) {
                .hsv => self,
                .hsl => hsvToHsl(T, self),
                .rgb => hsvToRgb(T, self),
                else => self.to(.rgb).to(color_space),
            };
        }

        /// Converts the backing component type.
        pub fn as(self: Hsv(T), comptime U: type) Hsv(U) {
            return .{
                .h = @floatCast(self.h),
                .s = @floatCast(self.s),
                .v = @floatCast(self.v),
            };
        }
    };
}

/// A color in the [HSL](https://en.wikipedia.org/wiki/HSL_and_HSV) colorspace.
pub fn Hsl(comptime T: type) type {
    if (@typeInfo(T) != .float) @compileError("Unsupported backing type " ++ @typeName(T) ++ " for color space");
    return struct {
        pub const space: ColorSpace = .hsl;
        /// Hue, in degrees (0-360, though often normalized to 0-359).
        h: T,
        /// Saturation, as a percentage (0-100).
        s: T,
        /// Lightness, as a percentage (0-100).
        l: T,

        /// Formats the color for terminal output.
        pub fn format(self: Hsl(T), writer: *Io.Writer) !void {
            return formatColor(Hsl(T), self, writer);
        }

        /// Converts the color to another color space.
        pub fn to(self: Hsl(T), comptime color_space: ColorSpace) color_space.Type(T) {
            return switch (color_space) {
                .hsl => self,
                .hsv => hslToHsv(T, self),
                .rgb => hslToRgb(T, self),
                else => self.to(.rgb).to(color_space),
            };
        }

        /// Converts the backing component type.
        pub fn as(self: Hsl(T), comptime U: type) Hsl(U) {
            return .{
                .h = @floatCast(self.h),
                .s = @floatCast(self.s),
                .l = @floatCast(self.l),
            };
        }
    };
}

/// A color in the [CIE 1931 XYZ color space](https://en.wikipedia.org/wiki/CIE_1931_color_space).
/// This is a device-independent space that covers the full gamut of human-perceptible colors
/// visible to the CIE 2° standard observer.
///
/// Tristimulus values are typically non-negative; their range varies with the
/// reference white point (e.g. D65), with Y often normalized to 100 for white.
pub fn Xyz(comptime T: type) type {
    if (@typeInfo(T) != .float) @compileError("Unsupported backing type " ++ @typeName(T) ++ " for color space");
    return struct {
        pub const space: ColorSpace = .xyz;
        /// X tristimulus value.
        x: T,
        /// Y tristimulus value, representing luminance.
        y: T,
        /// Z tristimulus value.
        z: T,

        /// Formats the color for terminal output.
        pub fn format(self: Xyz(T), writer: *Io.Writer) !void {
            return formatColor(Xyz(T), self, writer);
        }

        /// Converts the color to another color space.
        pub fn to(self: Xyz(T), comptime color_space: ColorSpace) color_space.Type(T) {
            return switch (color_space) {
                .lab => xyzToLab(T, self),
                .lch => self.to(.lab).to(.lch),
                .lms => xyzToLms(T, self),
                .oklab => xyzToOklab(T, self),
                .oklch => self.to(.oklab).to(.oklch),
                .rgb => xyzToRgb(T, self),
                .xyb => xyzToXyb(T, self),
                .xyz => self,
                else => self.to(.rgb).to(color_space),
            };
        }

        /// Converts the backing component type.
        pub fn as(self: Xyz(T), comptime U: type) Xyz(U) {
            return .{
                .x = @floatCast(self.x),
                .y = @floatCast(self.y),
                .z = @floatCast(self.z),
            };
        }
    };
}

/// A color in the [CIELAB color space](https://en.wikipedia.org/wiki/CIELAB_color_space).
/// Perceptually uniform space: L is lightness, a is green-red, and b is blue-yellow.
pub fn Lab(comptime T: type) type {
    if (@typeInfo(T) != .float) @compileError("Unsupported backing type " ++ @typeName(T) ++ " for color space");
    return struct {
        pub const space: ColorSpace = .lab;
        /// Lightness (0 for black to 100 for white).
        l: T,
        /// Green-red axis (-128 for green to +127 for red).
        a: T,
        /// Blue-yellow axis (-128 for blue to +127 for yellow).
        b: T,

        /// Formats the color for terminal output.
        pub fn format(self: Lab(T), writer: *Io.Writer) !void {
            return formatColor(Lab(T), self, writer);
        }

        /// Converts the color to another color space.
        pub fn to(self: Lab(T), comptime color_space: ColorSpace) color_space.Type(T) {
            return switch (color_space) {
                .lab => self,
                .lch => labToLch(T, self),
                .xyz => labToXyz(T, self),
                else => self.to(.xyz).to(color_space),
            };
        }

        /// Converts the backing component type.
        pub fn as(self: Lab(T), comptime U: type) Lab(U) {
            return .{
                .l = @floatCast(self.l),
                .a = @floatCast(self.a),
                .b = @floatCast(self.b),
            };
        }
    };
}

/// A color in the [CIELCh color space](https://en.wikipedia.org/wiki/CIELAB_color_space#Cylindrical_model),
/// the cylindrical representation of CIELAB: Lightness, Chroma, and Hue.
pub fn Lch(comptime T: type) type {
    if (@typeInfo(T) != .float) @compileError("Unsupported backing type " ++ @typeName(T) ++ " for color space");
    return struct {
        pub const space: ColorSpace = .lch;
        /// Lightness (0 for black to 100 for white).
        l: T,
        /// Chroma (chromatic intensity) (0 for achromatic, no upper bound).
        c: T,
        /// Hue angle in degrees (0-360).
        h: T,

        /// Formats the color for terminal output.
        pub fn format(self: Lch(T), writer: *Io.Writer) !void {
            return formatColor(Lch(T), self, writer);
        }

        /// Converts the color to another color space.
        pub fn to(self: Lch(T), comptime color_space: ColorSpace) color_space.Type(T) {
            return switch (color_space) {
                .lch => self,
                .lab => lchToLab(T, self),
                else => self.to(.lab).to(color_space),
            };
        }

        /// Converts the backing component type.
        pub fn as(self: Lch(T), comptime U: type) Lch(U) {
            return .{
                .l = @floatCast(self.l),
                .c = @floatCast(self.c),
                .h = @floatCast(self.h),
            };
        }
    };
}

/// A color in the [LMS color space](https://en.wikipedia.org/wiki/LMS_color_space).
/// Represents the human eye cone responses: Long, Medium, and Short wavelengths.
/// Values are typically positive and represent stimulus for each cone type.
pub fn Lms(comptime T: type) type {
    if (@typeInfo(T) != .float) @compileError("Unsupported backing type " ++ @typeName(T) ++ " for color space");
    return struct {
        pub const space: ColorSpace = .lms;
        l: T,
        m: T,
        s: T,

        /// Formats the color for terminal output.
        pub fn format(self: Lms(T), writer: *Io.Writer) !void {
            return formatColor(Lms(T), self, writer);
        }

        /// Converts the color to another color space.
        pub fn to(self: Lms(T), comptime color_space: ColorSpace) color_space.Type(T) {
            return switch (color_space) {
                .lms => self,
                .xyz => lmsToXyz(T, self),
                else => self.to(.xyz).to(color_space),
            };
        }

        /// Converts the backing component type.
        pub fn as(self: Lms(T), comptime U: type) Lms(U) {
            return .{
                .l = @floatCast(self.l),
                .m = @floatCast(self.m),
                .s = @floatCast(self.s),
            };
        }
    };
}

/// A color in the [Oklab color space](https://bottosson.github.io/posts/oklab/).
/// Oklab is designed to be a perceptually uniform color space.
pub fn Oklab(comptime T: type) type {
    if (@typeInfo(T) != .float) @compileError("Unsupported backing type " ++ @typeName(T) ++ " for color space");
    return struct {
        pub const space: ColorSpace = .oklab;
        /// Perceived lightness (0 for black to approximately 1 for white).
        l: T,
        /// Green-red axis (negative = green, positive = red, typically -0.4 to 0.4).
        a: T,
        /// Blue-yellow axis (negative = blue, positive = yellow, typically -0.4 to 0.4).
        b: T,

        /// Formats the color for terminal output.
        pub fn format(self: Oklab(T), writer: *Io.Writer) !void {
            return formatColor(Oklab(T), self, writer);
        }

        /// Converts the color to another color space.
        pub fn to(self: Oklab(T), comptime color_space: ColorSpace) color_space.Type(T) {
            return switch (color_space) {
                .oklab => self,
                .oklch => oklabToOklch(T, self),
                .xyz => oklabToXyz(T, self),
                else => self.to(.xyz).to(color_space),
            };
        }

        /// Converts the backing component type.
        pub fn as(self: Oklab(T), comptime U: type) Oklab(U) {
            return .{
                .l = @floatCast(self.l),
                .a = @floatCast(self.a),
                .b = @floatCast(self.b),
            };
        }
    };
}

/// A color in the [Oklch color space](https://en.wikipedia.org/wiki/Oklab_color_space).
/// Oklch is the cylindrical representation of the Oklab color space.
pub fn Oklch(comptime T: type) type {
    if (@typeInfo(T) != .float) @compileError("Unsupported backing type " ++ @typeName(T) ++ " for color space");
    return struct {
        pub const space: ColorSpace = .oklch;
        /// Perceived lightness (0 for black to approximately 1 for white).
        l: T,
        /// Chroma (chromatic intensity) (0 for achromatic to approximately 0.5 for pure colors).
        c: T,
        /// Hue angle in degrees (0-360).
        h: T,

        /// Formats the color for terminal output.
        pub fn format(self: Oklch(T), writer: *Io.Writer) !void {
            return formatColor(Oklch(T), self, writer);
        }

        /// Converts the color to another color space.
        pub fn to(self: Oklch(T), comptime color_space: ColorSpace) color_space.Type(T) {
            return switch (color_space) {
                .oklch => self,
                .oklab => oklchToOklab(T, self),
                else => self.to(.oklab).to(color_space),
            };
        }

        /// Converts the backing component type.
        pub fn as(self: Oklch(T), comptime U: type) Oklch(U) {
            return .{
                .l = @floatCast(self.l),
                .c = @floatCast(self.c),
                .h = @floatCast(self.h),
            };
        }
    };
}

/// A color in the [XYB color space](https://jpeg.org/jpegxl/documentation/xl-color-management.html#xyb)
/// used in JPEG XL, derived from LMS. Often centered around 0 for x and b, and positive for y.
pub fn Xyb(comptime T: type) type {
    if (@typeInfo(T) != .float) @compileError("Unsupported backing type " ++ @typeName(T) ++ " for color space");
    return struct {
        pub const space: ColorSpace = .xyb;
        /// X component (L-M, red-green opponent channel).
        x: T,
        /// Y component (L+M, luminance-like channel).
        y: T,
        /// B component (S, blue-yellow like channel, but often scaled S cone response).
        b: T,

        /// Formats the color for terminal output.
        pub fn format(self: Xyb(T), writer: *Io.Writer) !void {
            return formatColor(Xyb(T), self, writer);
        }

        /// Converts the color to another color space.
        pub fn to(self: Xyb(T), comptime color_space: ColorSpace) color_space.Type(T) {
            return switch (color_space) {
                .xyb => self,
                .rgb => xybToRgb(T, self),
                .xyz => xybToXyz(T, self),
                else => self.to(.xyz).to(color_space),
            };
        }

        /// Converts the backing component type.
        pub fn as(self: Xyb(T), comptime U: type) Xyb(U) {
            return .{
                .x = @floatCast(self.x),
                .y = @floatCast(self.y),
                .b = @floatCast(self.b),
            };
        }
    };
}

/// Ycbcr (Y'CbCr) colorspace used in JPEG and video encoding.
/// Y is luma (brightness), Cb is blue-difference chroma, Cr is red-difference chroma.
/// Uses ITU-R BT.601 coefficients for conversion to/from RGB.
pub fn Ycbcr(comptime T: type) type {
    switch (@typeInfo(T)) {
        .float => {},
        .int => |info| if (info.bits != 8 or info.signedness != .unsigned) @compileError("Unsupported backing type " ++ @typeName(T) ++ " for color space"),
        else => @compileError("Unsupported backing type " ++ @typeName(T) ++ " for color space"),
    }
    return struct {
        pub const space: ColorSpace = .ycbcr;
        y: T,
        cb: T,
        cr: T,

        /// Formats the color for terminal output.
        pub fn format(self: Ycbcr(T), writer: *Io.Writer) !void {
            return formatColor(Ycbcr(T), self, writer);
        }

        /// Converts the color to another color space.
        pub fn to(self: Ycbcr(T), comptime color_space: ColorSpace) color_space.Type(T) {
            return switch (color_space) {
                .ycbcr => self,
                .rgb => ycbcrToRgb(T, self),
                else => self.to(.rgb).to(color_space),
            };
        }

        /// Converts the backing component type.
        pub fn as(self: Ycbcr(T), comptime U: type) Ycbcr(U) {
            switch (@typeInfo(U)) {
                .float => {},
                .int => |info| if (info.bits != 8 or info.signedness != .unsigned) @compileError("Unsupported backing type " ++ @typeName(U) ++ " for color space"),
                else => @compileError("Unsupported backing type " ++ @typeName(U) ++ " for color space"),
            }
            return switch (T) {
                u8 => switch (U) {
                    u8 => self,
                    else => .{
                        .y = @as(U, self.y) / 255,
                        .cb = (@as(U, self.cb) - 128) / 255,
                        .cr = (@as(U, self.cr) - 128) / 255,
                    },
                },
                else => switch (U) {
                    u8 => .{
                        .y = @round(255 * clamp(self.y, 0, 1)),
                        .cb = @round(255 * clamp(self.cb + 0.5, 0, 1)),
                        .cr = @round(255 * clamp(self.cr + 0.5, 0, 1)),
                    },
                    else => .{
                        .y = @floatCast(self.y),
                        .cb = @floatCast(self.cb),
                        .cr = @floatCast(self.cr),
                    },
                },
            };
        }
    };
}

/// Converts RGB to Ycbcr using ITU-R BT.601 coefficients.
/// BT.601 RGB<->YCbCr coefficients with 16 fractional bits; the JPEG vector paths use the same
/// constants so they match `convertColor` exactly.
pub const bt601 = struct {
    pub const y_r = 19595;
    pub const y_g = 38470;
    pub const y_b = 7471;
    pub const cb_r = -11059;
    pub const cb_g = -21710;
    pub const cb_b = 32768;
    pub const cr_r = 32768;
    pub const cr_g = -27439;
    pub const cr_b = -5329;
    pub const r_cr = 91881;
    pub const g_cb = 22554;
    pub const g_cr = 46802;
    pub const b_cb = 116130;
};

/// All components in [0, 255] range for u8, with Cb/Cr having 128 as neutral.
/// Uses 16-bit fixed-point arithmetic for precision when T is u8.
fn rgbToYcbcr(comptime T: type, rgb: Rgb(T)) Ycbcr(T) {
    if (T == u8) {
        // Integer (fixed-point) BT.601: 16-bit fractional precision, rounding at +32768.
        const r: i64 = rgb.r;
        const g: i64 = rgb.g;
        const b: i64 = rgb.b;
        const k = bt601;
        return .{
            .y = @intCast(clamp((k.y_r * r + k.y_g * g + k.y_b * b + 32768) >> 16, 0, 255)),
            .cb = @intCast(clamp(((k.cb_r * r + k.cb_g * g + k.cb_b * b + 32768) >> 16) + 128, 0, 255)),
            .cr = @intCast(clamp(((k.cr_r * r + k.cr_g * g + k.cr_b * b + 32768) >> 16) + 128, 0, 255)),
        };
    } else {
        const y = clamp(0.299 * rgb.r + 0.587 * rgb.g + 0.114 * rgb.b, 0, 1);
        return .{
            .y = y,
            .cb = clamp((rgb.b - y) / 1.772, -0.5, 0.5),
            .cr = clamp((rgb.r - y) / 1.402, -0.5, 0.5),
        };
    }
}

/// Calculates the perceptual luminance using ITU-R BT.709 coefficients.
/// Returns a value in the range [0.0, 1.0].
pub fn rgbLuma(r: anytype, g: anytype, b: anytype) f64 {
    const T = @TypeOf(r);
    const r_f: f64 = if (T == u8) @as(f64, r) / 255.0 else @floatCast(r);
    const g_f: f64 = if (T == u8) @as(f64, g) / 255.0 else @floatCast(g);
    const b_f: f64 = if (T == u8) @as(f64, b) / 255.0 else @floatCast(b);
    return luma_r * r_f + luma_g * g_f + luma_b * b_f;
}

/// A u8 or float component as an f64 in [0, 1].
fn unitF64(c: anytype) f64 {
    return if (@TypeOf(c) == u8) @as(f64, c) / 255.0 else clamp(@as(f64, @floatCast(c)), 0, 1);
}

/// WCAG 2 relative luminance: the sRGB curve undone, weighted by BT.709.
fn wcagLuminance(r: anytype, g: anytype, b: anytype) f64 {
    return luma_r * gammaToLinear(f64, unitF64(r)) +
        luma_g * gammaToLinear(f64, unitF64(g)) +
        luma_b * gammaToLinear(f64, unitF64(b));
}

/// APCA 0.0.98G-4g screen luminance: a plain 2.4 power curve, with a soft clamp near black.
fn apcaLuminance(r: anytype, g: anytype, b: anytype) f64 {
    const y = 0.2126729 * pow(f64, unitF64(r), 2.4) +
        0.7151522 * pow(f64, unitF64(g), 2.4) +
        0.0721750 * pow(f64, unitF64(b), 2.4);
    const black_threshold = 0.022;
    const black_clamp = 1.414;
    return if (y > black_threshold) y else y + pow(f64, black_threshold - y, black_clamp);
}

/// APCA Lc from the luminances of text and background.
fn apcaLc(text: f64, background: f64) f64 {
    const scale = 1.14;
    const low_clip = 0.1;
    const low_offset = 0.027;
    if (@abs(background - text) < 0.0005) return 0;
    if (background > text) {
        const sapc = (pow(f64, background, 0.56) - pow(f64, text, 0.57)) * scale;
        return if (sapc < low_clip) 0 else (sapc - low_offset) * 100;
    } else {
        const sapc = (pow(f64, background, 0.65) - pow(f64, text, 0.62)) * scale;
        return if (sapc > -low_clip) 0 else (sapc + low_offset) * 100;
    }
}

/// Converts RGB to grayscale using BT.709 luminance coefficients.
/// Y = 0.2126*R + 0.7152*G + 0.0722*B
fn rgbToGray(comptime T: type, rgb: Rgb(T)) Gray(T) {
    if (T == u8) {
        const r: i32 = rgb.r;
        const g: i32 = rgb.g;
        const b: i32 = rgb.b;
        const scale = 1 << 16;
        const offset = 1 << 15;
        const yr: i32 = @round(luma_r * scale);
        const yg: i32 = @round(luma_g * scale);
        const yb: i32 = @round(luma_b * scale);
        return .{ .y = @intCast(clamp((yr * r + yg * g + yb * b + offset) >> 16, 0, 255)) };
    } else {
        comptime assert(@typeInfo(T) == .float);
        const y = @as(T, luma_r) * rgb.r + @as(T, luma_g) * rgb.g + @as(T, luma_b) * rgb.b;
        return .{ .y = clamp(y, 0, 1) };
    }
}

/// Converts grayscale to RGB by replicating the Y component across channels.
fn grayToRgb(comptime T: type, gray: Gray(T)) Rgb(T) {
    return .{ .r = gray.y, .g = gray.y, .b = gray.y };
}

/// Converts Ycbcr to RGB using ITU-R BT.601 coefficients.
/// Expects all components in [0, 255] range for u8, with Cb/Cr having 128 as neutral.
/// Uses 16-bit fixed-point arithmetic for precision when T is u8.
fn ycbcrToRgb(comptime T: type, ycbcr: Ycbcr(T)) Rgb(T) {
    if (T == u8) {
        const y: i64 = ycbcr.y;
        const cb: i64 = @as(i64, ycbcr.cb) - 128;
        const cr: i64 = @as(i64, ycbcr.cr) - 128;

        const k = bt601;
        const r: u8 = @intCast(clamp((65536 * y + k.r_cr * cr + 32768) >> 16, 0, 255));
        const g: u8 = @intCast(clamp((65536 * y - k.g_cb * cb - k.g_cr * cr + 32768) >> 16, 0, 255));
        const b: u8 = @intCast(clamp((65536 * y + k.b_cb * cb + 32768) >> 16, 0, 255));

        return .{ .r = r, .g = g, .b = b };
    } else {
        comptime assert(@typeInfo(T) == .float);
        const y = ycbcr.y;
        const cb = ycbcr.cb;
        const cr = ycbcr.cr;

        const r = y + 1.402 * cr;
        const g = y - 0.344136 * cb - 0.714136 * cr;
        const b = y + 1.772 * cb;

        return .{
            .r = clamp(r, 0, 1),
            .g = clamp(g, 0, 1),
            .b = clamp(b, 0, 1),
        };
    }
}

/// Device [CMYK](https://en.wikipedia.org/wiki/CMYK_color_model) ink coverage (0 = no ink),
/// components within 0-255 when `T` is `u8` and within 0-1 when `T` is float.
/// Uncalibrated: the conversion is the naive `R = (1 - C)(1 - K)` with no ICC profile,
/// so it is not suitable for print proofing.
pub fn Cmyk(comptime T: type) type {
    switch (@typeInfo(T)) {
        .float => {},
        .int => if (T != u8) @compileError("Unsupported backing type " ++ @typeName(T) ++ " for color space"),
        else => @compileError("Unsupported backing type " ++ @typeName(T) ++ " for color space"),
    }
    return struct {
        pub const space: ColorSpace = .cmyk;
        c: T,
        m: T,
        y: T,
        k: T,

        /// Formats the color for terminal output.
        pub fn format(self: Cmyk(T), writer: *Io.Writer) !void {
            return formatColor(Cmyk(T), self, writer);
        }

        /// Converts the color to another color space.
        pub fn to(self: Cmyk(T), comptime color_space: ColorSpace) color_space.Type(T) {
            return switch (color_space) {
                .cmyk => self,
                .rgb => cmykToRgb(T, self),
                else => self.to(.rgb).to(color_space),
            };
        }

        /// Converts the backing component type.
        pub fn as(self: Cmyk(T), comptime U: type) Cmyk(U) {
            return switch (T) {
                u8 => switch (U) {
                    u8 => self,
                    else => .{
                        .c = @as(U, self.c) / 255,
                        .m = @as(U, self.m) / 255,
                        .y = @as(U, self.y) / 255,
                        .k = @as(U, self.k) / 255,
                    },
                },
                else => switch (U) {
                    u8 => .{
                        .c = @round(255 * clamp(self.c, 0, 1)),
                        .m = @round(255 * clamp(self.m, 0, 1)),
                        .y = @round(255 * clamp(self.y, 0, 1)),
                        .k = @round(255 * clamp(self.k, 0, 1)),
                    },
                    else => .{
                        .c = @floatCast(self.c),
                        .m = @floatCast(self.m),
                        .y = @floatCast(self.y),
                        .k = @floatCast(self.k),
                    },
                },
            };
        }
    };
}

/// RGB to CMYK with full black generation (K = 1 - max).
fn rgbToCmyk(comptime T: type, rgb: Rgb(T)) Cmyk(T) {
    if (T == u8) {
        const max: u32 = @max(rgb.r, rgb.g, rgb.b);
        if (max == 0) return .{ .c = 0, .m = 0, .y = 0, .k = 255 };
        const half = max / 2;
        return .{
            .c = @intCast(((max - rgb.r) * 255 + half) / max),
            .m = @intCast(((max - rgb.g) * 255 + half) / max),
            .y = @intCast(((max - rgb.b) * 255 + half) / max),
            .k = @intCast(255 - max),
        };
    } else {
        const r = clamp(rgb.r, 0, 1);
        const g = clamp(rgb.g, 0, 1);
        const b = clamp(rgb.b, 0, 1);
        const max = @max(r, g, b);
        if (max == 0) return .{ .c = 0, .m = 0, .y = 0, .k = 1 };
        return .{ .c = (max - r) / max, .m = (max - g) / max, .y = (max - b) / max, .k = 1 - max };
    }
}

/// Converts CMYK to RGB: R = (1 - C)(1 - K).
fn cmykToRgb(comptime T: type, cmyk: Cmyk(T)) Rgb(T) {
    if (T == u8) {
        const w: u32 = 255 - cmyk.k;
        return .{
            .r = @intCast(((255 - cmyk.c) * w + 127) / 255),
            .g = @intCast(((255 - cmyk.m) * w + 127) / 255),
            .b = @intCast(((255 - cmyk.y) * w + 127) / 255),
        };
    } else {
        const w = 1 - clamp(cmyk.k, 0, 1);
        return .{
            .r = (1 - clamp(cmyk.c, 0, 1)) * w,
            .g = (1 - clamp(cmyk.m, 0, 1)) * w,
            .b = (1 - clamp(cmyk.y, 0, 1)) * w,
        };
    }
}

/// Converts RGB to HSV.
fn rgbToHsv(comptime T: type, rgb: Rgb(T)) Hsv(T) {
    comptime assert(@typeInfo(T) == .float);
    const c = rgb.clamp();
    const min = @min(c.r, @min(c.g, c.b));
    const max = @max(c.r, @max(c.g, c.b));
    const delta = max - min;

    const h: T = if (delta == 0) 0 else blk: {
        if (max == c.r) {
            break :blk (c.g - c.b) / delta * 60;
        } else if (max == c.g) {
            break :blk 120 + (c.b - c.r) / delta * 60;
        } else {
            break :blk 240 + (c.r - c.g) / delta * 60;
        }
    };

    return .{
        .h = @mod(h, 360.0),
        .s = if (max == 0) 0 else (delta / max) * 100,
        .v = max * 100,
    };
}

/// Converts HSL to RGB.
fn hslToRgb(comptime T: type, hsl: Hsl(T)) Rgb(T) {
    comptime assert(@typeInfo(T) == .float);
    const h = @mod(hsl.h, 360);
    const s = clamp(hsl.s / 100, 0, 1);
    const l = clamp(hsl.l / 100, 0, 1);

    const hue_sector: T = h / 60.0;
    const sector: usize = @trunc(hue_sector);
    const fractional: T = hue_sector - @as(T, @floatFromInt(sector));

    const hue_factors = [_][3]T{
        .{ 1, fractional, 0 },
        .{ 1 - fractional, 1, 0 },
        .{ 0, 1, fractional },
        .{ 0, 1 - fractional, 1 },
        .{ fractional, 0, 1 },
        .{ 1, 0, 1 - fractional },
    };

    const index = @mod(sector, 6);
    const r = lerp(1, 2 * hue_factors[index][0], s);
    const g = lerp(1, 2 * hue_factors[index][1], s);
    const b = lerp(1, 2 * hue_factors[index][2], s);

    return if (l < 0.5)
        .{
            .r = r * l,
            .g = g * l,
            .b = b * l,
        }
    else
        .{
            .r = lerp(r, 2, l) - 1,
            .g = lerp(g, 2, l) - 1,
            .b = lerp(b, 2, l) - 1,
        };
}

/// Converts RGB to HSL.
fn rgbToHsl(comptime T: type, rgb: Rgb(T)) Hsl(T) {
    comptime assert(@typeInfo(T) == .float);
    const c = rgb.clamp();
    const min = @min(c.r, @min(c.g, c.b));
    const max = @max(c.r, @max(c.g, c.b));
    const delta = max - min;

    const hue = if (delta == 0) 0 else blk: {
        if (max == c.r) {
            break :blk (c.g - c.b) / delta;
        } else if (max == c.g) {
            break :blk 2 + (c.b - c.r) / delta;
        } else {
            break :blk 4 + (c.r - c.g) / delta;
        }
    };

    const l = (max + min) / 2.0;
    const s = if (delta == 0) 0 else if (l < 0.5) delta / (2 * l) else delta / (2 - 2 * l);

    return .{
        .h = @mod(hue * 60.0, 360.0),
        .s = clamp(s, 0, 1) * 100.0,
        .l = clamp(l, 0, 1) * 100.0,
    };
}

/// Converts HSV to RGB.
fn hsvToRgb(comptime T: type, hsv: Hsv(T)) Rgb(T) {
    comptime assert(@typeInfo(T) == .float);
    const hue = clamp(hsv.h / 360, 0, 1);
    const sat = clamp(hsv.s / 100, 0, 1);
    const val = clamp(hsv.v / 100, 0, 1);

    if (sat == 0.0) {
        return .{ .r = val, .g = val, .b = val };
    }

    const sector = hue * 6;
    const index: i32 = @trunc(sector);
    const fractional = sector - @as(T, @floatFromInt(index));
    const p = val * (1 - sat);
    const q = val * (1 - (sat * fractional));
    const t = val * (1 - sat * (1 - fractional));
    const colors = [_][3]T{
        .{ val, t, p },
        .{ q, val, p },
        .{ p, val, t },
        .{ p, q, val },
        .{ t, p, val },
        .{ val, p, q },
    };
    const idx: usize = @intCast(@mod(index, 6));

    return .{
        .r = colors[idx][0],
        .g = colors[idx][1],
        .b = colors[idx][2],
    };
}

/// Converts HSV to HSL.
fn hsvToHsl(comptime T: type, hsv: Hsv(T)) Hsl(T) {
    comptime assert(@typeInfo(T) == .float);
    const s_v = hsv.s / 100.0;
    const v = hsv.v / 100.0;

    const l = v * (1.0 - s_v / 2.0);
    const s_l = if (l == 0 or l == 1) 0 else (v - l) / @min(l, 1 - l);

    return .{
        .h = hsv.h,
        .s = s_l * 100.0,
        .l = l * 100.0,
    };
}

/// Converts HSL to HSV.
fn hslToHsv(comptime T: type, hsl: Hsl(T)) Hsv(T) {
    comptime assert(@typeInfo(T) == .float);
    const s_l = hsl.s / 100.0;
    const l = hsl.l / 100.0;

    const v = l + s_l * @min(l, 1 - l);
    const s_v = if (v == 0) 0 else 2.0 * (1.0 - l / v);

    return .{
        .h = hsl.h,
        .s = s_v * 100.0,
        .v = v * 100.0,
    };
}

/// Converts linear RGB component to sRGB gamma (extended-range sign-preserving).
fn linearToGamma(comptime T: type, c: T) T {
    comptime assert(@typeInfo(T) == .float);
    const abs_c = @abs(c);
    const encoded = if (abs_c > srgb_linear_threshold)
        srgb_gamma_scale * pow(T, abs_c, 1.0 / srgb_gamma_exponent) - srgb_gamma_offset
    else
        abs_c * srgb_linear_slope;
    return std.math.copysign(encoded, c);
}

/// Converts sRGB gamma component to linear RGB (extended-range sign-preserving).
fn gammaToLinear(comptime T: type, c: T) T {
    comptime assert(@typeInfo(T) == .float);
    const abs_c = @abs(c);
    const linear = if (abs_c > srgb_gamma_threshold)
        pow(T, (abs_c + srgb_gamma_offset) / srgb_gamma_scale, srgb_gamma_exponent)
    else
        abs_c / srgb_linear_slope;
    return std.math.copysign(linear, c);
}

fn mat3Mul(comptime T: type, comptime m: [3][3]f64, a: T, b: T, c: T) [3]T {
    return .{
        @as(T, @floatCast(m[0][0])) * a + @as(T, @floatCast(m[0][1])) * b + @as(T, @floatCast(m[0][2])) * c,
        @as(T, @floatCast(m[1][0])) * a + @as(T, @floatCast(m[1][1])) * b + @as(T, @floatCast(m[1][2])) * c,
        @as(T, @floatCast(m[2][0])) * a + @as(T, @floatCast(m[2][1])) * b + @as(T, @floatCast(m[2][2])) * c,
    };
}

/// Converts RGB to XYZ.
fn rgbToXyz(comptime T: type, rgb: Rgb(T)) Xyz(T) {
    comptime assert(@typeInfo(T) == .float);
    const r = gammaToLinear(T, rgb.r);
    const g = gammaToLinear(T, rgb.g);
    const b = gammaToLinear(T, rgb.b);
    const xyz = mat3Mul(T, srgb_to_xyz, r, g, b);

    return .{
        .x = xyz[0] * 100,
        .y = xyz[1] * 100,
        .z = xyz[2] * 100,
    };
}

/// Converts XYZ to RGB (unclamped for float types; clamp occurs on integer conversion).
fn xyzToRgb(comptime T: type, xyz: Xyz(T)) Rgb(T) {
    comptime assert(@typeInfo(T) == .float);
    const linear = mat3Mul(T, xyz_to_srgb, xyz.x / 100, xyz.y / 100, xyz.z / 100);

    return .{
        .r = linearToGamma(T, linear[0]),
        .g = linearToGamma(T, linear[1]),
        .b = linearToGamma(T, linear[2]),
    };
}

/// CIELAB forward nonlinearity f(t) used by xyzToLab.
fn labForward(comptime T: type, t: T) T {
    return if (t > lab_epsilon) std.math.cbrt(t) else lab_kappa_div_116 * t + lab_delta;
}

/// Converts XYZ to Lab.
fn xyzToLab(comptime T: type, xyz: Xyz(T)) Lab(T) {
    comptime assert(@typeInfo(T) == .float);
    const fx = labForward(T, xyz.x / d65_x);
    const fy = labForward(T, xyz.y / d65_y);
    const fz = labForward(T, xyz.z / d65_z);

    return .{
        // L* is typically 0-100, but we only clamp to positive.
        .l = @max(0, 116.0 * fy - 16.0),
        // a* and b* are theoretically unbounded, though often within [-128, 127].
        // We remove the hard clamping to support wide-gamut colors.
        .a = 500.0 * (fx - fy),
        .b = 200.0 * (fy - fz),
    };
}

/// Converts Lab to XYZ.
fn labToXyz(comptime T: type, lab: Lab(T)) Xyz(T) {
    comptime assert(@typeInfo(T) == .float);
    const fy: f64 = (lab.l + 16.0) / 116.0;
    const fx: f64 = (lab.a / 500.0) + fy;
    const fz: f64 = fy - (lab.b / 200.0);

    const y3 = fy * fy * fy;
    const x3 = fx * fx * fx;
    const z3 = fz * fz * fz;

    const y = if (y3 > lab_epsilon) y3 else (fy - lab_delta) / lab_kappa_div_116;
    const x = if (x3 > lab_epsilon) x3 else (fx - lab_delta) / lab_kappa_div_116;
    const z = if (z3 > lab_epsilon) z3 else (fz - lab_delta) / lab_kappa_div_116;

    return .{
        .x = @floatCast(x * d65_x),
        .y = @floatCast(y * d65_y),
        .z = @floatCast(z * d65_z),
    };
}

/// Shared (a,b) -> (chroma, hue°) conversion for Lab→Lch and Oklab→Oklch.
fn cartesianToCylindrical(comptime T: type, a: T, b: T) struct { c: T, h: T } {
    return .{
        .c = @sqrt(a * a + b * b),
        .h = @mod(std.math.radiansToDegrees(std.math.atan2(b, a)), 360.0),
    };
}

/// Shared (chroma, hue°) -> (a, b) conversion for Lch→Lab and Oklch→Oklab.
fn cylindricalToCartesian(comptime T: type, c: T, h: T) struct { a: T, b: T } {
    const h_rad = std.math.degreesToRadians(h);
    return .{ .a = c * @cos(h_rad), .b = c * @sin(h_rad) };
}

/// Converts Lab to LCh.
fn labToLch(comptime T: type, lab: Lab(T)) Lch(T) {
    comptime assert(@typeInfo(T) == .float);
    const cyl = cartesianToCylindrical(T, lab.a, lab.b);
    return .{ .l = lab.l, .c = cyl.c, .h = cyl.h };
}

/// Converts LCh to Lab.
fn lchToLab(comptime T: type, lch: Lch(T)) Lab(T) {
    comptime assert(@typeInfo(T) == .float);
    const cart = cylindricalToCartesian(T, lch.c, lch.h);
    return .{ .l = lch.l, .a = cart.a, .b = cart.b };
}

/// Converts XYZ to LMS.
fn xyzToLms(comptime T: type, xyz: Xyz(T)) Lms(T) {
    comptime assert(@typeInfo(T) == .float);
    return .{
        .l = (0.8951 * xyz.x + 0.2664 * xyz.y - 0.1614 * xyz.z) / 100,
        .m = (-0.7502 * xyz.x + 1.7135 * xyz.y + 0.0367 * xyz.z) / 100,
        .s = (0.0389 * xyz.x - 0.0685 * xyz.y + 1.0296 * xyz.z) / 100,
    };
}

/// Converts LMS to XYZ.
fn lmsToXyz(comptime T: type, lms: Lms(T)) Xyz(T) {
    comptime assert(@typeInfo(T) == .float);
    return .{
        .x = 100 * (0.9869929 * lms.l - 0.1470543 * lms.m + 0.1599627 * lms.s),
        .y = 100 * (0.4323053 * lms.l + 0.5183603 * lms.m + 0.0492912 * lms.s),
        .z = 100 * (-0.0085287 * lms.l + 0.0400428 * lms.m + 0.9684867 * lms.s),
    };
}

/// Converts XYZ to Oklab.
fn xyzToOklab(comptime T: type, xyz: Xyz(T)) Oklab(T) {
    comptime assert(@typeInfo(T) == .float);
    const x = xyz.x / 100.0;
    const y = xyz.y / 100.0;
    const z = xyz.z / 100.0;

    const l_linear = 0.8189330101 * x + 0.3618667424 * y - 0.1288597137 * z;
    const m_linear = 0.0329845436 * x + 0.9293118715 * y + 0.0361456387 * z;
    const s_linear = 0.0482003018 * x + 0.2643662691 * y + 0.6338517070 * z;

    const l_dash = std.math.cbrt(l_linear);
    const m_dash = std.math.cbrt(m_linear);
    const s_dash = std.math.cbrt(s_linear);

    return .{
        .l = 0.2104542553 * l_dash + 0.7936177850 * m_dash - 0.0040720468 * s_dash,
        .a = 1.9779984951 * l_dash - 2.4285922050 * m_dash + 0.4505937099 * s_dash,
        .b = 0.0259040371 * l_dash + 0.7827717662 * m_dash - 0.8086757660 * s_dash,
    };
}

/// Converts Oklab to XYZ.
fn oklabToXyz(comptime T: type, oklab: Oklab(T)) Xyz(T) {
    comptime assert(@typeInfo(T) == .float);
    const l_dash = oklab.l + 0.3963377774 * oklab.a + 0.2158037573 * oklab.b;
    const m_dash = oklab.l - 0.1055613458 * oklab.a - 0.0638541728 * oklab.b;
    const s_dash = oklab.l - 0.0894841775 * oklab.a - 1.2914855480 * oklab.b;

    const l_linear = l_dash * l_dash * l_dash;
    const m_linear = m_dash * m_dash * m_dash;
    const s_linear = s_dash * s_dash * s_dash;

    return .{
        .x = 100.0 * (1.2270138511 * l_linear - 0.5577999807 * m_linear + 0.2812561490 * s_linear),
        .y = 100.0 * (-0.0405801784 * l_linear + 1.1122568696 * m_linear - 0.0716766787 * s_linear),
        .z = 100.0 * (-0.0763812845 * l_linear - 0.4214819784 * m_linear + 1.5861632204 * s_linear),
    };
}

/// Converts Oklab to Oklch.
fn oklabToOklch(comptime T: type, oklab: Oklab(T)) Oklch(T) {
    comptime assert(@typeInfo(T) == .float);
    const cyl = cartesianToCylindrical(T, oklab.a, oklab.b);
    return .{ .l = oklab.l, .c = cyl.c, .h = cyl.h };
}

/// Converts Oklch to Oklab.
fn oklchToOklab(comptime T: type, oklch: Oklch(T)) Oklab(T) {
    comptime assert(@typeInfo(T) == .float);
    const cart = cylindricalToCartesian(T, oklch.c, oklch.h);
    return .{ .l = oklch.l, .a = cart.a, .b = cart.b };
}

/// Converts XYZ to XYB.
fn xyzToXyb(comptime T: type, xyz: Xyz(T)) Xyb(T) {
    comptime assert(@typeInfo(T) == .float);
    const linear = mat3Mul(T, xyz_to_srgb, xyz.x / 100, xyz.y / 100, xyz.z / 100);
    const r = linear[0];
    const g = linear[1];
    const b = linear[2];

    const l = @max(0, 0.30 * r + 0.622 * g + 0.078 * b + xyb_bias);
    const m = @max(0, 0.23 * r + 0.692 * g + 0.078 * b + xyb_bias);
    const s = @max(0, 0.24342268924547819 * r + 0.20476744424496821 * g + 0.5518098665095536 * b + xyb_bias);

    const l_dash = std.math.cbrt(l) - xyb_cbrt_bias_encode;
    const m_dash = std.math.cbrt(m) - xyb_cbrt_bias_encode;
    const s_dash = std.math.cbrt(s) - xyb_cbrt_bias_encode;

    return .{
        .x = 0.5 * (l_dash - m_dash),
        .y = 0.5 * (l_dash + m_dash),
        .b = s_dash,
    };
}

/// Converts XYB to XYZ.
fn xybToXyz(comptime T: type, xyb: Xyb(T)) Xyz(T) {
    comptime assert(@typeInfo(T) == .float);
    const l_dash = xyb.y + xyb.x;
    const m_dash = xyb.y - xyb.x;
    const s_dash = xyb.b;

    const l_cbrt = l_dash + xyb_cbrt_bias_decode;
    const m_cbrt = m_dash + xyb_cbrt_bias_decode;
    const s_cbrt = s_dash + xyb_cbrt_bias_decode;

    const l = (l_cbrt * l_cbrt * l_cbrt) - xyb_bias;
    const m = (m_cbrt * m_cbrt * m_cbrt) - xyb_bias;
    const s = (s_cbrt * s_cbrt * s_cbrt) - xyb_bias;

    const r = 11.031566901960783 * l - 9.866943921568629 * m - 0.16462299647058826 * s;
    const g = -3.254147380392157 * l + 4.418770392156863 * m - 0.16462299647058826 * s;
    const b = -3.6588512862745097 * l + 2.7129230470588235 * m + 1.9459282392156863 * s;

    const xyz = mat3Mul(T, srgb_to_xyz, r, g, b);
    return .{
        .x = xyz[0] * 100,
        .y = xyz[1] * 100,
        .z = xyz[2] * 100,
    };
}

/// Converts RGB to XYB directly, skipping the XYZ round-trip.
fn rgbToXyb(comptime T: type, rgb: Rgb(T)) Xyb(T) {
    comptime assert(@typeInfo(T) == .float);
    const r = gammaToLinear(T, rgb.r);
    const g = gammaToLinear(T, rgb.g);
    const b = gammaToLinear(T, rgb.b);

    const l = @max(0, 0.30 * r + 0.622 * g + 0.078 * b + xyb_bias);
    const m = @max(0, 0.23 * r + 0.692 * g + 0.078 * b + xyb_bias);
    const s = @max(0, 0.24342268924547819 * r + 0.20476744424496821 * g + 0.5518098665095536 * b + xyb_bias);

    const l_dash = std.math.cbrt(l) - xyb_cbrt_bias_encode;
    const m_dash = std.math.cbrt(m) - xyb_cbrt_bias_encode;
    const s_dash = std.math.cbrt(s) - xyb_cbrt_bias_encode;

    return .{
        .x = 0.5 * (l_dash - m_dash),
        .y = 0.5 * (l_dash + m_dash),
        .b = s_dash,
    };
}

/// Converts XYB to RGB directly, skipping the XYZ round-trip.
fn xybToRgb(comptime T: type, xyb: Xyb(T)) Rgb(T) {
    comptime assert(@typeInfo(T) == .float);
    const l_dash = xyb.y + xyb.x;
    const m_dash = xyb.y - xyb.x;
    const s_dash = xyb.b;

    const l_cbrt = l_dash + xyb_cbrt_bias_decode;
    const m_cbrt = m_dash + xyb_cbrt_bias_decode;
    const s_cbrt = s_dash + xyb_cbrt_bias_decode;

    const l = (l_cbrt * l_cbrt * l_cbrt) - xyb_bias;
    const m = (m_cbrt * m_cbrt * m_cbrt) - xyb_bias;
    const s = (s_cbrt * s_cbrt * s_cbrt) - xyb_bias;

    const r = 11.031566901960783 * l - 9.866943921568629 * m - 0.16462299647058826 * s;
    const g = -3.254147380392157 * l + 4.418770392156863 * m - 0.16462299647058826 * s;
    const b = -3.6588512862745097 * l + 2.7129230470588235 * m + 1.9459282392156863 * s;

    return .{
        .r = linearToGamma(T, r),
        .g = linearToGamma(T, g),
        .b = linearToGamma(T, b),
    };
}

// ============================================================================
// TESTS
// ============================================================================

/// Internal test helper for round-trip color conversion.
fn testRoundTripConversion(from: Rgb(u8), to: anytype) !void {
    const Dest = @TypeOf(to);
    const T = switch (@typeInfo(Dest)) {
        .@"struct" => |info| info.field_types[0], // Assumes first field is component type, consistent with rest of file
        else => @compileError("Invalid test destination type"),
    };
    const target_space = comptime ColorSpace.tag(Dest);

    const converted = from.as(f64).to(target_space).as(T);
    if (@typeInfo(T) == .float) {
        inline for (comptime structFields(Dest)) |field| {
            try expectApproxEqAbs(@field(to, field.name), @field(converted, field.name), 1e-12);
        }
    } else {
        try expectEqualDeep(to, converted);
    }

    const Source = @TypeOf(from);
    const U = switch (@typeInfo(Source)) {
        .@"struct" => |info| info.field_types[0],
        else => @compileError("Invalid test source type"),
    };

    const recovered = converted.as(f64).to(ColorSpace.tag(Source)).as(U);
    try expectEqualDeep(from, recovered);
}

test "Rgb.to: grayscale" {
    try expectEqual((Rgb(u8){ .r = 128, .g = 128, .b = 128 }).to(.gray), Gray(u8){ .y = 128 });
    try expectEqual((Rgb(u8){ .r = 255, .g = 0, .b = 0 }).to(.gray), Gray(u8){ .y = 54 });
    try expectEqual((Hsl(f64){ .h = 0, .s = 100, .l = 50 }).to(.gray).as(u8), Gray(u8){ .y = 54 });
    try expectEqual((Hsv(f64){ .h = 0, .s = 100, .v = 50 }).to(.gray).as(u8), Gray(u8){ .y = 27 });
    try expectEqual((Lab(f64){ .l = 50, .a = 0, .b = 0 }).to(.gray).as(u8), Gray(u8){ .y = 119 });
}

test "Gray.invert: inverts luminance" {
    const gray = Gray(u8){ .y = 100 };
    try expectEqual(gray.invert(), Gray(u8){ .y = 155 });
    const gray_f = Gray(f32){ .y = 0.2 };
    try expectApproxEqAbs(gray_f.invert().y, 0.8, 0.00001);
}

test "isColor: scalar colors" {
    try expect(isColor(u8));
    try expect(isColor(f32));
    try expect(isColor(f64));
    try expect(!isColor(u16));

    try expectEqualDeep(convertColor(Rgb(u8), @as(u8, 128)), Rgb(u8){ .r = 128, .g = 128, .b = 128 });
    try expectEqualDeep(convertColor(Rgb(u8), @as(f64, 0.5)), Rgb(u8){ .r = 128, .g = 128, .b = 128 });

    try expectApproxEqAbs(convertColor(f64, @as(u8, 128)), 128.0 / 255.0, 0.0000001);
    try expectEqual(convertColor(u8, @as(f64, 0.5)), @as(u8, 128));
    try expectApproxEqAbs(convertColor(f64, @as(f32, 0.25)), 0.25, 0.0000001);
}

test "Rgb.initHex: round-trips with hex" {
    try expectEqualDeep(Rgb(u8).initHex(0x4e008e), Rgb(u8){ .r = 78, .g = 0, .b = 142 });
    try expectEqualDeep(Rgb(u8).initHex(0x000000), Rgb(u8){ .r = 0, .g = 0, .b = 0 });
    try expectEqualDeep(Rgb(u8).initHex(0xffffff), Rgb(u8){ .r = 255, .g = 255, .b = 255 });
    try expectEqualDeep(Rgb(u8).initHex(0xff0000), Rgb(u8){ .r = 255, .g = 0, .b = 0 });
    try expectEqualDeep(Rgb(u8).initHex(0x00ff00), Rgb(u8){ .r = 0, .g = 255, .b = 0 });
    try expectEqualDeep(Rgb(u8).initHex(0x0000ff), Rgb(u8){ .r = 0, .g = 0, .b = 255 });
    try expectEqualDeep(Rgb(u8).initHex(0x808080), Rgb(u8){ .r = 128, .g = 128, .b = 128 });

    const black: Rgb(u8) = .{ .r = 0, .g = 0, .b = 0 };
    try expectEqual(black.hex(), 0x000000);
    const white: Rgb(u8) = .{ .r = 255, .g = 255, .b = 255 };
    try expectEqual(white.hex(), 0xffffff);
    const red: Rgb(u8) = .{ .r = 255, .g = 0, .b = 0 };
    try expectEqual(red.hex(), 0xff0000);
    const purple: Rgb(u8) = .{ .r = 78, .g = 0, .b = 142 };
    try expectEqual(purple.hex(), 0x4e008e);

    const test_colors = [_]u24{ 0x123456, 0xabcdef, 0x987654, 0xfedcba, 0x111111, 0xeeeeee };
    for (test_colors) |hex_color| {
        const rgb: Rgb(u8) = .initHex(hex_color);
        try expectEqual(rgb.hex(), hex_color);
    }

    try expectEqualDeep(Rgb(u8).initHex(0x000000), Rgb(u8).black);
    try expectEqualDeep(Rgb(u8).initHex(0xffffff), Rgb(u8).white);
}

test "Rgba.initHex: round-trips with hex" {
    try expectEqualDeep(Rgba(u8).initHex(0x4e008eff), Rgba(u8){ .r = 78, .g = 0, .b = 142, .a = 255 });
    try expectEqualDeep(Rgba(u8).initHex(0x000000ff), Rgba(u8){ .r = 0, .g = 0, .b = 0, .a = 255 });
    try expectEqualDeep(Rgba(u8).initHex(0xffffff00), Rgba(u8){ .r = 255, .g = 255, .b = 255, .a = 0 });
    try expectEqualDeep(Rgba(u8).initHex(0xff000080), Rgba(u8){ .r = 255, .g = 0, .b = 0, .a = 128 });
    try expectEqualDeep(Rgba(u8).initHex(0x00ff00c0), Rgba(u8){ .r = 0, .g = 255, .b = 0, .a = 192 });
    try expectEqualDeep(Rgba(u8).initHex(0x0000ff40), Rgba(u8){ .r = 0, .g = 0, .b = 255, .a = 64 });

    const purple_alpha: Rgba(u8) = .{ .r = 78, .g = 0, .b = 142, .a = 255 };
    try expectEqual(purple_alpha.hex(), 0x4e008eff);

    const transparent_white: Rgba(u8) = .{ .r = 255, .g = 255, .b = 255, .a = 0 };
    try expectEqual(transparent_white.hex(), 0xffffff00);

    const semi_red: Rgba(u8) = .{ .r = 255, .g = 0, .b = 0, .a = 128 };
    try expectEqual(semi_red.hex(), 0xff000080);

    const test_colors = [_]u32{ 0x12345678, 0xabcdef90, 0x98765432, 0xfedcba01, 0x11111111, 0xeeeeeeee };
    for (test_colors) |hex_color| {
        const rgba: Rgba(u8) = .initHex(hex_color);
        try expectEqual(rgba.hex(), hex_color);
    }

    try expectEqualDeep(Rgba(u8).initHex(0x00000000), Rgba(u8).transparent);
    try expectEqualDeep(Rgba(u8).initHex(0x000000ff), Rgba(u8).black);
    try expectEqualDeep(Rgba(u8).initHex(0xffffffff), Rgba(u8).white);
}

test "Rgb.to: primary colors" {
    // red: 0xff0000
    try testRoundTripConversion(.{ .r = 255, .g = 0, .b = 0 }, Hsl(f64){ .h = 0, .s = 100, .l = 50 });
    try testRoundTripConversion(.{ .r = 255, .g = 0, .b = 0 }, Hsv(f64){ .h = 0, .s = 100, .v = 100 });
    try testRoundTripConversion(.{ .r = 255, .g = 0, .b = 0 }, Lab(f64){ .l = 53.23711559542936, .a = 80.09011352310385, .b = 67.20326351172213 });
    // green: 0x00ff00
    try testRoundTripConversion(.{ .r = 0, .g = 255, .b = 0 }, Hsl(f64){ .h = 120, .s = 100, .l = 50 });
    try testRoundTripConversion(.{ .r = 0, .g = 255, .b = 0 }, Hsv(f64){ .h = 120, .s = 100, .v = 100 });
    try testRoundTripConversion(.{ .r = 0, .g = 255, .b = 0 }, Lab(f64){ .l = 87.73551910966, .a = -86.181596890399, .b = 83.18662027363 });
    // blue: 0x0000ff
    try testRoundTripConversion(.{ .r = 0, .g = 0, .b = 255 }, Hsl(f64){ .h = 240, .s = 100, .l = 50 });
    try testRoundTripConversion(.{ .r = 0, .g = 0, .b = 255 }, Hsv(f64){ .h = 240, .s = 100, .v = 100 });
    try testRoundTripConversion(.{ .r = 0, .g = 0, .b = 255 }, Lab(f64){ .l = 32.30087290398019, .a = 79.19527030740409, .b = -107.85546553974264 });
}

test "Rgb.to: secondary colors" {
    // cyan: 0x00ffff
    try testRoundTripConversion(.{ .r = 0, .g = 255, .b = 255 }, Hsl(f64){ .h = 180, .s = 100, .l = 50 });
    try testRoundTripConversion(.{ .r = 0, .g = 255, .b = 255 }, Hsv(f64){ .h = 180, .s = 100, .v = 100 });
    try testRoundTripConversion(.{ .r = 0, .g = 255, .b = 255 }, Lab(f64){ .l = 91.11475231670536, .a = -48.07888838697738, .b = -14.128985262449456 });
    // magenta: 0xff00ff
    try testRoundTripConversion(.{ .r = 255, .g = 0, .b = 255 }, Hsl(f64){ .h = 300, .s = 100, .l = 50 });
    try testRoundTripConversion(.{ .r = 255, .g = 0, .b = 255 }, Hsv(f64){ .h = 300, .s = 100, .v = 100 });
    try testRoundTripConversion(.{ .r = 255, .g = 0, .b = 255 }, Lab(f64){ .l = 60.32273135455138, .a = 98.23744381318438, .b = -60.828910231043935 });
    // yellow: 0xffff00
    try testRoundTripConversion(.{ .r = 255, .g = 255, .b = 0 }, Hsl(f64){ .h = 60, .s = 100, .l = 50 });
    try testRoundTripConversion(.{ .r = 255, .g = 255, .b = 0 }, Hsv(f64){ .h = 60, .s = 100, .v = 100 });
    try testRoundTripConversion(.{ .r = 255, .g = 255, .b = 0 }, Lab(f64){ .l = 97.138559341797, .a = -21.559970814535145, .b = 94.48384001557015 });
}

test "Rgb.to: complementary colors" {
    // orange: 0xff8800
    try testRoundTripConversion(.{ .r = 255, .g = 136, .b = 0 }, Hsl(f64){ .h = 32, .s = 100, .l = 50 });
    try testRoundTripConversion(.{ .r = 255, .g = 136, .b = 0 }, Hsv(f64){ .h = 32, .s = 100, .v = 100 });
    try testRoundTripConversion(.{ .r = 255, .g = 136, .b = 0 }, Lab(f64){ .l = 68.65804401988937, .a = 38.839212340679275, .b = 74.98473247126154 });
    // purple: 0x800080
    try testRoundTripConversion(.{ .r = 128, .g = 0, .b = 128 }, Hsl(f64){ .h = 300, .s = 100, .l = 25.098039215686274 });
    try testRoundTripConversion(.{ .r = 128, .g = 0, .b = 128 }, Hsv(f64){ .h = 300, .s = 100, .v = 50.19607843137255 });
    try testRoundTripConversion(.{ .r = 128, .g = 0, .b = 128 }, Lab(f64){ .l = 29.78377834493743, .a = 58.929774562475224, .b = -36.48948738541353 });
}

test "Rgb.to: neutral colors" {
    // white: 0xffffff
    try testRoundTripConversion(.{ .r = 255, .g = 255, .b = 255 }, Hsl(f64){ .h = 0, .s = 0, .l = 100 });
    try testRoundTripConversion(.{ .r = 255, .g = 255, .b = 255 }, Hsv(f64){ .h = 0, .s = 0, .v = 100 });
    try testRoundTripConversion(.{ .r = 255, .g = 255, .b = 255 }, Lab(f64){ .l = 100, .a = 0, .b = 0 });
    // gray: 0x808080
    try testRoundTripConversion(.{ .r = 128, .g = 128, .b = 128 }, Hsl(f64){ .h = 0, .s = 0, .l = 50.19607843137255 });
    try testRoundTripConversion(.{ .r = 128, .g = 128, .b = 128 }, Hsv(f64){ .h = 0, .s = 0, .v = 50.19607843137255 });
    try testRoundTripConversion(.{ .r = 128, .g = 128, .b = 128 }, Lab(f64){ .l = 53.58501345216902, .a = 0, .b = 0 });
    // black: 0x000000
    try testRoundTripConversion(.{ .r = 0, .g = 0, .b = 0 }, Hsl(f64){ .h = 0, .s = 0, .l = 0 });
    try testRoundTripConversion(.{ .r = 0, .g = 0, .b = 0 }, Hsv(f64){ .h = 0, .s = 0, .v = 0 });
    try testRoundTripConversion(.{ .r = 0, .g = 0, .b = 0 }, Lab(f64){ .l = 0, .a = 0, .b = 0 });
}

test "Rgb.to: pastel colors" {
    // pale_pink: 0xffd3ba
    try testRoundTripConversion(.{ .r = 255, .g = 211, .b = 186 }, Hsl(f64){ .h = 21.739130434782602, .s = 100, .l = 86.47058823529412 });
    try testRoundTripConversion(.{ .r = 255, .g = 211, .b = 186 }, Hsv(f64){ .h = 21.739130434782602, .s = 27.058823529411768, .v = 100 });
    try testRoundTripConversion(.{ .r = 255, .g = 211, .b = 186 }, Lab(f64){ .l = 87.67665172121391, .a = 11.836959924994005, .b = 18.170699346297624 });
    // mint_green: 0x96fa96
    try testRoundTripConversion(.{ .r = 150, .g = 250, .b = 150 }, Hsl(f64){ .h = 120, .s = 90.90909090909089, .l = 78.43137254901961 });
    try testRoundTripConversion(.{ .r = 150, .g = 250, .b = 150 }, Hsv(f64){ .h = 120, .s = 40, .v = 98.0392156862745 });
    try testRoundTripConversion(.{ .r = 150, .g = 250, .b = 150 }, Lab(f64){ .l = 90.34702194751733, .a = -48.75556377885027, .b = 38.97367202491176 });
    // sky_blue: #8ad1ed
    try testRoundTripConversion(.{ .r = 138, .g = 209, .b = 237 }, Hsl(f64){ .h = 196.96969696969697, .s = 73.33333333333336, .l = 73.52941176470588 });
    try testRoundTripConversion(.{ .r = 138, .g = 209, .b = 237 }, Hsv(f64){ .h = 196.96969696969697, .s = 41.77215189873419, .v = 92.94117647058823 });
    try testRoundTripConversion(.{ .r = 138, .g = 209, .b = 237 }, Lab(f64){ .l = 80.24533974568027, .a = -15.120513504704391, .b = -20.757841696322533 });
}

test "Rgb.to: vivid colors" {
    // hot_pink: #ff66b3
    try testRoundTripConversion(.{ .r = 255, .g = 102, .b = 179 }, Hsl(f64){ .h = 329.80392156862746, .s = 99.99999999999997, .l = 70 });
    try testRoundTripConversion(.{ .r = 255, .g = 102, .b = 179 }, Hsv(f64){ .h = 329.80392156862746, .s = 60, .v = 100 });
    try testRoundTripConversion(.{ .r = 255, .g = 102, .b = 179 }, Lab(f64){ .l = 64.97888299079604, .a = 65.39291632184147, .b = -10.837806282060015 });
    // lime_green:#31cc31
    try testRoundTripConversion(.{ .r = 49, .g = 204, .b = 49 }, Hsl(f64){ .h = 120, .s = 61.26482213438735, .l = 49.6078431372549 });
    try testRoundTripConversion(.{ .r = 49, .g = 204, .b = 49 }, Hsv(f64){ .h = 120, .s = 75.98039215686275, .v = 80 });
    try testRoundTripConversion(.{ .r = 49, .g = 204, .b = 49 }, Lab(f64){ .l = 72.26768460854106, .a = -67.03167857171138, .b = 61.43008313446765 });
    // electric_blue: #80dfff
    try testRoundTripConversion(.{ .r = 128, .g = 223, .b = 255 }, Hsl(f64){ .h = 195.11811023622047, .s = 100, .l = 75.09803921568627 });
    try testRoundTripConversion(.{ .r = 128, .g = 223, .b = 255 }, Hsv(f64){ .h = 195.11811023622047, .s = 49.80392156862745, .v = 100 });
    try testRoundTripConversion(.{ .r = 128, .g = 223, .b = 255 }, Lab(f64){ .l = 84.26803682964486, .a = -19.77510316090736, .b = -24.2425176559802 });
}

test "Rgb.format: colored output" {
    const red: Rgb(u8) = .{ .r = 255, .g = 0, .b = 0 };
    var buffer: [512]u8 = undefined;
    var stream: Io.Writer = .fixed(&buffer);

    try red.format(&stream);
    const result_red = buffer[0..stream.end];
    const expected_red = "\x1b[1m\x1b[38;2;0;0;0m\x1b[48;2;255;0;0mRgb(u8){ .r = 255, .g = 0, .b = 0 }\x1b[0m";
    try expectEqualStrings(expected_red, result_red);
}

test "Rgb.to: 100 random colors round-trip" {
    const io = std.testing.io;
    const rng_impl: std.Random.IoSource = .{ .io = io };
    const seed = rng_impl.interface().int(u64);
    var prng: std.Random.DefaultPrng = .init(seed);
    var random = prng.random();
    for (0..100) |_| {
        const rgb: Rgb(u8) = .{ .r = random.int(u8), .g = random.int(u8), .b = random.int(u8) };
        const rgb_from_hsl = rgb.as(f64).to(.hsl).to(.rgb).as(u8);
        try expectEqualDeep(rgb, rgb_from_hsl);
        const rgb_from_hsv = rgb.as(f64).to(.hsv).to(.rgb).as(u8);
        try expectEqualDeep(rgb, rgb_from_hsv);
        const rgb_from_xyz = rgb.as(f64).to(.xyz).to(.rgb).as(u8);
        try expectEqualDeep(rgb, rgb_from_xyz);
        const rgb_from_lab = rgb.as(f64).to(.lab).to(.rgb).as(u8);
        try expectEqualDeep(rgb, rgb_from_lab);
        const rgb_from_lch = rgb.as(f64).to(.lch).to(.rgb).as(u8);
        try expectEqualDeep(rgb, rgb_from_lch);
        const rgb_from_oklab = rgb.as(f64).to(.oklab).to(.rgb).as(u8);
        try expectEqualDeep(rgb, rgb_from_oklab);
        const rgb_from_oklch = rgb.as(f64).to(.oklch).to(.rgb).as(u8);
        try expectEqualDeep(rgb, rgb_from_oklch);
        const rgb_from_xyb = rgb.as(f64).to(.xyb).to(.rgb).as(u8);
        try expectEqualDeep(rgb, rgb_from_xyb);
        const rgb_from_lms = rgb.as(f64).to(.lms).to(.rgb).as(u8);
        try expectEqualDeep(rgb, rgb_from_lms);
        const rgb_from_ycbcr = rgb.as(f64).to(.ycbcr).to(.rgb).as(u8);
        try expectEqualDeep(rgb, rgb_from_ycbcr);
        const rgb_from_ycbcr2 = rgb.to(.ycbcr).to(.rgb);
        try expectApproxEqAbs(@as(f32, rgb.r), @as(f32, rgb_from_ycbcr2.r), 1);
        try expectApproxEqAbs(@as(f32, rgb.g), @as(f32, rgb_from_ycbcr2.g), 1);
        try expectApproxEqAbs(@as(f32, rgb.b), @as(f32, rgb_from_ycbcr2.b), 1);
        const rgb_from_inv = rgb.invert().invert();
        try expectEqualDeep(rgb, rgb_from_inv);
    }
}

test "Rgb.to: cmyk round-trips u8 colors" {
    // Step 5 hits 0 and 255.
    for (0..52) |r| for (0..52) |g| for (0..52) |b| {
        const rgb: Rgb(u8) = .{ .r = @intCast(r * 5), .g = @intCast(g * 5), .b = @intCast(b * 5) };
        try expectEqualDeep(rgb, rgb.to(.cmyk).to(.rgb));
    };
}

test "Cmyk.to: known values" {
    try expectEqualDeep(Cmyk(u8){ .c = 0, .m = 0, .y = 0, .k = 255 }, Rgb(u8).black.to(.cmyk));
    try expectEqualDeep(Cmyk(u8){ .c = 0, .m = 0, .y = 0, .k = 0 }, Rgb(u8).white.to(.cmyk));
    try expectEqualDeep(Cmyk(u8){ .c = 0, .m = 255, .y = 255, .k = 0 }, Rgb(u8).red.to(.cmyk));
    // Matches Pillow's CMYK -> RGB conversion.
    const ink: Cmyk(u8) = .{ .c = 51, .m = 102, .y = 153, .k = 64 };
    try expectEqualDeep(Rgb(u8){ .r = 153, .g = 115, .b = 76 }, ink.to(.rgb));
    try expectEqualDeep(Rgb(u8).black, (Cmyk(u8){ .c = 10, .m = 200, .y = 30, .k = 255 }).to(.rgb));

    const f = ink.as(f64);
    try expectApproxEqAbs(0.2, f.c, 1e-12);
    try expectEqualDeep(ink, f.as(u8));
    try expectEqualDeep(Rgb(u8){ .r = 153, .g = 115, .b = 76 }, f.to(.rgb).as(u8));

    const exact: Cmyk(f64) = .{ .c = 0.2, .m = 0.4, .y = 0.6, .k = 0.25 };
    const rgb_f = exact.to(.rgb);
    try expectApproxEqAbs(0.6, rgb_f.r, 1e-12);
    // Black generation moves the shared gray into K.
    const back = rgb_f.to(.cmyk);
    try expectApproxEqAbs(0, back.c, 1e-12);
    try expectApproxEqAbs(0.25, back.m, 1e-12);
    try expectApproxEqAbs(0.5, back.y, 1e-12);
    try expectApproxEqAbs(0.4, back.k, 1e-12);
    try expectEqualDeep(Cmyk(f64){ .c = 0, .m = 0, .y = 0, .k = 1 }, Rgb(f64).black.to(.cmyk));
}

test "Rgba.blend: Xyz blend matches RGB blend" {
    const base_rgb = Rgb(f32){ .r = 0.47, .g = 0.39, .b = 0.31 };
    const overlay = Rgba(f32){ .r = 0.78, .g = 0.20, .b = 0.59, .a = 0.5 };

    const blended_xyz = base_rgb.to(.xyz).to(.rgba).blend(overlay, Blending.normal);
    const blended_rgb = base_rgb.blend(overlay, Blending.normal);

    try expectApproxEqAbs(blended_rgb.r, blended_xyz.to(.rgb).r, 0.001);
    try expectApproxEqAbs(blended_rgb.g, blended_xyz.to(.rgb).g, 0.001);
    try expectApproxEqAbs(blended_rgb.b, blended_xyz.to(.rgb).b, 0.001);
}

test "Hsv.to: round-trips with rgb" {
    const red_hsv: Hsv(f32) = .{ .h = 0, .s = 100, .v = 100 };
    const red_rgb_u8: Rgb(u8) = red_hsv.to(.rgb).as(u8);
    try expectEqualDeep(red_rgb_u8, Rgb(u8){ .r = 255, .g = 0, .b = 0 });

    const red_rgb_f32: Rgb(f32) = red_hsv.to(.rgb);
    try expectEqualDeep(red_rgb_f32, Rgb(f32){ .r = 1, .g = 0, .b = 0 });

    const red_u8 = Rgb(u8){ .r = 255, .g = 0, .b = 0 };
    const red_hsv_recovered: Hsv(f32) = red_u8.as(f32).to(.hsv);
    try expectEqualDeep(red_hsv_recovered, red_hsv);
}

test "Rgba.fade: scales alpha" {
    const red = Rgba(u8){ .r = 255, .g = 0, .b = 0, .a = 255 };
    try expectEqualDeep(red.fade(0.5), Rgba(u8){ .r = 255, .g = 0, .b = 0, .a = 127 });
    try expectEqualDeep(red.fade(0), Rgba(u8){ .r = 255, .g = 0, .b = 0, .a = 0 });
    try expectEqualDeep(red.fade(1), red);

    const blue = Rgba(f32){ .r = 0, .g = 0, .b = 1, .a = 0.8 };
    const faded_blue = blue.fade(0.5);
    try expectApproxEqAbs(faded_blue.a, 0.4, 0.0001);
    try expectEqual(faded_blue.r, 0);
    try expectEqual(faded_blue.b, 1);
}

test "Rgb.luma: known values" {
    // Test known luma values
    const white = Rgb(u8).white;
    try expectApproxEqAbs(white.luma(), 1.0, 0.001);

    const black = Rgb(u8).black;
    try expectApproxEqAbs(black.luma(), 0.0, 0.001);

    const red = Rgb(u8).red; // 0.2126
    try expectApproxEqAbs(red.luma(), 0.2126, 0.001);

    const green = Rgb(u8).green; // 0.7152
    try expectApproxEqAbs(green.luma(), 0.7152, 0.001);

    const blue = Rgb(u8).blue; // 0.0722
    try expectApproxEqAbs(blue.luma(), 0.0722, 0.001);

    // Rgba should ignore alpha
    const red_alpha = Rgba(u8){ .r = 255, .g = 0, .b = 0, .a = 128 };
    try expectApproxEqAbs(red_alpha.luma(), 0.2126, 0.001);
}

test "Rgb.apcaContrast: matches the APCA reference values" {
    // From the apca-w3 0.0.98G-4g README and test suite.
    const gray = Rgb(u8).initHex(0x888888);
    const silver = Rgb(u8).initHex(0xaaaaaa);
    try expectApproxEqAbs(106.04, Rgb(u8).black.apcaContrast(.white), 0.01);
    try expectApproxEqAbs(-107.88, Rgb(u8).white.apcaContrast(.black), 0.01);
    try expectApproxEqAbs(63.06, gray.apcaContrast(.white), 0.01);
    try expectApproxEqAbs(-68.54, Rgb(u8).white.apcaContrast(gray), 0.01);
    try expectApproxEqAbs(58.15, Rgb(u8).black.apcaContrast(silver), 0.01);
    try expectApproxEqAbs(-56.24, silver.apcaContrast(.black), 0.01);
    try expectEqual(0, gray.apcaContrast(gray));
    try expectApproxEqAbs(gray.apcaContrast(.white), gray.as(f32).apcaContrast(.white), 1e-4);
    try expectEqual(gray.apcaContrast(.white), gray.withAlpha(10).apcaContrast(.white));
}

test "Rgb.wcagContrast: matches known ratios" {
    const gray = Rgb(u8).initHex(0x767676);
    try expectApproxEqAbs(21, Rgb(u8).black.wcagContrast(.white), 1e-9);
    try expectEqual(1, gray.wcagContrast(gray));
    try expectApproxEqAbs(4.54, gray.wcagContrast(.white), 0.005);
    try expectEqual(gray.wcagContrast(.white), Rgb(u8).white.wcagContrast(gray));
    try expectApproxEqAbs(gray.wcagContrast(.white), gray.as(f32).wcagContrast(.white), 1e-4);
    try expectEqual(gray.wcagContrast(.white), gray.withAlpha(10).wcagContrast(.white));
}

test "Rgba.invert: keeps alpha" {
    const white_transparent = Rgba(u8){ .r = 255, .g = 255, .b = 255, .a = 0 };
    try expectEqualDeep(white_transparent.invert(), Rgba(u8){ .r = 0, .g = 0, .b = 0, .a = 0 });

    const mixed = Rgba(u8){ .r = 100, .g = 150, .b = 200, .a = 255 };
    try expectEqualDeep(mixed.invert(), Rgba(u8){ .r = 155, .g = 105, .b = 55, .a = 255 });
}

test "Color.to: float union" {
    const red_rgb = Rgb(f32).red;
    const any_color = Color(f32){ .rgb = red_rgb };

    // Test conversion through union
    const as_hsv: Hsv(f32) = any_color.to(.hsv);
    try expectApproxEqAbs(as_hsv.h, 0, 0.001);
    try expectApproxEqAbs(as_hsv.s, 100, 0.001);
    try expectApproxEqAbs(as_hsv.v, 100, 0.001);
}

test "convertColor: clamps out-of-range inputs" {
    // Negative float should clamp to 0
    try expectEqual(convertColor(u8, @as(f32, -0.5)), @as(u8, 0));
    // Float > 1 should clamp to 255
    try expectEqual(convertColor(u8, @as(f32, 1.5)), @as(u8, 255));

    const rgb_over = Rgb(f32){ .r = 1.2, .g = -0.2, .b = 0.5 };
    const rgb_u8 = rgb_over.as(u8);
    try expectEqual(rgb_u8.r, 255);
    try expectEqual(rgb_u8.g, 0);
    try expectEqual(rgb_u8.b, 128);
}

test "Rgb.to: f64 round-trip precision" {
    const samples = [_]Rgb(f64){
        .{ .r = 0, .g = 0, .b = 0 },
        .{ .r = 1, .g = 1, .b = 1 },
        .{ .r = 0.5, .g = 0.5, .b = 0.5 },
        .{ .r = 0.25, .g = 0.75, .b = 0.1 },
        .{ .r = 0.01, .g = 0.02, .b = 0.03 },
    };
    for (samples) |rgb| {
        inline for (.{ .xyz, .lab, .lch }) |space| {
            const back = rgb.to(space).to(.rgb);
            try expectApproxEqAbs(rgb.r, back.r, 1e-12);
            try expectApproxEqAbs(rgb.g, back.g, 1e-12);
            try expectApproxEqAbs(rgb.b, back.b, 1e-12);
        }
    }
}

test "Lab.to: preserves out-of-gamut float Rgb and clamps on u8" {
    // Saturated green in Lab that falls outside the sRGB gamut (negative R).
    const wide = Lab(f64){ .l = 70, .a = -100, .b = 60 };
    const rgb_f = wide.to(.rgb);
    try expect(rgb_f.r < 0);

    // Float round-trip recovers the original Lab color without clipping.
    const back = rgb_f.to(.lab);
    try expectApproxEqAbs(wide.l, back.l, 1e-10);
    try expectApproxEqAbs(wide.a, back.a, 1e-10);
    try expectApproxEqAbs(wide.b, back.b, 1e-10);

    // Converting to u8 still clamps to [0, 255].
    const rgb_u8 = rgb_f.as(u8);
    try expectEqual(@as(u8, 0), rgb_u8.r);

    // Converting to HSL/HSV clamps out-of-gamut RGB cleanly.
    const hsl = wide.to(.hsl);
    try expect(hsl.s >= 0 and hsl.s <= 100);
    try expect(hsl.l >= 0 and hsl.l <= 100);
    const hsv = wide.to(.hsv);
    try expect(hsv.s >= 0 and hsv.s <= 100);
    try expect(hsv.v >= 0 and hsv.v <= 100);
}

test "Rgb.clamp: clamps float channels to [0, 1]" {
    try expectEqualDeep(
        Rgb(f32){ .r = 0, .g = 0.5, .b = 1 },
        (Rgb(f32){ .r = -0.25, .g = 0.5, .b = 1.5 }).clamp(),
    );
    try expectEqualDeep(
        Rgb(u8){ .r = 10, .g = 20, .b = 30 },
        (Rgb(u8){ .r = 10, .g = 20, .b = 30 }).clamp(),
    );
    try expectEqualDeep(
        Rgba(f64){ .r = 0, .g = 0.5, .b = 1, .a = 1 },
        (Rgba(f64){ .r = -0.1, .g = 0.5, .b = 1.2, .a = 2.0 }).clamp(),
    );
    try expectEqualDeep(
        Gray(f32){ .y = 0 },
        (Gray(f32){ .y = -0.5 }).clamp(),
    );
    try expectEqualDeep(
        Gray(f32){ .y = 1 },
        (Gray(f32){ .y = 1.5 }).clamp(),
    );
}
