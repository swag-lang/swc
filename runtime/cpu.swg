#global #[Swag.StrictSafety, Swag.NeverLocks]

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

// What the CPU reports about its instruction families, before the operating system's say.
//
// The leaves a CPU does not have are zero, and so is `xcr0` when XGETBV cannot run.
#[Swag.NoDoc]
struct CpuIdentity
{
    leaf1Ecx: u32     // CPUID leaf 1, ECX.
    leaf7Ebx: u32     // CPUID leaf 7, subleaf 0, EBX.
    leaf7Ecx: u32     // CPUID leaf 7, subleaf 0, ECX.
    xcr0:     u32     // Register state the operating system saves.
}

// Returns the [[Swag.CpuFeature]] bits of the families `cpu` can run: those it implements and
// whose registers the operating system saves.
#[Swag.NoDoc]
internal func cpuFeaturesOf(cpu: CpuIdentity)->u32
{
    // Bits of leaf 7, EBX.
    const Avx512Foundation = 1_u32 << 16
    const Avx512Multiply52 = 1_u32 << 21
    const ShaExtensions    = 1_u32 << 29
    const Avx512ByteWord   = 1_u32 << 30
    const Avx512Length     = 1_u32 << 31

    // Bits of leaf 7, ECX.
    const VectorAes       = 1_u32 << 9
    const VectorCarryless = 1_u32 << 10
    const VectorNeural    = 1_u32 << 11

    // XCR0 bits for the XMM and YMM registers, then with the opmask and upper ZMM registers.
    const AvxState    = 0x06_u32
    const Avx512State = 0xE6_u32

    let ebx    = cpu.leaf7Ebx
    let ecx    = cpu.leaf7Ecx
    var result = 0_u32

    if cpu.leaf1Ecx & (1_u32 << 25)
    {
        result |= cast(u32, CpuFeature.Aes)
    }

    if cpu.leaf1Ecx & (1_u32 << 1)
    {
        result |= cast(u32, CpuFeature.CarrylessMultiply)
    }

    if ebx & ShaExtensions
    {
        result |= cast(u32, CpuFeature.Sha)
    }

    if (cpu.xcr0 & AvxState) != AvxState
    {
        return result
    }

    if ecx & VectorAes
    {
        result |= cast(u32, CpuFeature.WideAes)
    }

    if ecx & VectorCarryless
    {
        result |= cast(u32, CpuFeature.WideCarrylessMultiply)
    }

    if (cpu.xcr0 & Avx512State) != Avx512State or not (ebx & Avx512Foundation)
    {
        return result
    }

    if ecx & VectorCarryless
    {
        result |= cast(u32, CpuFeature.CarrylessMultiply512)
        if ebx & Avx512ByteWord
        {
            result |= cast(u32, CpuFeature.CarrylessMultiplyShuffle512)
        }
    }

    // The remaining families also run on 128-bit and 256-bit registers.
    if not (ebx & Avx512Length)
    {
        return result
    }

    result |= cast(u32, CpuFeature.PackedRotate)
    if ebx & Avx512Multiply52
    {
        result |= cast(u32, CpuFeature.MultiplyAdd52)
    }

    if ecx & VectorNeural
    {
        result |= cast(u32, CpuFeature.PackedWordDot)
        if ebx & Avx512ByteWord
        {
            result |= cast(u32, CpuFeature.WideByteDot)
        }
    }

    return result
}

private
{
    func __x64CpuId(result: *[4] u32, leaf, subleaf: u32)
    func __x64ReadXcr0()->u32

    // Marks `cpuFeatureBits` as known, whatever the CPU supports.
    const CpuFeaturesDetected = 1_u32 << 31
    var cpuFeatureBits: AtomicValue!{u32}

    #[Swag.NoInline]
    func detectCpuFeatures()->u32
    {
        // XGETBV needs both XSAVE and its activation by the operating system.
        const XsaveFlags = (1_u32 << 26) | (1_u32 << 27)
        var cpu:       CpuIdentity
        var registers: [4] u32
        Swag.__x64CpuId(ref registers, 0, 0)
        let maxLeaf = registers[0]

        if maxLeaf >= 1
        {
            Swag.__x64CpuId(ref registers, 1, 0)
            cpu.leaf1Ecx = registers[2]
            if (cpu.leaf1Ecx & XsaveFlags) == XsaveFlags
            {
                cpu.xcr0 = Swag.__x64ReadXcr0()
            }
        }

        if maxLeaf >= 7
        {
            Swag.__x64CpuId(ref registers, 7, 0)
            cpu.leaf7Ebx = registers[1]
            cpu.leaf7Ecx = registers[2]
        }

        let bits = CpuFeaturesDetected | cpuFeaturesOf(cpu)
        cpuFeatureBits.storeRelease(bits)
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
    var bits = cpuFeatureBits.loadAcquire()
    if not bits
    {
        bits = detectCpuFeatures()
    }

    return (bits & cast(u32, feature)) != 0
}
