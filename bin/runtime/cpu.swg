#global namespace Swag

// An optional instruction family that can be selected at runtime.
public enum CpuFeature: u32
{
    Aes                         = 1        // AES block rounds and round-key operations.
    CarrylessMultiply           = 2        // Carry-less multiplication of polynomial coefficients.
    Sha                         = 4        // SHA-1 and SHA-256 compression instructions.
    WideCarrylessMultiply       = 8        // 256-bit carry-less multiplication with independent 128-bit lanes.
    CarrylessMultiply512        = 16       // 512-bit carry-less multiplication with independent 128-bit lanes.
    MultiplyAdd52               = 32       // Packed 52-bit unsigned integer multiply-add.
    WideAes                     = 64       // AES rounds across two independent 128-bit lanes.
    CarrylessMultiplyShuffle512 = 128      // 512-bit carry-less multiplication and lane-local byte shuffles.
    PackedRotate                = 256      // Packed 32-bit and 64-bit lane rotates.
    WideByteDot                 = 512      // 512-bit unsigned-byte and signed-byte dot products.
    PackedWordDot               = 1024     // 128-bit and 256-bit signed-word dot products.
}

private
{
    func __x64CpuId(result: *[4] u32, leaf, subleaf: u32)
    func __x64ReadXcr0()->u32

    const CpuFeaturesDetected = 1_u32 << 31
    const XsaveFlags = (1_u32 << 26) | (1_u32 << 27)
    const AvxState   = 0x6_u32

    // XCR0 must enable XMM, YMM, opmask and the upper ZMM register state.
    const Avx512State = 0xE6_u32
    var cpuFeatureBits: u32

    #[Swag.NoInline]
    func detectCpuFeatures()->u32
    {
        var registers: [4] u32
        Swag.__x64CpuId(ref registers, 0, 0)
        let maxLeaf = registers[0]
        var bits    = CpuFeaturesDetected
        var osXsave = false

        if maxLeaf >= 1
        {
            Swag.__x64CpuId(ref registers, 1, 0)
            let ecx = registers[2]
            osXsave = (ecx & XsaveFlags) == XsaveFlags
            if ecx & (1_u32 << 25)
            {
                bits |= cast(u32, CpuFeature.Aes)
            }

            if ecx & (1_u32 << 1)
            {
                bits |= cast(u32, CpuFeature.CarrylessMultiply)
            }
        }

        if maxLeaf >= 7
        {
            Swag.__x64CpuId(ref registers, 7, 0)
            let ebx = registers[1]
            let ecx = registers[2]
            if ebx & (1_u32 << 29)
            {
                bits |= cast(u32, CpuFeature.Sha)
            }

            let avx512Supported  = (ebx & (1_u32 << 16)) != 0
            let wideAesSupported = (ecx & (1_u32 << 9)) != 0
            let xcr0 = osXsave and (avx512Supported or wideAesSupported) ? Swag.__x64ReadXcr0() : 0_u32
            let avx512Enabled    = avx512Supported and (xcr0 & Avx512State) == Avx512State
            if wideAesSupported and (xcr0 & AvxState) == AvxState
            {
                bits |= cast(u32, CpuFeature.WideAes)
            }

            if avx512Enabled and (ebx & (1_u32 << 31)) != 0
            {
                bits |= cast(u32, CpuFeature.PackedRotate)
            }

            const MultiplyAddFeatures = (1_u32 << 21) | (1_u32 << 31)
            if avx512Enabled and (ebx & MultiplyAddFeatures) == MultiplyAddFeatures
            {
                bits |= cast(u32, CpuFeature.MultiplyAdd52)
            }

            if avx512Enabled and (ebx & (1_u32 << 31)) != 0 and (ecx & (1_u32 << 11)) != 0
            {
                bits |= cast(u32, CpuFeature.PackedWordDot)
                if (ebx & (1_u32 << 30)) != 0
                {
                    bits |= cast(u32, CpuFeature.WideByteDot)
                }
            }

            if ecx & (1_u32 << 10)
            {
                bits |= cast(u32, CpuFeature.WideCarrylessMultiply)
                if avx512Enabled
                {
                    bits |= cast(u32, CpuFeature.CarrylessMultiply512)
                    if ebx & (1_u32 << 30)
                    {
                        bits |= cast(u32, CpuFeature.CarrylessMultiplyShuffle512)
                    }
                }
            }
        }

        Swag.atomicStore(ref cpuFeatureBits, bits)
        return bits
    }
}

// Reports whether the executing CPU supports `feature`.
//
// Use this query before running instructions that require [[Swag.CpuFeature]].
// During compile-time execution it reports the compiler host's capabilities.
#[Swag.Inline]
public func hasCpuFeature(feature: CpuFeature)->bool
{
    var bits = Swag.atomicLoad(ref cpuFeatureBits)
    if not bits
    {
        bits = detectCpuFeatures()
    }

    return (bits & cast(u32, feature)) != 0
}
