#global private

// A name that repeats a lane cannot be assigned: nothing tells which value the lane would keep.
func repeated()
{
    var v: #simd [3] f32
    v.xx  = [1, 2]     // swc-expected-error {{sema_err_simd_lane_repeated}}
    v.zyz += 1         // swc-expected-error {{sema_err_simd_lane_repeated}}
}
