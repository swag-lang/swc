// A math function returns the same bits everywhere: evaluated by the compiler, in the tests it runs itself, in a
// native program, in every build configuration, and on every host. Each value below is the fingerprint of
// thousands of results spread over the whole range. A deliberate change of an algorithm replaces it.
#global private

func mix(hash, bits: u64)->u64 => ((hash ^ bits) * #wrap 0x9FB2_1C65_1E98_DF25) ^ (hash >> 29)

// Numbers whose exponents cover the format, then numbers where most programs are.
#[Swag.Inline]
func argument64(state: u64)->f64
{
    if state & 1
    {
        return cast(f64, cast #bit (s64, state) >> 20) * 1.0e-12
    }

    return cast #bit (f64, state)
}

#[Swag.Inline]
func argument32(state: u64)->f32
{
    if state & 1
    {
        return cast(f32, cast(f64, cast #bit (s64, state) >> 20) * 1.0e-12)
    }

    return cast #bit (f32, cast(u32, state >> 32))
}

#[Swag.Inline]
func next(state: u64)->u64 => (state * #wrap 6364136223846793005) + #wrap 1442695040888963407

#[Swag.ConstExpr, Swag.Safety(.Math, false)]
func sinPrint(count: u64)->u64
{
    var hash, state = 1_u64
    for _ in count
    {
        state = next(state)
        hash  = mix(hash, cast #bit (u64, Swag.sin(argument64(state))))
        hash  = mix(hash, cast(u64, cast #bit (u32, Swag.sin(argument32(state)))))
    }

    return hash
}

#[Swag.ConstExpr, Swag.Safety(.Math, false)]
func cosPrint(count: u64)->u64
{
    var hash, state = 1_u64
    for _ in count
    {
        state = next(state)
        hash  = mix(hash, cast #bit (u64, Swag.cos(argument64(state))))
        hash  = mix(hash, cast(u64, cast #bit (u32, Swag.cos(argument32(state)))))
    }

    return hash
}

#[Swag.ConstExpr, Swag.Safety(.Math, false)]
func tanPrint(count: u64)->u64
{
    var hash, state = 1_u64
    for _ in count
    {
        state = next(state)
        hash  = mix(hash, cast #bit (u64, Swag.tan(argument64(state))))
        hash  = mix(hash, cast(u64, cast #bit (u32, Swag.tan(argument32(state)))))
    }

    return hash
}

#[Swag.ConstExpr, Swag.Safety(.Math, false)]
func sinhPrint(count: u64)->u64
{
    var hash, state = 1_u64
    for _ in count
    {
        state = next(state)
        hash  = mix(hash, cast #bit (u64, Swag.sinh(argument64(state))))
        hash  = mix(hash, cast(u64, cast #bit (u32, Swag.sinh(argument32(state)))))
    }

    return hash
}

#[Swag.ConstExpr, Swag.Safety(.Math, false)]
func coshPrint(count: u64)->u64
{
    var hash, state = 1_u64
    for _ in count
    {
        state = next(state)
        hash  = mix(hash, cast #bit (u64, Swag.cosh(argument64(state))))
        hash  = mix(hash, cast(u64, cast #bit (u32, Swag.cosh(argument32(state)))))
    }

    return hash
}

#[Swag.ConstExpr, Swag.Safety(.Math, false)]
func tanhPrint(count: u64)->u64
{
    var hash, state = 1_u64
    for _ in count
    {
        state = next(state)
        hash  = mix(hash, cast #bit (u64, Swag.tanh(argument64(state))))
        hash  = mix(hash, cast(u64, cast #bit (u32, Swag.tanh(argument32(state)))))
    }

    return hash
}

#[Swag.ConstExpr, Swag.Safety(.Math, false)]
func asinPrint(count: u64)->u64
{
    var hash, state = 1_u64
    for _ in count
    {
        state = next(state)
        hash  = mix(hash, cast #bit (u64, Swag.asin(argument64(state))))
        hash  = mix(hash, cast(u64, cast #bit (u32, Swag.asin(argument32(state)))))
    }

    return hash
}

#[Swag.ConstExpr, Swag.Safety(.Math, false)]
func acosPrint(count: u64)->u64
{
    var hash, state = 1_u64
    for _ in count
    {
        state = next(state)
        hash  = mix(hash, cast #bit (u64, Swag.acos(argument64(state))))
        hash  = mix(hash, cast(u64, cast #bit (u32, Swag.acos(argument32(state)))))
    }

    return hash
}

#[Swag.ConstExpr, Swag.Safety(.Math, false)]
func atanPrint(count: u64)->u64
{
    var hash, state = 1_u64
    for _ in count
    {
        state = next(state)
        hash  = mix(hash, cast #bit (u64, Swag.atan(argument64(state))))
        hash  = mix(hash, cast(u64, cast #bit (u32, Swag.atan(argument32(state)))))
    }

    return hash
}

#[Swag.ConstExpr, Swag.Safety(.Math, false)]
func logPrint(count: u64)->u64
{
    var hash, state = 1_u64
    for _ in count
    {
        state = next(state)
        hash  = mix(hash, cast #bit (u64, Swag.log(argument64(state))))
        hash  = mix(hash, cast(u64, cast #bit (u32, Swag.log(argument32(state)))))
    }

    return hash
}

#[Swag.ConstExpr, Swag.Safety(.Math, false)]
func log2Print(count: u64)->u64
{
    var hash, state = 1_u64
    for _ in count
    {
        state = next(state)
        hash  = mix(hash, cast #bit (u64, Swag.log2(argument64(state))))
        hash  = mix(hash, cast(u64, cast #bit (u32, Swag.log2(argument32(state)))))
    }

    return hash
}

#[Swag.ConstExpr, Swag.Safety(.Math, false)]
func log10Print(count: u64)->u64
{
    var hash, state = 1_u64
    for _ in count
    {
        state = next(state)
        hash  = mix(hash, cast #bit (u64, Swag.log10(argument64(state))))
        hash  = mix(hash, cast(u64, cast #bit (u32, Swag.log10(argument32(state)))))
    }

    return hash
}

#[Swag.ConstExpr, Swag.Safety(.Math, false)]
func expPrint(count: u64)->u64
{
    var hash, state = 1_u64
    for _ in count
    {
        state = next(state)
        hash  = mix(hash, cast #bit (u64, Swag.exp(argument64(state))))
        hash  = mix(hash, cast(u64, cast #bit (u32, Swag.exp(argument32(state)))))
    }

    return hash
}

#[Swag.ConstExpr, Swag.Safety(.Math, false)]
func exp2Print(count: u64)->u64
{
    var hash, state = 1_u64
    for _ in count
    {
        state = next(state)
        hash  = mix(hash, cast #bit (u64, Swag.exp2(argument64(state))))
        hash  = mix(hash, cast(u64, cast #bit (u32, Swag.exp2(argument32(state)))))
    }

    return hash
}

#[Swag.ConstExpr, Swag.Safety(.Math, false)]
func powPrint(count: u64)->u64
{
    var hash, state = 1_u64
    for _ in count
    {
        state = next(state)
        hash  = mix(hash, cast #bit (u64, Swag.pow(argument64(state), argument64(state * #wrap 31))))
        hash  = mix(hash, cast(u64, cast #bit (u32, Swag.pow(argument32(state), argument32(state * #wrap 31)))))
    }

    return hash
}

#[Swag.ConstExpr, Swag.Safety(.Math, false)]
func atan2Print(count: u64)->u64
{
    var hash, state = 1_u64
    for _ in count
    {
        state = next(state)
        hash  = mix(hash, cast #bit (u64, Swag.atan2(argument64(state), argument64(state * #wrap 31))))
        hash  = mix(hash, cast(u64, cast #bit (u32, Swag.atan2(argument32(state), argument32(state * #wrap 31)))))
    }

    return hash
}

#[Swag.ConstExpr, Swag.Safety(.Math, false)]
func asinhPrint(count: u64)->u64
{
    var hash, state = 1_u64
    for _ in count
    {
        state = next(state)
        hash  = mix(hash, cast #bit (u64, Swag.asinh(argument64(state))))
        hash  = mix(hash, cast(u64, cast #bit (u32, Swag.asinh(argument32(state)))))
    }

    return hash
}

#[Swag.ConstExpr, Swag.Safety(.Math, false)]
func acoshPrint(count: u64)->u64
{
    var hash, state = 1_u64
    for _ in count
    {
        state = next(state)
        hash  = mix(hash, cast #bit (u64, Swag.acosh(argument64(state))))
        hash  = mix(hash, cast(u64, cast #bit (u32, Swag.acosh(argument32(state)))))
    }

    return hash
}

#[Swag.ConstExpr, Swag.Safety(.Math, false)]
func atanhPrint(count: u64)->u64
{
    var hash, state = 1_u64
    for _ in count
    {
        state = next(state)
        hash  = mix(hash, cast #bit (u64, Swag.atanh(argument64(state))))
        hash  = mix(hash, cast(u64, cast #bit (u32, Swag.atanh(argument32(state)))))
    }

    return hash
}

#[Swag.ConstExpr, Swag.Safety(.Math, false)]
func expm1Print(count: u64)->u64
{
    var hash, state = 1_u64
    for _ in count
    {
        state = next(state)
        hash  = mix(hash, cast #bit (u64, Swag.expm1(argument64(state))))
        hash  = mix(hash, cast(u64, cast #bit (u32, Swag.expm1(argument32(state)))))
    }

    return hash
}

#[Swag.ConstExpr, Swag.Safety(.Math, false)]
func log1pPrint(count: u64)->u64
{
    var hash, state = 1_u64
    for _ in count
    {
        state = next(state)
        hash  = mix(hash, cast #bit (u64, Swag.log1p(argument64(state))))
        hash  = mix(hash, cast(u64, cast #bit (u32, Swag.log1p(argument32(state)))))
    }

    return hash
}

#[Swag.ConstExpr, Swag.Safety(.Math, false)]
func cbrtPrint(count: u64)->u64
{
    var hash, state = 1_u64
    for _ in count
    {
        state = next(state)
        hash  = mix(hash, cast #bit (u64, Swag.cbrt(argument64(state))))
        hash  = mix(hash, cast(u64, cast #bit (u32, Swag.cbrt(argument32(state)))))
    }

    return hash
}

#[Swag.ConstExpr, Swag.Safety(.Math, false)]
func hypotPrint(count: u64)->u64
{
    var hash, state = 1_u64
    for _ in count
    {
        state = next(state)
        hash  = mix(hash, cast #bit (u64, Swag.hypot(argument64(state), argument64(state * #wrap 31))))
        hash  = mix(hash, cast(u64, cast #bit (u32, Swag.hypot(argument32(state), argument32(state * #wrap 31)))))
    }

    return hash
}

#test
{
    var count = 20000_u64
    Swag.check(sinPrint(count) == 0x3BFC4BA962829A54)
    Swag.check(cosPrint(count) == 0x78320459C12DC9FB)
    Swag.check(tanPrint(count) == 0x52A6E013790B0401)
    Swag.check(sinhPrint(count) == 0x610A1DAB964C04B4)
    Swag.check(coshPrint(count) == 0x8F535E104C81571A)
    Swag.check(tanhPrint(count) == 0x2462CBBDA194C2EE)
    Swag.check(asinPrint(count) == 0x6521042899C571C3)
    Swag.check(acosPrint(count) == 0x6216F622958450B4)
    Swag.check(atanPrint(count) == 0x35BE308E7453A1C4)
    Swag.check(logPrint(count) == 0x8739DB1749EFCFC4)
    Swag.check(log2Print(count) == 0x344056D0F8E95A48)
    Swag.check(log10Print(count) == 0xF52F8670F3023101)
    Swag.check(expPrint(count) == 0x7F167D90FF9CB001)
    Swag.check(exp2Print(count) == 0x43E0FAA6C377E1E5)
    Swag.check(powPrint(count) == 0x709F68D1E8E17EAF)
    Swag.check(atan2Print(count) == 0xF075F59F10639447)
    Swag.check(asinhPrint(count) == 0xD88BE53040B5DA38)
    Swag.check(acoshPrint(count) == 0xEDC9189DC6DE6660)
    Swag.check(atanhPrint(count) == 0x6C37D0D3B0743A5D)
    Swag.check(expm1Print(count) == 0xB0C80D04261F1E79)
    Swag.check(log1pPrint(count) == 0xEAFE0A972FD3446C)
    Swag.check(cbrtPrint(count) == 0x033CA875316440DE)
    Swag.check(hypotPrint(count) == 0x3F7A5A0C540483D3)
}

// The compiler runs the same code.
#assert(sinPrint(20000) == 0x3BFC4BA962829A54)
#assert(cosPrint(20000) == 0x78320459C12DC9FB)
#assert(tanPrint(20000) == 0x52A6E013790B0401)
#assert(sinhPrint(20000) == 0x610A1DAB964C04B4)
#assert(coshPrint(20000) == 0x8F535E104C81571A)
#assert(tanhPrint(20000) == 0x2462CBBDA194C2EE)
#assert(asinPrint(20000) == 0x6521042899C571C3)
#assert(acosPrint(20000) == 0x6216F622958450B4)
#assert(atanPrint(20000) == 0x35BE308E7453A1C4)
#assert(logPrint(20000) == 0x8739DB1749EFCFC4)
#assert(log2Print(20000) == 0x344056D0F8E95A48)
#assert(log10Print(20000) == 0xF52F8670F3023101)
#assert(expPrint(20000) == 0x7F167D90FF9CB001)
#assert(exp2Print(20000) == 0x43E0FAA6C377E1E5)
#assert(powPrint(20000) == 0x709F68D1E8E17EAF)
#assert(atan2Print(20000) == 0xF075F59F10639447)
#assert(asinhPrint(20000) == 0xD88BE53040B5DA38)
#assert(acoshPrint(20000) == 0xEDC9189DC6DE6660)
#assert(atanhPrint(20000) == 0x6C37D0D3B0743A5D)
#assert(expm1Print(20000) == 0xB0C80D04261F1E79)
#assert(log1pPrint(20000) == 0xEAFE0A972FD3446C)
#assert(cbrtPrint(20000) == 0x033CA875316440DE)
#assert(hypotPrint(20000) == 0x3F7A5A0C540483D3)
