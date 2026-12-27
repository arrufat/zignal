//! Python color types, generated from `color_registry` through `color_factory`.

const zignal = @import("zignal");

const color_factory = @import("color_factory.zig");
const color_registry = @import("color_registry.zig");
const python = @import("python.zig");
const c = python.c;

/// Static storage (methods, getsets, PyTypeObject) behind one color type.
pub fn ColorState(comptime ColorType: type) type {
    const Binding = color_factory.ColorBinding(ColorType);
    const type_name = comptime zignal.meta.getGenericBaseName(ColorType);

    return struct {
        var getset = Binding.generateGetSet();
        var methods = Binding.generateMethods();
        pub var type_object: c.PyTypeObject = python.buildTypeObject(.{
            .name = "zignal." ++ type_name ++ "\x00",
            .doc = color_registry.getDocumentationString(ColorType),
            .basicsize = @sizeOf(Binding.PyObjectType),
            .methods = @ptrCast(&methods),
            .getset = @ptrCast(&getset),
            .dealloc = @ptrCast(&Binding.dealloc),
            .repr = @ptrCast(&Binding.repr),
            .init = @ptrCast(&Binding.init),
            .new = @ptrCast(&Binding.new),
            .richcompare = @ptrCast(&Binding.richcompare),
        });
    };
}

/// Returns the `PyTypeObject` pointer for a registered Zig color type.
pub fn typeObject(comptime ColorType: type) *c.PyTypeObject {
    return &ColorState(ColorType).type_object;
}

/// Registers every color type in `color_registry.color_types` with the module.
pub fn registerAllColorTypes(module: [*c]c.PyObject) !void {
    inline for (color_registry.color_types) |ColorType| {
        const name = comptime zignal.meta.getGenericBaseName(ColorType);
        try python.register(module, name, typeObject(ColorType));
    }
}

/// Wraps any registered Zig color value in its corresponding Python object.
pub fn createColorPyObject(color_val: anytype) ?*c.PyObject {
    const ColorType = @TypeOf(color_val);
    inline for (color_registry.color_types) |Registered| {
        if (ColorType == Registered) {
            return color_factory.ColorBinding(Registered).createPyObject(color_val, typeObject(Registered));
        }
    }
    return null;
}
