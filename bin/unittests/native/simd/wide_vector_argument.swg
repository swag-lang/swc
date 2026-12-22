#global private

// A 32-byte vector travels by address. A computed one has no storage of its own before the call.

#[Swag.NoInline]
func ends(value: #simd [8] f32)->f32 => value[0] + value[7]

#[Swag.NoInline]
func difference(left, right: #simd [8] s32, scale: s32)->s32 => (left[7] - right[0]) * scale

#test
{
    var a: #simd [8] f32 = [1, 2, 3, 4, 5, 6, 7, 8]
    Swag.require(ends(a) == 9)
    Swag.require(ends(a + a) == 18)
    Swag.require(ends(a * a) == 65)
    Swag.require(ends(a) == 9)

    var b: #simd [8] s32 = [1, 2, 3, 4, 5, 6, 7, 8]
    Swag.require(difference(b + b, b - b, 2) == 32)
    Swag.require(difference(b, b + b, 3) == 18)
}
