const HostCryptoFeatures = #run
{
    return [Swag.hasCpuFeature(.Aes), Swag.hasCpuFeature(.CarrylessMultiply), Swag.hasCpuFeature(.Sha)]
}

#test
{
    Swag.require(HostCryptoFeatures[0] == Swag.hasCpuFeature(.Aes))
    Swag.require(HostCryptoFeatures[1] == Swag.hasCpuFeature(.CarrylessMultiply))
    Swag.require(HostCryptoFeatures[2] == Swag.hasCpuFeature(.Sha))
}

const EveryLeaf7Ebx = 0xFFFF_FFFF_u32
const EveryLeaf7Ecx = 0xFFFF_FFFF_u32

func hasFeature(cpu: Swag.CpuIdentity, feature: Swag.CpuFeature)->bool
{
    return (Swag.cpuFeaturesOf(cpu) & cast(u32, feature)) != 0
}

// A family on wide registers needs the operating system to save them; 128-bit ones do not.
#test
{
    let implemented = Swag.CpuIdentity{0xFFFF_FFFF, EveryLeaf7Ebx, EveryLeaf7Ecx, 0}
    for feature in [Swag.CpuFeature.Aes, .CarrylessMultiply, .Sha]
    {
        Swag.require(hasFeature(implemented, feature))
    }

    for feature in [Swag.CpuFeature.WideAes, .WideCarrylessMultiply]
    {
        Swag.require(not hasFeature(implemented, feature))

        var saved = implemented
        saved.xcr0 = 0x06
        Swag.require(hasFeature(saved, feature))
    }

    for feature in [Swag.CpuFeature.CarrylessMultiply512, .MultiplyAdd52, .CarrylessMultiplyShuffle512, .PackedRotate, .WideByteDot, .PackedWordDot]
    {
        var saved = implemented
        saved.xcr0 = 0x06
        Swag.require(not hasFeature(saved, feature))

        saved.xcr0 = 0xE6
        Swag.require(hasFeature(saved, feature))
    }
}

// Every 512-bit family needs the foundation, and the ones that also run on narrower registers
// need the variable-length forms.
#test
{
    var cpu = Swag.CpuIdentity{0, EveryLeaf7Ebx & ~(1_u32 << 16), EveryLeaf7Ecx, 0xE6}
    Swag.require(hasFeature(cpu, .WideCarrylessMultiply))
    Swag.require(not hasFeature(cpu, .CarrylessMultiply512))
    Swag.require(not hasFeature(cpu, .PackedRotate))

    cpu.leaf7Ebx = EveryLeaf7Ebx & ~(1_u32 << 31)
    Swag.require(hasFeature(cpu, .CarrylessMultiply512))
    Swag.require(hasFeature(cpu, .CarrylessMultiplyShuffle512))
    Swag.require(not hasFeature(cpu, .PackedRotate))
    Swag.require(not hasFeature(cpu, .MultiplyAdd52))
    Swag.require(not hasFeature(cpu, .PackedWordDot))

    cpu.leaf7Ebx = EveryLeaf7Ebx & ~(1_u32 << 30)
    Swag.require(hasFeature(cpu, .PackedWordDot))
    Swag.require(not hasFeature(cpu, .WideByteDot))
    Swag.require(not hasFeature(cpu, .CarrylessMultiplyShuffle512))
}
