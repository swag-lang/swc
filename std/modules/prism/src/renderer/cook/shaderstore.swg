#global internal

using Core

// Gives a device its own store with the local, baked and shared tiers in precedence order.
func openShaderStore(directory, bakedDirectory, sharedDirectory: string, compile: bool, compatible: [..] const string)->*ShaderCache
{
    catch Directory.create(directory, true)
    var baked = String.from(bakedDirectory)
    if baked.isEmpty()
    {
        baked = Env.variable("SWAG_PRISM_SHADERS")
    }

    if baked.isEmpty()
    {
        if let location = Path.directoryName(Env.executablePath())
        {
            baked = Path.combine(location, "prism-shaders")
        }
    }

    let local = Path.combine(directory, "shaders")
    var tiers: Array!{Cook.Tier}
    tiers.add({path: local})
    if Directory.exists(baked)
    {
        tiers.add({path: baked, access: .Read})
    }

    if sharedDirectory.count
    {
        tiers.add({path: sharedDirectory, shared: true})
    }

    let result = Memory.new!{ShaderCache}()
    result.open({cook: {tiers: tiers.toSlice()}, compile, compatibleToolchains: compatible})
    return result
}
