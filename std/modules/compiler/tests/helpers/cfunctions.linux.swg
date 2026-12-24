#global internal
#global if #os == Swag.TargetOs.Linux

using Core

// Functions with the C convention, for the programs of the tests to call.
//
// The structures fill the registers in every way that the convention of Linux has.
namespace CFunctions
{
    struct Small { a, b, c: u8 }
    struct Mixed { a: s32, b: f32, c: f64 }
    struct Late { a: f64, b: s64 }
    struct Point { a, b, c: f32 }
    struct Large { a, b, c: s64 }
    struct Trio { a: [3] s32 }
    struct Two { a, b: s64 }

    #[Swag.CallingConvention(.C)]
    {
        func small(v: Small, k: s32)->s64 => cast(s64, v.a) * 100 + cast(s64, v.b) * 10 + cast(s64, v.c) + cast(s64, k) * 1000
        func makeSmall(k: s32)->Small => {cast(u8, k), cast(u8, k + 1), cast(u8, k + 2)}
        func mixed(v: Mixed, k: s32)->Mixed => {v.a + k, v.b * 2, v.c + cast(f64, k)}
        func swapped(k: s32, v: Late)->Late => {v.a * cast(f64, k), v.b - cast(s64, k)}
        func point(v: Point, k: f32)->Point => {v.a * k, v.b * k, v.c * k}
        func large(v: Large, k: s64)->Large => {v.a + k, v.b + v.a + k, v.c + v.b + v.a + k}
        func trio(v: Trio)->Trio => {[v.a[2], v.a[1], v.a[0]]}
        func spill(a, b, c, d, e: s64, p: Two, f, g: s64)->s64 => a + b * 2 + c * 3 + d * 4 + e * 5 + p.a * 6 + p.b * 7 + f * 8 + g * 9
        func stacked(a: s64, v: Large, b: s64, x: f64)->s64    => a + v.a * 2 + v.b * 3 + v.c * 4 + b * 5 + cast(s64, x * 8)
        func pairLast(a, b, c, d, e, f, g: s64, x: f64)->Two => {a + b + c + d + e + f + g, cast(s64, x * 2)}
        func narrow(a: s8, b: u8, c: s16, d: u16, e: bool)->s32 => cast(s32, a) + cast(s32, b) + cast(s32, c) + cast(s32, d) + (e ? 1 : 0)
        func negate(a: s8)->s8 => -a

        func floats(a, b, c, d, e, f, g: f64, p: Point, h, i: f64)->f64
        {
            return a + b * 2 + c * 3 + d * 4 + e * 5 + f * 6 + g * 7 + cast(f64, p.a) * 8 + cast(f64, p.b) * 9 + cast(f64, p.c) * 10 + h * 11 + i * 12
        }
    }

    // Returns the function of the library `test` that has this name.
    func find(name: string)->maybe *const void
    {
        switch name
        {
        case "small":     return cast(*const void, ref small)
        case "makeSmall": return cast(*const void, ref makeSmall)
        case "mixed":     return cast(*const void, ref mixed)
        case "swapped":   return cast(*const void, ref swapped)
        case "point":     return cast(*const void, ref point)
        case "large":     return cast(*const void, ref large)
        case "trio":      return cast(*const void, ref trio)
        case "spill":     return cast(*const void, ref spill)
        case "stacked":   return cast(*const void, ref stacked)
        case "pairLast":  return cast(*const void, ref pairLast)
        case "narrow":    return cast(*const void, ref narrow)
        case "negate":    return cast(*const void, ref negate)
        case "floats":    return cast(*const void, ref floats)
        default:          return null
        }
    }
}
