//! Python iterator yielding `(row, col, pixel)` tuples over an Image.

const color = @import("color.zig");
const ImageObject = @import("image.zig").ImageObject;
const python = @import("python.zig");
const c = python.c;

pub const PixelIteratorObject = extern struct {
    ob_base: c.PyObject,
    image_ref: ?*c.PyObject,
    row: u32,
    col: u32,
};

const pixel_iterator_doc =
    \\
    \\Iterator over image pixels yielding (row, col, pixel) in native format.
    \\
    \\This iterator walks the image in row-major order (top-left to bottom-right).
    \\For views, iteration respects the view bounds and the underlying stride, so
    \\you only traverse the visible sub-rectangle without copying.
    \\
    \\## Examples
    \\
    \\```python
    \\image = Image(2, 3, Rgb(255, 0, 0), format=zignal.Rgb)
    \\for r, c, pixel in image:
    \\    print(f"image[{r}, {c}] = {pixel}")
    \\```
    \\
    \\## Notes
    \\- Returned by `iter(Image)` / `Image.__iter__()`\n
    \\- Use `Image.to_numpy()` when you need bulk numeric processing for best performance.
;

fn pixelIteratorDeinit(self: *PixelIteratorObject) void {
    if (self.image_ref) |ref| c.Py_DecRef(ref);
}

const pixel_iterator_dealloc = python.genericDealloc(PixelIteratorObject, pixelIteratorDeinit);

fn pixel_iterator_iter(self_obj: ?*c.PyObject) callconv(.c) ?*c.PyObject {
    const self = self_obj.?;
    c.Py_IncRef(self);
    return self;
}

fn pixel_iterator_next(self_obj: ?*c.PyObject) callconv(.c) ?*c.PyObject {
    const self = python.safeCast(PixelIteratorObject, self_obj);
    const img_ref = self.image_ref orelse {
        c.PyErr_SetNone(c.PyExc_StopIteration);
        return null;
    };

    const img_py: *ImageObject = @ptrCast(@alignCast(img_ref));
    const pimg = img_py.py_image orelse {
        c.PyErr_SetNone(c.PyExc_StopIteration);
        return null;
    };

    const rows = pimg.rows();
    const cols = pimg.cols();
    if (self.row >= rows or cols == 0) {
        c.PyErr_SetNone(c.PyExc_StopIteration);
        return null;
    }

    const row = self.row;
    const col = self.col;
    const pixel_obj: ?*c.PyObject = switch (pimg.data) {
        .gray => |img| python.create(img.at(row, col).*),
        inline .rgb, .rgba => |img| color.createColorPyObject(img.at(row, col).*),
    };
    if (pixel_obj == null) return null;

    const result = python.buildPixelTuple(row, col, pixel_obj) orelse return null;

    if (col + 1 < cols) {
        self.col = col + 1;
    } else {
        self.col = 0;
        self.row = row + 1;
    }
    return result;
}

pub var PixelIteratorType = python.buildTypeObject(.{
    .name = "zignal.PixelIterator",
    .basicsize = @sizeOf(PixelIteratorObject),
    .doc = pixel_iterator_doc,
    .dealloc = pixel_iterator_dealloc,
    .iter = pixel_iterator_iter,
    .iternext = pixel_iterator_next,
});

/// Creates a new iterator bound to the given Image object.
pub fn new(image_obj: ?*c.PyObject) ?*c.PyObject {
    const it_obj: ?*PixelIteratorObject = @ptrCast(c.PyType_GenericAlloc(&PixelIteratorType, 0));
    if (it_obj == null) return null;
    if (image_obj) |img| c.Py_IncRef(img);
    it_obj.?.image_ref = image_obj;
    it_obj.?.row = 0;
    it_obj.?.col = 0;
    return @ptrCast(it_obj);
}

/// Stub metadata for PixelIterator.
pub const pixel_iterator_special_methods_metadata = [_]@import("stub_metadata.zig").MethodInfo{
    .{
        .name = "__iter__",
        .params = "self",
        .returns = "PixelIterator",
        .doc = "Return self as an iterator.",
    },
    .{
        .name = "__next__",
        .params = "self",
        .returns = "tuple[int, int, Color]",
        .doc = "Return the next (row, col, pixel) where pixel is native: int | Rgb | Rgba.",
    },
};
