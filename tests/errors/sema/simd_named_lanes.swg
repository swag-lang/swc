#global private

// The names of the lanes come from one family, and only name lanes that the vector has.
func missing(v: #simd [3] f32, wide: #simd [8] f32)
{
    let a = v.w         // swc-expected-error {{sema_err_unknown_symbol}}
    let b = v.xg        // swc-expected-error {{sema_err_unknown_symbol}}
    let c = v.xyzxy     // swc-expected-error {{sema_err_unknown_symbol}}
    let d = wide.x      // swc-expected-error {{sema_err_unknown_symbol}}
}

// Lanes that do not follow each other are a copy, which has no address.
func address()
{
    var v: #simd [3] f32
    let p = ref v.zx     // swc-expected-error {{sema_err_take_address_not_lvalue}}
}

func constant(x: f32)
{
    let v: #simd [3] f32 = [x, 2, 3]
    v.x  = 1          // swc-expected-error {{sema_err_assign_to_let}}
    v.zx = [1, 2]     // swc-expected-error {{sema_err_assign_to_let}}
}

func operands(v: #simd [3] f32, w: #simd [2] f32, i: #simd [3] s32)
{
    let a = v + w                     // swc-expected-error {{sema_err_binary_operand_type}}
    let b = v < w                     // swc-expected-error {{sema_err_compare_operand_type}}
    let c = v & v                     // swc-expected-error {{sema_err_simd_operator}}
    let d = i / i                     // swc-expected-error {{sema_err_simd_operator}}
    let e = i / 0                     // swc-expected-error {{safety_err_division_zero}}
    let f: #simd [4] f32 = [v, w]     // swc-expected-error {{sema_err_simd_lane_count}}
    let g = Swag.vecCross(w, w)       // swc-expected-error {{sema_err_no_overload_match}}
    let h = Swag.vecDot(i, i)         // swc-expected-error {{sema_err_no_overload_match}}
}
