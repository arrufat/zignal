//! https://github.com/llvm/llvm-project/issues/254122: LLVM 23 crashes on a checked
//! `@Vector(1, i32)` multiply for wasm32 + simd128 (Debug, ReleaseSafe).
//! Workaround: wrapping ops in `horizontalBoxRows` (src/image/convolution.zig).
export fn f(p: *const @Vector(1, i32), q: *const @Vector(1, i32)) i32 {
    return (p.* * q.*)[0];
}
