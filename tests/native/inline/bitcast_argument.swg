#global private

// The bit cast of an expanded call keeps its bits when it is itself an argument of an expanded call.

func swapSample(value: u32)->u32 => Swag.byteSwap(value)

#[Swag.Inline]
func swapSampleInline(value: u32)->u32 => Swag.byteSwap(value)

func toSample(sample: f32)->s32
{
    if sample >= 1
    {
        return 32767
    }
    return cast(s32, sample * 32768)
}

#[Swag.Inline]
func toSampleInline(sample: f32)->s32 => cast(s32, sample * 32768)

#[Swag.NoInline]
func readStored(bits: u32)->s32
{
    let sample = cast #bit(f32, swapSample(bits))
    return toSample(sample)
}

#[Swag.NoInline]
func readDirect(bits: u32)->s32 => toSample(cast #bit(f32, swapSample(bits)))

#[Swag.NoInline]
func readDirectInline(bits: u32)->s32 => toSampleInline(cast #bit(f32, swapSampleInline(bits)))

#[Swag.NoInline]
func readConverted(bits: u8)->s32 => toSampleInline(cast(f32, cast #wrap(u8, swapSampleInline(cast(u32, bits) << 24))))

#test
{
    // The bytes of 0.5 as 'f32', in the other order
    let bits = 0x0000003F_u32
    Swag.require(readStored(bits) == 16384)
    Swag.require(readDirect(bits) == 16384)
    Swag.require(readDirectInline(bits) == 16384)
    Swag.require(readConverted(3) == 3 * 32768)
}
