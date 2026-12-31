#global #[Swag.StrictSafety]
#global private

using Core, Gpu.Vulkan

// Without a compiler and without a tier that lists one, nothing is found and nothing is cooked:
// a lookup is missing and a load fails, saying why.
#test
{
    let directory = emptyTestDirectory("nocompiler")
    defer discard catch Directory.delete(directory, recurse: true)
    let tiers: [1] Cook.Tier = [{path: directory}]
    var cache: ShaderCache
    cache.open({cook: {tiers: tiers}}, null)
    Swag.require(not cache.canCompile() and cache.toolchain() == "")

    const Text = "the text of a stage"
    let found = cache.find({text: Text, stage: .Compute})
    Swag.require(found.origin == .Missing and found.words.isEmpty() and found.error.count > 0)

    var error: Swag.Error
    discard catch cache.load({text: Text, stage: .Compute, fileName: "test"}) into error
    Swag.require(error.value() and Errors.message(error.value()) == "the shader 'test' needs a compiler or a cooked stage")
    Swag.require(cache.stats().missing == 2 and cache.stats().compiled == 0)

    requireError(try Renderer.bakeFallbackStages(ref cache, {}), Gpu.ShaderCompilationError,
                 message: "cannot bake the vertex stage of 'material.Depth' (the shader 'material.Depth' needs a compiler or a cooked stage)")
    Swag.require(cache.stats().missing == 3 and cache.stats().compiled == 0)
    Swag.require(not File.exists(Path.combine(directory, ShaderToolchainFileName)))
}

// A tier lists the compilers of its shaders; a cache without a compiler keys its lookups with
// them, in order, each once.
#test
{
    let directory = emptyTestDirectory("toolchains")
    defer discard catch Directory.delete(directory, recurse: true)
    discard expect File.writeAllText(Path.combine(directory, ShaderToolchainFileName), "first\r\nsecond\n\nfirst\n")
    let tiers: [1] Cook.Tier = [{path: directory, access: .Read}]
    var cache: ShaderCache
    cache.open({cook: {tiers: tiers}, compile: false})
    Swag.require(cache.toolchain() == "first")
    let found = cache.find({text: "the text of a stage", stage: .Compute})
    Swag.require(found.origin == .Missing)
}

// Exact stock geometry shares its ordinary pack without making old virtual packs unreadable.
#test
{
    let shared = cookDirectory()
    let legacy = cookDirectory()
    defer
    {
        catch Directory.delete(legacy, recurse: true)
        catch Directory.delete(shared, recurse: true)
    }

    var common, virtualOnly: ShaderCache
    common.open({cook: {tiers: [{path: shared}]}})
    virtualOnly.open({cook: {tiers: [{path: legacy}]}})

    let modes: [5] struct { pass: ShadingPass, bits: u64, mesh, drawPages: bool } = [
        {.Opaque, 0, false, false},
        {.Depth, ShaderKey.PagedBit, false, true},
        {.GBuffer, ShaderKey.DeformedBit, false, false},
        {.Visibility, ShaderKey.PagedBit, true, true},
        {.Shadow, ShaderKey.PagedBit, true, false}]
    for mode in modes
    {
        var key = ShaderKey.forPass(mode.bits, mode.pass, false, false)
        key.bits |= mode.bits
        key.drawPages = mode.drawPages
        let ordinary = surfaceStages(key, false, false, false, mode.mesh, false)
        key.virtualBaseColor = true
        let virtual = surfaceStages(key, false, false, false, mode.mesh, false)
        let pairs: [3] struct {stage: Gpu.ShaderTextStage, regular, specific: string} = [
            {.Vertex, ordinary.vertex, virtual.vertex},
            {.Task, ordinary.task, virtual.task},
            {.Mesh, ordinary.mesh, virtual.mesh}]
        for pair in pairs where pair.regular.count
        {
            let source = Gpu.ShaderTextSource{pair.specific, pair.stage}
            let regular = expect common.load({pair.regular, pair.stage})
            let old = virtualOnly.cookMissing(source)
            Swag.require(old.origin != .Missing and old.words.toSlice() == regular.toSlice())

            let compiled = common.stats().compiled
            let reused = expect common.load(source)
            Swag.require(reused.toSlice() == regular.toSlice() and common.stats().compiled == compiled)
            Swag.require(virtualOnly.find({pair.regular, pair.stage}).origin == .Missing)
            Swag.require(virtualOnly.find(source).words.toSlice() == old.words.toSlice())

            let edited = String.join(pair.specific, "\n")
            Swag.require(sharedVirtualGeometry(edited, pair.stage).isEmpty())
        }
    }
}
