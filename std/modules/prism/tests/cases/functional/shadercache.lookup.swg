#global private

using Core, Prism.Vulkan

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
