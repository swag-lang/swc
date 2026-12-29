#global namespace SoftGpu.SoftGpuTests
#global #[Swag.StrictSafety]

using Swag, Core, Gpu.SoftGpu.Image

// Requires that a texel holds `value`.
func requireUint(texture: *const Image.Texture, x, y, z: s32, level, layer, value: u32, loc: Swag.SourceCodeLocation = #callerlocation)
{
    let got = texture.fetchUint(x, y, z, level, layer, 0)[0]
    if got != value
    {
        Console.println(Format.toString("texel %, %, % of level % and layer %: got %, expected % (line %)", x, y, z, level, layer, got, value, loc.lineStart))
        Swag.require(false)
    }
}

// Every atomic operation reaches the texel that its coordinate names, in images of every dimension and at the level of
// their descriptor. Two workgroups of four invocations run them one after the other.
func atomicEverywhere(checked: bool)
{
    var plain   = expect Image.Texture.create({format: .R32Uint, width: 4, height: 2})
    var layered = expect Image.Texture.create({format: .R32Uint, dimension: .Array2D, width: 2, height: 2, layers: 2})
    var volume  = expect Image.Texture.create({format: .R32Uint, dimension: .Texture3D, width: 2, height: 2, depth: 2})
    var line    = expect Image.Texture.create({format: .R32Uint, width: 8, height: 1, levels: 2})
    var lines   = expect Image.Texture.create({format: .R32Uint, dimension: .Array2D, width: 4, height: 1, layers: 2})
    var cube    = expect Image.Texture.create({format: .R32Uint, dimension: .Cube, width: 2, height: 2})
    var cubes   = expect Image.Texture.create({format: .R32Uint, dimension: .CubeArray, width: 2, height: 2, layers: 2})
    plain.storeUint(2, 0, 0, 0, 0, 0, [1000, 0, 0, 0])
    plain.storeUint(1, 1, 0, 0, 0, 0, [0xFFFF, 0, 0, 0])
    plain.storeUint(3, 1, 0, 0, 0, 0, [2, 0, 0, 0])
    cubes.storeUint(0, 0, 0, 0, 11, 0, [5, 0, 0, 0])
    cubes.storeUint(1, 0, 0, 0, 11, 0, [6, 0, 0, 0])
    cube.storeUint(0, 0, 0, 0, 5, 0, [10, 0, 0, 0])
    line.storeUint(0, 0, 0, 1, 0, 0, [100, 0, 0, 0])
    lines.storeUint(0, 0, 0, 0, 1, 0, [1000, 0, 0, 0])

    var binds = TestBindings{}
    binds.addTexture(0, 0, 0, ref plain)
    binds.addTexture(0, 1, 0, ref layered)
    binds.addTexture(0, 2, 0, ref volume)
    binds.addTexture(0, 3, 0, ref line, 1)
    binds.addTexture(0, 4, 0, ref lines)
    binds.addTexture(0, 5, 0, ref cube)
    binds.addTexture(0, 6, 0, ref cubes)
    let out    = binds.addZeroBuffer(0, 8, 0, 24)
    var module = loadModule("image-atomic.spv", checked)
    module.runCompute(unwrap module.entry("main"), ref binds, [2, 1, 1])
    requireNoFault(ref module)

    let expected: [8] u32 = [8, 21, 93, 0xFF, 0xFF, 0xFF00, 7, 8]
    for i in 8_s32
    {
        requireUint(ref plain, i & 3, i >> 2, 0, 0, 0, expected[i])
        Swag.require(binds.word(out, cast(u32, i)) == cast(u32, i))
        Swag.require(binds.word(out, cast(u32, 8 + i)) == 0)
        Swag.require(binds.word(out, cast(u32, 16 + i)) == cast(u32, 1115 + (i & 1)))
    }

    requireUint(ref layered, 1, 1, 0, 0, 1, 0xFFFF_FFF9)
    requireUint(ref layered, 0, 1, 0, 0, 0, 3)
    requireUint(ref volume, 1, 0, 1, 0, 0, 28)
    requireUint(ref volume, 1, 0, 0, 0, 0, 0)
    requireUint(ref line, 3, 0, 0, 1, 0, 28)
    requireUint(ref line, 3, 0, 0, 0, 0, 0)
    requireUint(ref lines, 2, 0, 0, 0, 1, 28)
    requireUint(ref lines, 3, 0, 0, 0, 0, 88)
    requireUint(ref cube, 1, 0, 0, 0, 4, 28)
    requireUint(ref cubes, 0, 1, 0, 0, 9, 28)
    requireUint(ref cubes, 1, 1, 0, 0, 7, 77)
}

#test
{
    atomicEverywhere(false)
    atomicEverywhere(true)
}

// Runs a case of `image-atomic-fault.comp` in a checked module.
func runAtomicFault(which: u32, guarded: bool)->Gpu.SoftGpu.Spirv.Module
{
    var plain  = expect Image.Texture.create({format: .R32Uint, width: 4, height: 2})
    var module = loadModule("image-atomic-fault.spv", checked: true)
    var binds  = TestBindings{}
    binds.addTexture(0, 0, 0, ref plain)
    discard binds.addZeroBuffer(0, 1, 0, 1)
    binds.setPush([which, guarded ? 1_u32 : 0])
    module.runCompute(unwrap module.entry("main"), ref binds, [1, 1, 1])
    requireUint(ref plain, 0, 0, 0, 0, 0, which == 0 and guarded ? 1_u32 : (which == 1 and guarded ? 5_u32 : 0))
    return module
}

// What an atomic returns outside its image is undefined, and so is a texel that receives a value never set. An atomic
// that writes nothing is not a fault.
#test
{
    let returned = runAtomicFault(0, false)
    Swag.require(returned.faults().count == 1)
    Swag.require(returned.faults()[0].kind == .Unset)
    Swag.require(returned.faults()[0].message().contains("to a buffer"))
    let written = runAtomicFault(1, false)
    Swag.require(written.faults().count == 1)
    Swag.require(written.faults()[0].kind == .Unset)
    Swag.require(written.faults()[0].message().contains("OpAtomicIAdd: writes a value that was never set to an image"))
    requireNoFault(runAtomicFault(2, false))
    for which in 3_u32
    {
        requireNoFault(runAtomicFault(which, true))
    }
}

// A texture whose texels are not a 32-bit word is left alone.
#test
{
    var plain  = expect Image.Texture.create({format: .Rgba32Float, width: 4, height: 2})
    var module = loadModule("image-atomic-fault.spv", checked: true)
    var binds  = TestBindings{}
    binds.addTexture(0, 0, 0, ref plain)
    let out = binds.addZeroBuffer(0, 1, 0, 1)
    binds.setPush([0_u32, 1])
    module.runCompute(unwrap module.entry("main"), ref binds, [1, 1, 1])
    Swag.require(binds.word(out, 0) == 0)
    Swag.require(plain.fetchFloat(0, 0, 0, 0, 0, 0).x == 0)
}

// An image of 64-bit integers is refused.
#test
{
    Swag.require(parseFailure(loadWords("image-int64.spv").toSlice()).contains("unsupported image of 64-bit integers"))
}
