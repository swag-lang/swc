#global #[Swag.StrictSafety]

using Core

func autoMapFixture(count: u64, mask: u32, cpu = false)
{
    var source, target: [263] u32
    let bits = mask
    for i in source.count
    {
        source[i] = cast(u32, i) * 11 + 3
        target[i] = 0xDEAD_BEEF
    }

    if cpu
    {
        parallel for #cpu |ref target, const source, bits| i in 3 until count + 3
        {
            target[i] = (source[i] ^ bits) & 0x00FF_FFFF_u32
        }
    }
    else
    {
        parallel for |ref target, const source, bits| i in 3 until count + 3
        {
            target[i] = (source[i] ^ bits) & 0x00FF_FFFF_u32
        }
    }

    for i in cast(u32, target.count)
    {
        let expected = i >= 3 and i < count + 3 ? (source[i] ^ bits) & 0x00FF_FFFF_u32 : 0xDEAD_BEEF_u32
        Swag.require(target[i] == expected)
    }
}

func mapFixtureProfile()->Swag.ComputeProfile
{
    return {nativeUnitsPerMs: 1, gpuUnitsPerMs: 100_000, uploadBytesPerMs: 100_000, downloadBytesPerMs: 100_000,
            startupUs: 500, pipelineUs: 300, submitWaitUs: 100, smallHostUnits: 13}
}
