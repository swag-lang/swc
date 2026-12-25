#global private

// A '#simd' vector accepts one-dimensional 16-byte or 32-byte shapes, and 2 or 3 lanes of 32 bits.
var a: #simd [5] s32        // swc-expected-error {{sema_err_simd_shape}}
var b: #simd [64] u8        // swc-expected-error {{sema_err_simd_shape}}
var c: #simd [3] f64        // swc-expected-error {{sema_err_simd_shape}}
var d: #simd [2, 2] s32     // swc-expected-error {{sema_err_simd_shape}}
var e: #simd [..] u8        // swc-expected-error {{sema_err_simd_shape}}
var f: #simd [?] u8         // swc-expected-error {{sema_err_simd_shape}}
var g: #simd [8] s64        // swc-expected-error {{sema_err_simd_shape}}
var h: #simd [16] f32       // swc-expected-error {{sema_err_simd_shape}}

// Named lanes make a vector of a shape that exists.
func threeDoubles(v: #simd [4] f64) => v.xyz     // swc-expected-error {{sema_err_simd_shape}}
