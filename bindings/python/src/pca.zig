//! Python PCA type wrapping `zignal.Pca`.

const std = @import("std");

const zignal = @import("zignal");
const Pca = zignal.Pca;
const Matrix = zignal.Matrix;

const matrix = @import("matrix.zig");
const python = @import("python.zig");
const allocator = python.allocator;
const c = python.c;
const stub_metadata = @import("stub_metadata.zig");

const pca_class_doc =
    \\Principal Component Analysis (PCA) for dimensionality reduction.
    \\
    \\PCA is a statistical technique that transforms data to a new coordinate system
    \\where the greatest variance lies on the first coordinate (first principal component),
    \\the second greatest variance on the second coordinate, and so on.
    \\
    \\## Examples
    \\```python
    \\import zignal
    \\import numpy as np
    \\
    \\# Create PCA instance
    \\pca = zignal.PCA()
    \\
    \\# Prepare data using Matrix
    \\data = np.array([[1, 2, 3], [4, 5, 6], [7, 8, 9], [10, 11, 12]])
    \\matrix = zignal.Matrix.from_numpy(data)
    \\
    \\# Fit PCA, keeping 2 components
    \\pca.fit(matrix, num_components=2)
    \\
    \\# Project a single vector
    \\coeffs = pca.project([2, 3, 4])
    \\
    \\# Transform batch of data
    \\transformed = pca.transform(matrix)
    \\
    \\# Reconstruct from coefficients
    \\reconstructed = pca.reconstruct(coeffs)
    \\```
;

/// PCA Python object.
pub const PCAObject = extern struct {
    ob_base: c.PyObject,
    pca_ptr: ?*Pca(f64),
};

const pca_new = python.genericNew(PCAObject);

const pca_init_doc =
    \\Initialize a new PCA instance.
    \\
    \\The dimensionality of the data is inferred when fit() is called.
    \\
    \\## Examples
    \\```python
    \\pca = PCA()
    \\```
;

pub const pca_special_methods_metadata = [_]stub_metadata.MethodInfo{
    .{
        .name = "__init__",
        .params = "self",
        .returns = "None",
        .doc = pca_init_doc,
    },
};

fn pca_init(self_obj: ?*c.PyObject, args: ?*c.PyObject, kwds: ?*c.PyObject) callconv(.c) c_int {
    _ = args;
    _ = kwds;
    const self = python.safeCast(PCAObject, self_obj);

    const pca_ptr = python.allocate(Pca(f64), .{allocator}) catch return -1;
    if (self.pca_ptr) |old| {
        old.deinit();
        allocator.destroy(old);
    }
    self.pca_ptr = pca_ptr;

    return 0;
}

/// Cleanup hook for `genericDealloc`.
fn pcaDeinit(self: *PCAObject) void {
    if (self.pca_ptr) |pca| {
        pca.deinit();
        allocator.destroy(pca);
    }
}

const pca_dealloc = python.genericDealloc(PCAObject, pcaDeinit);

const pca_fit_doc =
    \\Fit the PCA model on training data.
    \\
    \\## Parameters
    \\- `data` (Matrix): Training samples matrix (n_samples × n_features)
    \\- `num_components` (int, optional): Number of components to keep. If None, keeps min(n_samples-1, n_features)
    \\
    \\## Raises
    \\- ValueError: If data has insufficient samples (< 2)
    \\- ValueError: If num_components is 0
    \\
    \\## Examples
    \\```python
    \\matrix = zignal.Matrix([[1, 2, 3], [4, 5, 6], [7, 8, 9]])
    \\pca.fit(matrix)  # Keep all possible components
    \\pca.fit(matrix, num_components=2)  # Keep only 2 components
    \\```
;

fn unwrapPca(self_obj: ?*c.PyObject) ?*Pca(f64) {
    const self = python.safeCast(PCAObject, self_obj);
    return self.pca_ptr orelse {
        python.setRuntimeError("PCA not initialized", .{});
        return null;
    };
}

fn unwrapMatrix(matrix_obj: ?*c.PyObject) ?*Matrix(f64) {
    if (python.typeOf(matrix_obj) != @as(*c.PyTypeObject, @ptrCast(&matrix.MatrixType))) {
        python.setTypeError("Matrix object", matrix_obj);
        return null;
    }
    const matrix_struct = python.safeCast(matrix.MatrixObject, matrix_obj);
    return matrix_struct.matrix_ptr orelse {
        python.setValueError("Matrix is not initialized", .{});
        return null;
    };
}

fn parseFloatList(list_obj: ?*c.PyObject, comptime label: []const u8) ?[]f64 {
    if (c.PyList_Check(list_obj) != 1) {
        python.setTypeError("list of floats", list_obj);
        return null;
    }
    const list_size: usize = @intCast(c.PyList_Size(list_obj));
    const values = allocator.alloc(f64, list_size) catch {
        python.setMemoryError(label);
        return null;
    };
    for (values, 0..) |*slot, i| {
        const item = c.PyList_GetItem(list_obj, @intCast(i));
        slot.* = python.parse(f64, item) catch {
            allocator.free(values);
            return null;
        };
    }
    return values;
}

fn pca_fit(self_obj: ?*c.PyObject, args: ?*c.PyObject, kwds: ?*c.PyObject) callconv(.c) ?*c.PyObject {
    const pca = unwrapPca(self_obj) orelse return null;

    // Parse arguments
    const Params = struct {
        data: ?*c.PyObject,
        num_components: c.Py_ssize_t = -1,
    };
    var params: Params = undefined;
    python.parseArgs(Params, args, kwds, &params) catch return null;

    const matrix_ptr = unwrapMatrix(params.data) orelse return null;

    // Convert num_components to optional usize
    const components: ?u32 = if (params.num_components < 0) null else @intCast(params.num_components);

    // Fit the PCA model
    python.withoutGil(@TypeOf(pca.*).fit, .{ pca, python.io, matrix_ptr.*, components }) catch |err| {
        switch (err) {
            error.NoVectors => python.setValueError("No data provided", .{}),
            error.InsufficientData => python.setValueError("Need at least 2 samples for PCA", .{}),
            error.InvalidComponents => python.setValueError("Number of components must be > 0", .{}),
            else => python.setRuntimeError("Failed to fit PCA model", .{}),
        }
        return null;
    };

    return python.none();
}

const pca_project_doc =
    \\Project a single vector onto the PCA space.
    \\
    \\## Parameters
    \\- `vector` (list[float]): Input vector to project
    \\
    \\## Returns
    \\list[float]: Coefficients in PCA space
    \\
    \\## Raises
    \\- RuntimeError: If PCA has not been fitted
    \\- ValueError: If vector dimension doesn't match fitted data
    \\
    \\## Examples
    \\```python
    \\coeffs = pca.project([1.0, 2.0, 3.0])
    \\```
;

fn pca_project(self_obj: ?*c.PyObject, args: ?*c.PyObject, kwds: ?*c.PyObject) callconv(.c) ?*c.PyObject {
    const pca = unwrapPca(self_obj) orelse return null;

    const Params = struct {
        vector: ?*c.PyObject,
    };
    var params: Params = undefined;
    python.parseArgs(Params, args, kwds, &params) catch return null;

    const vector = parseFloatList(params.vector, "vector") orelse return null;
    defer allocator.free(vector);

    const coeffs = pca.project(vector) catch |err| {
        switch (err) {
            error.NotFitted => python.setRuntimeError("PCA has not been fitted yet", .{}),
            error.DimensionMismatch => python.setValueError("Vector dimension ({}) doesn't match fitted data dimension ({})", .{ vector.len, pca.dim }),
            else => python.setRuntimeError("Failed to project vector", .{}),
        }
        return null;
    };
    defer allocator.free(coeffs);

    return python.listFromSlice(f64, coeffs);
}

const pca_transform_doc =
    \\Transform data matrix to PCA space.
    \\
    \\## Parameters
    \\- `data` (Matrix): Data matrix (n_samples × n_features)
    \\
    \\## Returns
    \\Matrix: Transformed data (n_samples × n_components)
    \\
    \\## Raises
    \\- RuntimeError: If PCA has not been fitted
    \\- ValueError: If data dimensions don't match fitted data
    \\
    \\## Examples
    \\```python
    \\transformed = pca.transform(matrix)
    \\```
;

fn pca_transform(self_obj: ?*c.PyObject, args: ?*c.PyObject, kwds: ?*c.PyObject) callconv(.c) ?*c.PyObject {
    const pca = unwrapPca(self_obj) orelse return null;

    const Params = struct {
        data: ?*c.PyObject,
    };
    var params: Params = undefined;
    python.parseArgs(Params, args, kwds, &params) catch return null;

    const matrix_ptr = unwrapMatrix(params.data) orelse return null;

    const transformed = python.withoutGil(@TypeOf(pca.*).transform, .{ pca.*, python.io, matrix_ptr.* }) catch |err| {
        switch (err) {
            error.NotFitted => python.setRuntimeError("PCA has not been fitted yet", .{}),
            error.DimensionMismatch => python.setValueError("Data dimension ({}) doesn't match fitted data dimension ({})", .{ matrix_ptr.cols, pca.dim }),
            error.NoVectors => python.setValueError("No data provided", .{}),
            else => python.setRuntimeError("Failed to transform data", .{}),
        }
        return null;
    };

    return matrix.matrixToObject(transformed);
}

const pca_reconstruct_doc =
    \\Reconstruct a vector from PCA coefficients.
    \\
    \\## Parameters
    \\- `coefficients` (List[float]): Coefficients in PCA space
    \\
    \\## Returns
    \\List[float]: Reconstructed vector in original space
    \\
    \\## Raises
    \\- RuntimeError: If PCA has not been fitted
    \\- ValueError: If number of coefficients doesn't match number of components
    \\
    \\## Examples
    \\```python
    \\reconstructed = pca.reconstruct([1.0, 2.0])
    \\```
;

fn pca_reconstruct(self_obj: ?*c.PyObject, args: ?*c.PyObject, kwds: ?*c.PyObject) callconv(.c) ?*c.PyObject {
    const pca = unwrapPca(self_obj) orelse return null;

    const Params = struct {
        coefficients: ?*c.PyObject,
    };
    var params: Params = undefined;
    python.parseArgs(Params, args, kwds, &params) catch return null;

    const coeffs = parseFloatList(params.coefficients, "coefficients") orelse return null;
    defer allocator.free(coeffs);

    const reconstructed = pca.reconstruct(coeffs) catch |err| {
        switch (err) {
            error.NotFitted => python.setRuntimeError("PCA has not been fitted yet", .{}),
            error.InvalidCoefficients => python.setValueError("Number of coefficients ({}) doesn't match number of components ({})", .{ coeffs.len, pca.num_components }),
            else => python.setRuntimeError("Failed to reconstruct vector", .{}),
        }
        return null;
    };
    defer allocator.free(reconstructed);

    return python.listFromSlice(f64, reconstructed);
}

// Property getters

fn pca_get_mean(self_obj: ?*c.PyObject, closure: ?*anyopaque) callconv(.c) ?*c.PyObject {
    _ = closure;
    const pca = unwrapPca(self_obj) orelse return null;
    const mean = pca.getMean();

    if (mean.len == 0) {
        python.setRuntimeError("PCA has not been fitted yet", .{});
        return null;
    }

    return python.listFromSlice(f64, mean);
}

fn pca_get_components(self_obj: ?*c.PyObject, closure: ?*anyopaque) callconv(.c) ?*c.PyObject {
    _ = closure;
    const pca = unwrapPca(self_obj) orelse return null;
    if (pca.num_components == 0) {
        python.setRuntimeError("PCA has not been fitted yet", .{});
        return null;
    }

    const components_copy = pca.components.dupe(allocator) catch {
        python.setMemoryError("components matrix");
        return null;
    };
    return matrix.matrixToObject(components_copy);
}

fn pca_get_eigenvalues(self_obj: ?*c.PyObject, closure: ?*anyopaque) callconv(.c) ?*c.PyObject {
    _ = closure;
    const pca = unwrapPca(self_obj) orelse return null;
    if (pca.eigenvalues.len == 0) {
        python.setRuntimeError("PCA has not been fitted yet", .{});
        return null;
    }

    return python.listFromSlice(f64, pca.eigenvalues);
}

fn pca_get_num_components(self_obj: ?*c.PyObject, closure: ?*anyopaque) callconv(.c) ?*c.PyObject {
    _ = closure;
    const pca = unwrapPca(self_obj) orelse return null;
    return python.create(pca.num_components);
}

fn pca_get_dim(self_obj: ?*c.PyObject, closure: ?*anyopaque) callconv(.c) ?*c.PyObject {
    _ = closure;
    const pca = unwrapPca(self_obj) orelse return null;
    if (pca.dim == 0) {
        python.setRuntimeError("PCA has not been fitted yet", .{});
        return null;
    }

    return python.create(pca.dim);
}

var PCAMethods = python.toPyMethodDefArray(&pca_methods_metadata);
var PCAGetSet = python.toPyGetSetDefArray(&pca_properties_metadata);

pub var PCAType = python.buildTypeObject(.{
    .name = "zignal.PCA",
    .basicsize = @sizeOf(PCAObject),
    .doc = pca_class_doc,
    .methods = @ptrCast(&PCAMethods),
    .getset = @ptrCast(&PCAGetSet),
    .init = @ptrCast(&pca_init),
    .new = pca_new,
    .dealloc = pca_dealloc,
    .flags = c.Py_TPFLAGS_DEFAULT | c.Py_TPFLAGS_BASETYPE,
});

/// Metadata for stub generation.
pub const pca_methods_metadata = [_]python.MethodWithMetadata{
    .{
        .name = "fit",
        .meth = @ptrCast(&pca_fit),
        .flags = c.METH_VARARGS | c.METH_KEYWORDS,
        .params = "self, data: Matrix, num_components: int|None = None",
        .returns = "None",
        .doc = pca_fit_doc,
    },
    .{
        .name = "project",
        .meth = @ptrCast(&pca_project),
        .flags = c.METH_VARARGS | c.METH_KEYWORDS,
        .params = "self, vector: list[float]",
        .returns = "list[float]",
        .doc = pca_project_doc,
    },
    .{
        .name = "transform",
        .meth = @ptrCast(&pca_transform),
        .flags = c.METH_VARARGS | c.METH_KEYWORDS,
        .params = "self, data: Matrix",
        .returns = "Matrix",
        .doc = pca_transform_doc,
    },
    .{
        .name = "reconstruct",
        .meth = @ptrCast(&pca_reconstruct),
        .flags = c.METH_VARARGS | c.METH_KEYWORDS,
        .params = "self, coefficients: list[float]",
        .returns = "list[float]",
        .doc = pca_reconstruct_doc,
    },
};

pub const pca_properties_metadata = [_]python.PropertyWithMetadata{
    .{
        .name = "mean",
        .get = @ptrCast(&pca_get_mean),
        .type = "list[float]",
        .doc = "Mean vector used for centering data",
    },
    .{
        .name = "components",
        .get = @ptrCast(&pca_get_components),
        .type = "Matrix",
        .doc = "Principal components matrix (shape: dim × num_components)",
    },
    .{
        .name = "eigenvalues",
        .get = @ptrCast(&pca_get_eigenvalues),
        .type = "list[float]",
        .doc = "Eigenvalues (variances) in descending order",
    },
    .{
        .name = "num_components",
        .get = @ptrCast(&pca_get_num_components),
        .type = "int",
        .doc = "Number of components retained",
    },
    .{
        .name = "dim",
        .get = @ptrCast(&pca_get_dim),
        .type = "int",
        .doc = "Dimension of input vectors",
    },
};
