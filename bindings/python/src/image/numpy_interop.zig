//! NumPy array conversion for Image objects.

const std = @import("std");
const zignal = @import("zignal");
const Image = zignal.Image;
const Rgba = zignal.Rgba(u8);
const Rgb = zignal.Rgb(u8);

const python = @import("../python.zig");
const allocator = python.allocator;
const c = python.c;

const PyImage = @import("../PyImage.zig");

// Import the ImageObject type from parent
const ImageObject = @import("../image.zig").ImageObject;
const ImageType = &@import("../image.zig").ImageType;

const BufferExtra = extern struct {
    shape: [3]c.Py_ssize_t,
    strides: [3]c.Py_ssize_t,
};

/// Exports an image buffer via Python's buffer protocol.
fn image_getbuffer(self_obj: ?*c.PyObject, view: [*c]c.Py_buffer, flags: c_int) callconv(.c) c_int {
    const self = python.safeCast(ImageObject, self_obj);
    const pimg = self.py_image orelse {
        c.PyErr_SetString(c.PyExc_BufferError, "Image not initialized");
        return -1;
    };

    return pimg.dispatch(.{ self_obj, view, flags }, struct {
        fn apply(img: anytype, s_obj: ?*c.PyObject, v: [*c]c.Py_buffer, fl: c_int) c_int {
            const T = @TypeOf(img.data[0]);
            const channels = comptime if (T == u8) 1 else if (T == Rgb) 3 else if (T == Rgba) 4 else @compileError("unsupported type");

            const wants_nd = (fl & c.PyBUF_ND) == c.PyBUF_ND;
            const wants_strides = (fl & c.PyBUF_STRIDES) == c.PyBUF_STRIDES;
            const wants_c = (fl & c.PyBUF_C_CONTIGUOUS) == c.PyBUF_C_CONTIGUOUS;
            const wants_f = (fl & c.PyBUF_F_CONTIGUOUS) == c.PyBUF_F_CONTIGUOUS;
            const wants_any = (fl & c.PyBUF_ANY_CONTIGUOUS) == c.PyBUF_ANY_CONTIGUOUS;

            const is_c_contig = img.isContiguous();
            const non_unit_dims = @as(u8, @intFromBool(img.rows > 1)) +
                @as(u8, @intFromBool(img.cols > 1)) +
                @as(u8, @intFromBool(channels > 1));
            const is_f_contig = is_c_contig and non_unit_dims <= 1;

            if (wants_f and !is_f_contig) {
                c.PyErr_SetString(c.PyExc_BufferError, "Image buffer is not Fortran-contiguous");
                return -1;
            }
            if ((!wants_strides or wants_c or wants_any) and !is_c_contig) {
                c.PyErr_SetString(c.PyExc_BufferError, "Image view is not contiguous");
                return -1;
            }

            const extra_raw = c.PyMem_Malloc(@sizeOf(BufferExtra)) orelse {
                python.setMemoryError("buffer metadata");
                return -1;
            };
            const extra: *BufferExtra = @ptrCast(@alignCast(extra_raw));
            extra.shape = .{
                @intCast(img.rows),
                @intCast(img.cols),
                channels,
            };
            extra.strides = .{
                @intCast(img.stride * @sizeOf(T)),
                @sizeOf(T),
                if (channels == 1) @sizeOf(T) else 1,
            };

            v.* = .{
                .buf = @ptrCast(img.data.ptr),
                .obj = s_obj,
                .len = @intCast(@as(usize, img.rows) * @as(usize, img.cols) * channels),
                .itemsize = 1,
                .readonly = 0,
                .ndim = if (wants_nd) 3 else 1,
                .format = if ((fl & c.PyBUF_FORMAT) != 0) @constCast("B") else null,
                .shape = if (wants_nd) @ptrCast(&extra.shape[0]) else null,
                .strides = if (wants_strides) @ptrCast(&extra.strides[0]) else null,
                .suboffsets = null,
                .internal = extra_raw,
            };
            c.Py_IncRef(s_obj);
            return 0;
        }
    }.apply);
}

fn image_releasebuffer(_: ?*c.PyObject, view: [*c]c.Py_buffer) callconv(.c) void {
    if (view.*.internal) |extra_raw| {
        c.PyMem_Free(extra_raw);
        view.*.internal = null;
    }
}

pub var image_as_buffer = c.PyBufferProcs{
    .bf_getbuffer = image_getbuffer,
    .bf_releasebuffer = image_releasebuffer,
};

/// Converts a zignal.Image to a NumPy array via the buffer protocol.
fn imageToNumpyHelper(self_obj: ?*c.PyObject) ?*c.PyObject {
    const np_module = c.PyImport_ImportModule("numpy") orelse {
        python.setValueError("NumPy is not installed. Please install it with: pip install numpy", .{});
        return null;
    };
    defer c.Py_DecRef(np_module);

    const np_asarray = c.PyObject_GetAttrString(np_module, "asarray") orelse return null;
    defer c.Py_DecRef(np_asarray);

    const args_tuple = c.Py_BuildValue("(O)", self_obj) orelse return null;
    defer c.Py_DecRef(args_tuple);

    return c.PyObject_CallObject(np_asarray, args_tuple);
}

// ============================================================================
// IMAGE TO NUMPY
// ============================================================================

pub const image_to_numpy_doc =
    \\Convert the image to a NumPy array (zero-copy when possible).
    \\
    \\Returns an array in the image's native dtype:\n
    \\- Gray → shape (rows, cols, 1)\n
    \\- Rgb → shape (rows, cols, 3)\n
    \\- Rgba → shape (rows, cols, 4)
    \\
    \\## Examples
    \\```python
    \\img = Image.load("photo.png")
    \\arr = img.to_numpy()
    \\print(arr.shape, arr.dtype)
    \\# Example: (H, W, C) uint8 where C is 1, 3, or 4
    \\```
;

pub fn image_to_numpy(self_obj: ?*c.PyObject, args: ?*c.PyObject) callconv(.c) ?*c.PyObject {
    _ = args; // No arguments
    const self = python.safeCast(ImageObject, self_obj);
    python.ensureInitialized(self, "py_image", "Image not initialized") catch return null;

    return imageToNumpyHelper(self_obj);
}

// ============================================================================
// IMAGE FROM NUMPY
// ============================================================================

/// Creates a zignal.Image from a NumPy buffer.
fn imageFromNumpyHelper(
    comptime T: type,
    self_opt: ?*ImageObject,
    array_obj: ?*c.PyObject,
    buffer: *c.Py_buffer,
    rows: u32,
    cols: u32,
    row_stride_pixels: u32,
) ?*c.PyObject {
    const self = self_opt orelse {
        // This should be unreachable if called correctly
        python.setRuntimeError("Internal error: ImageObject is null", .{});
        return null;
    };

    const data_ptr: [*]u8 = @ptrCast(buffer.buf);
    const pixel_ptr: [*]T = @ptrCast(@alignCast(data_ptr));
    const slice_len = (@as(usize, rows) - 1) * @as(usize, row_stride_pixels) + @as(usize, cols);
    const data_slice = pixel_ptr[0..slice_len];

    const src_img = Image(T){
        .rows = rows,
        .cols = cols,
        .data = data_slice,
        .stride = row_stride_pixels,
    };

    if (buffer.readonly == 0) {
        const pimg = PyImage.createFrom(allocator, src_img, .borrowed) orelse {
            c.Py_DecRef(@ptrCast(self));
            python.setMemoryError("image");
            return null;
        };
        c.Py_IncRef(array_obj.?);
        self.numpy_ref = array_obj;
        self.py_image = pimg;
        self.parent_ref = null;
    } else {
        var owned = Image(T).init(allocator, rows, cols) catch {
            c.Py_DecRef(@ptrCast(self));
            python.setMemoryError("image");
            return null;
        };
        src_img.copy(owned);
        const pimg = PyImage.createFrom(allocator, owned, .owned) orelse {
            owned.deinit(allocator);
            c.Py_DecRef(@ptrCast(self));
            python.setMemoryError("image");
            return null;
        };
        self.numpy_ref = null;
        self.py_image = pimg;
        self.parent_ref = null;
    }

    return @ptrCast(self);
}

pub const image_from_numpy_doc =
    \\Create Image from a NumPy array with dtype uint8.
    \\
    \\Zero-copy is used for writable arrays with these shapes:
    \\- Gray: (rows, cols, 1) → Image(Gray)
    \\- RGB: (rows, cols, 3) → Image(Rgb)
    \\- RGBA: (rows, cols, 4) → Image(Rgba)
    \\
    \\Read-only arrays (for example from `numpy.frombuffer()` or non-writable views)
    \\are copied into an owned image instead of borrowed.
    \\
    \\The array can have row strides (e.g., from views or slicing) as long as pixels
    \\within each row are contiguous. For arrays with incompatible strides (e.g., transposed),
    \\use `numpy.ascontiguousarray()` first.
    \\
    \\## Parameters
    \\- `array` (NDArray[np.uint8]): NumPy array with shape (rows, cols, 1), (rows, cols, 3) or (rows, cols, 4) and dtype uint8.
    \\  Pixels within rows must be contiguous.
    \\
    \\## Raises
    \\- `TypeError`: If array is None or has wrong dtype
    \\- `ValueError`: If array has wrong shape or incompatible strides
    \\
    \\## Notes
    \\The array can have row strides (padding between rows) but pixels within
    \\each row must be contiguous. For incompatible layouts (e.g., transposed
    \\arrays), use np.ascontiguousarray() first:
    \\
    \\```python
    \\arr = np.ascontiguousarray(arr)
    \\img = Image.from_numpy(arr)
    \\```
    \\
    \\## Examples
    \\```python
    \\arr = np.zeros((100, 200, 3), dtype=np.uint8)
    \\img = Image.from_numpy(arr)
    \\print(img.rows, img.cols)
    \\# Output: 100 200
    \\```
;

pub fn image_from_numpy(_: ?*c.PyObject, args: ?*c.PyObject, kwds: ?*c.PyObject) callconv(.c) ?*c.PyObject {
    const Params = struct {
        array: ?*c.PyObject,
    };
    var params: Params = undefined;
    python.parseArgs(Params, args, kwds, &params) catch return null;

    const array_obj = params.array;

    if (array_obj == null or array_obj == c.Py_None()) {
        python.setTypeError("non-None array", array_obj);
        return null;
    }

    var buffer: c.Py_buffer = undefined;
    buffer = std.mem.zeroes(c.Py_buffer);

    const flags: c_int = c.PyBUF_ND | c.PyBUF_STRIDES | c.PyBUF_FORMAT;
    if (c.PyObject_GetBuffer(array_obj, &buffer, flags) != 0) {
        return null;
    }
    defer c.PyBuffer_Release(&buffer);

    if (buffer.format != null and (buffer.format[0] != 'B' or buffer.format[1] != 0)) {
        python.setTypeError("uint8 array", array_obj);
        return null;
    }

    if (buffer.ndim != 3) {
        python.setValueError("Array must have shape (rows, cols, 1|3|4)", .{});
        return null;
    }

    const shape: [*]c.Py_ssize_t = @ptrCast(buffer.shape);
    const rows = python.validatePositive(u32, shape[0], "rows") catch return null;
    const cols = python.validatePositive(u32, shape[1], "cols") catch return null;
    const channels_signed = shape[2];

    if (channels_signed != 1 and channels_signed != 3 and channels_signed != 4) {
        python.setValueError("Array must have 1, 3, or 4 channels", .{});
        return null;
    }
    const channels: u32 = @intCast(channels_signed);

    const strides: [*]c.Py_ssize_t = @ptrCast(buffer.strides);
    const item_size = buffer.itemsize;

    const expected_pixel_stride = item_size * @as(c.Py_ssize_t, @intCast(channels));
    if (strides[2] != item_size or strides[1] != expected_pixel_stride) {
        python.setValueError("Array pixels must be contiguous. Use numpy.ascontiguousarray() first.", .{});
        return null;
    }

    const row_stride_bytes = strides[0];
    const pixel_size: c.Py_ssize_t = @intCast(channels);
    if (row_stride_bytes < 0 or @rem(row_stride_bytes, pixel_size) != 0) {
        python.setValueError("Array row stride must be a non-negative multiple of pixel size.", .{});
        return null;
    }
    const row_stride_pixels: u32 = @intCast(@divExact(row_stride_bytes, pixel_size));
    if (row_stride_pixels < cols) {
        python.setValueError("Array row stride must be at least cols * channels.", .{});
        return null;
    }

    const self = @as(?*ImageObject, @ptrCast(c.PyType_GenericAlloc(@ptrCast(ImageType), 0))) orelse return null;

    return switch (channels) {
        1 => imageFromNumpyHelper(u8, self, array_obj, &buffer, rows, cols, row_stride_pixels),
        3 => imageFromNumpyHelper(Rgb, self, array_obj, &buffer, rows, cols, row_stride_pixels),
        4 => imageFromNumpyHelper(Rgba, self, array_obj, &buffer, rows, cols, row_stride_pixels),
        else => unreachable,
    };
}
