#global private

// A '#simd' vector accepts one-dimensional 16-byte or 32-byte shapes.
var a: #simd [3] s32        // swc-expected-error {{sema_err_simd_shape}}
var b: #simd [64] u8        // swc-expected-error {{sema_err_simd_shape}}
var c: #simd [2] f32        // swc-expected-error {{sema_err_simd_shape}}
var d: #simd [2, 2] s32     // swc-expected-error {{sema_err_simd_shape}}
var e: #simd [..] u8        // swc-expected-error {{sema_err_simd_shape}}
var f: #simd [?] u8         // swc-expected-error {{sema_err_simd_shape}}
var g: #simd [8] s64        // swc-expected-error {{sema_err_simd_shape}}
var h: #simd [16] f32       // swc-expected-error {{sema_err_simd_shape}}
