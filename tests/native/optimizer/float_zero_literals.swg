#global private

#[Swag.NoInline]
func floatBits32(value: f32)->u32
{
    var stored = value
    return deref cast(*const u32, (ref stored))
}

#[Swag.NoInline]
func floatBits64(value: f64)->u64
{
    var stored = value
    return deref cast(*const u64, (ref stored))
}

// Literal arguments must preserve the sign bit of zero through both the JIT
// and native calling conventions, even when positive zero is made in a register.
#test
{
    Swag.require(floatBits32(0.0) == 0)
    Swag.require(floatBits32(-0.0) == 0x8000_0000)
    Swag.require(floatBits32(0.5) == 0x3F00_0000)
    Swag.require(floatBits64(0.0) == 0)
    Swag.require(floatBits64(-0.0) == 0x8000_0000_0000_0000)
    Swag.require(floatBits64(0.5) == 0x3FE0_0000_0000_0000)
}
