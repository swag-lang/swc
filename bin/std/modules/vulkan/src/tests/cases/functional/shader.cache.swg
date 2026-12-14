#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Assets

// Without a compiler and without a tier that lists one, nothing is found and nothing is cooked:
// a lookup is missing and a load fails, saying why.
#test
{
    let directory = emptyTestDirectory("nocompiler")
    defer discard catch Directory.delete(directory, recurse: true)
    let tiers: [1] Cook.Tier = [{path: directory}]
    var cache: Vulkan.Shader.Cache
    cache.open({cook: {tiers: tiers}, compile: false})
    Swag.require(not cache.canCompile() and cache.toolchain() == "")

    let text  = expect File.readAllText(testFixturePath("fill.comp"))
    let found = cache.find({text: text, stage: .Compute})
    Swag.require(found.origin == .Missing and found.words.isEmpty() and found.error.count > 0)

    var failure: Swag.Error
    discard catch cache.load({text: text, stage: .Compute}) into failure
    Swag.require(failure.value() != null)
    Swag.require(cache.stats().missing == 2 and cache.stats().compiled == 0)
    Swag.require(not File.exists(Path.combine(directory, Vulkan.Shader.ToolchainFileName)))
}

// A tier lists the compilers of its shaders; a cache without a compiler keys its lookups with
// them, in order, each once.
#test
{
    let directory = emptyTestDirectory("toolchains")
    defer discard catch Directory.delete(directory, recurse: true)
    discard expect File.writeAllText(Path.combine(directory, Vulkan.Shader.ToolchainFileName), "first\r\nsecond\n\nfirst\n")
    let tiers: [1] Cook.Tier = [{path: directory, access: .Read}]
    var cache: Vulkan.Shader.Cache
    cache.open({cook: {tiers: tiers}, compile: false})
    Swag.require(cache.toolchain() == "first")
    let found = cache.find({text: "#version 450\nvoid main() {}\n", stage: .Compute})
    Swag.require(found.origin == .Missing)
}

// An include line names a file between quotes, with any spacing around the directive.
#test
{
    Swag.require(Vulkan.Shader.Cache.includedName("#include \"common.glsl\"") == "common.glsl")
    Swag.require(Vulkan.Shader.Cache.includedName("  #  include   \"dir/a.glsl\"  ") == "dir/a.glsl")
    Swag.require(Vulkan.Shader.Cache.includedName("#include <system.glsl>") == "")
    Swag.require(Vulkan.Shader.Cache.includedName("#define include \"x\"") == "")
    Swag.require(Vulkan.Shader.Cache.includedName("// #include \"x\"") == "")
}
