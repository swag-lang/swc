#global private

#test
{
    #static if #hastag("PackedRotateRequired")
    {
        Swag.require(Swag.hasCpuFeature(.PackedRotate))
    }
    if not Swag.hasCpuFeature(.PackedRotate)
    {
        return
    }

    let narrow32: #simd [4] u32 = [0x80000001_u32, 0x11223344, 0x76543210, 0x00001000]
    let wide32:   #simd [8] u32 = [0x80000001_u32, 0x11223344, 0x76543210, 0x00001000, 0, 0xFF, 0xFFFFFFFF, 0x80000000]
    let narrow64: #simd [2] u64 = [0x8000000000000001_u64, 0x1122334455667788]
    let wide64:   #simd [4] u64 = [0x8000000000000001_u64, 0x1122334455667788, 0xFFFFFFFFFFFFFFFF, 0x0001000000000000]

    let rotatedNarrow32 = Swag.vecRotateRight(narrow32, 7)
    let rotatedWide32   = Swag.vecRotateRight(wide32, 32)
    let rotatedNarrow64 = Swag.vecRotateRight(narrow64, 63)
    let rotatedWide64   = Swag.vecRotateRight(wide64, 255)
    for lane in 4
    {
        Swag.require(rotatedNarrow32[lane] == Swag.ror(narrow32[lane], 7))
    }
    for lane in 8
    {
        Swag.require(rotatedWide32[lane] == wide32[lane])
    }
    for lane in 2
    {
        Swag.require(rotatedNarrow64[lane] == Swag.ror(narrow64[lane], 63))
    }
    for lane in 4
    {
        Swag.require(rotatedWide64[lane] == Swag.ror(wide64[lane], 255))
    }
}
