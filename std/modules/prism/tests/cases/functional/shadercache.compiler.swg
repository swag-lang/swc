#global private

using Core

// A rejected visibility pixel has no material index. With SPIR-V 1.6 discard can leave a
// helper running, so the reject block must exit before the shader reads the material table.
#test
{
    let cpu = expect openCpuTestDevice()
    defer closeCpuTestDevice(cpu)
    var renderer = expect Renderer.create(cpu, {quality: .Reference, brdfTableSize: 64, brdfTableSamples: 128, cook: {enabled: false}})
    let key      = ShaderKey.forPass(1, .VisibilityResolve, false, false)
    let shaders  = renderer.forwardShaders(key)
    let words    = expect compileStage(shaders.fragment)

    // Inspect the structured control flow.
    // Ending the invocation instead of demoting it also leaves no helper running.
    const OpDemoteToHelperInvocation = 5380_u32
    const OpTerminateInvocation      = 4416_u32
    const OpKill                     = 252_u32
    const OpReturn                   = 253_u32
    var offset   = 5_u64
    var rejected = false
    while offset < words.count
    {
        let header = words[offset]
        offset += header >> 16
        switch header & 0xFFFF
        {
        case OpDemoteToHelperInvocation:
            Swag.require(words[offset] & 0xFFFF == OpReturn)
            rejected = true

        case OpKill, OpTerminateInvocation:
            rejected = true
        }
    }

    Swag.require(rejected)
}

// Returns a stage whose workgroup has `count` invocations.
func fillStage(count: u32)->string
{
    let source = Format.toString("""
        #[Swag.Shader.Compute(%)]
        func fill()
        {
            let at = Swag.Shader.globalInvocationId().x
            Swag.Shader.buffer!{u32}(1, 3, 0)[at] = at
        }

        """, count)
    return testStage("fill", source)
}

const NarrowStage = #run fillStage(32)
const WideStage   = #run fillStage(64)

// A stage compiles at run time; its reflection matches the source, the cache cooks it once
// under the compiler's identity and finds it after, and diagnostics come back as a compile
// error.
#test
{
    let source = Gpu.Vulkan.Shader.Source{text: NarrowStage, stage: .Compute}
    let words  = expect compileStage(source.text)
    let stage  = expect Gpu.Vulkan.Shader.Reflection.parse(words.toSlice())
    Swag.require(stage.workgroupSize[0] == 32 and stage.bindings.count == 1)
    Swag.require(stage.bindings[0].set == 1 and
                 stage.bindings[0].binding == 3 and
                 stage.bindings[0].kind == .StorageBuffer)

    let directory = emptyTestDirectory("compiler")
    defer discard catch Directory.delete(directory, recurse: true)
    let tiers: [1] Cook.Tier = [{path: directory}]
    var cache: ShaderCache
    cache.open({cook: {tiers: tiers}})
    Swag.require(cache.canCompile() and cache.toolchain() == stageCompilerIdentity())
    Swag.require(cache.find(source).origin == .Missing)
    let stored = expect cache.load(source)
    Swag.require(stored.count == words.count)
    let reloaded = cache.find(source)
    Swag.require(reloaded.origin == .Found and
                 reloaded.words.count == words.count and
                 reloaded.words[words.count - 1] == words[words.count - 1])
    Swag.require(cache.stats().compiled == 1)

    // A diagnostic name can describe the same stage when it is used as a fallback.
    let alternate = cache.find({text: source.text, stage: .Compute, fileName: "fallback-compute"})
    Swag.require(alternate.origin == .Found and alternate.words.count == stored.count)
    for word, index in stored
    {
        Swag.require(word == alternate.words[index])
    }

    Swag.require(cache.find({text: source.text, stage: .Fragment}).origin == .Missing)
    Swag.require(cache.stats().compiled == 1)

    // Another text is another shader, and the ends of its lines do not count.
    Swag.require(cache.find({text: WideStage, stage: .Compute}).origin == .Missing)
    var crlf: String = NarrowStage
    crlf.replace("\n", "\r\n")
    Swag.require(cache.find({text: crlf, stage: .Compute}).origin == .Found)

    let broken = #run testStage("fill", "#[Swag.Shader.Compute(1)] func fill() { missing = 1 }\n")
    requireError(try cache.load({text: broken, stage: .Compute, fileName: "broken"}))
    requireError(try cache.load({text: "a text that names no function", stage: .Compute}))
}

// Writes `text` to `name` in `directory`.
func writeShaderFile(directory: string, name: string, text: string)
{
    discard expect File.writeAllText(Path.combine(directory, name), text)
}

// One machine publishes to a shared tier; a second one with an empty local tier finds the
// shader there and compiles nothing; a third one that does not compile finds it through the
// compiler its baked set lists.
#test
{
    let directory = emptyTestDirectory("shared")
    defer discard catch Directory.delete(directory, recurse: true)
    let shared = Path.combine(directory, "shared")
    let source = Gpu.Vulkan.Shader.Source{text: NarrowStage, stage: .Compute}

    var toolchain: String
    scope
    {
        let local = Path.combine(directory, "first")
        let tiers: [2] Cook.Tier = [{path: local}, {path: shared, shared: true}]
        var first: ShaderCache
        first.open({cook: {tiers: tiers, sharedTimeout: PatientTimeout}})
        discard expect first.load(source)
        Swag.require(first.stats().compiled == 1)

        // Observe publication before shutdown starts the shared I/O grace period.
        first.cookCache().tiers[1].work.wait()
        toolchain = first.toolchain()
    }

    scope
    {
        let local = Path.combine(directory, "second")
        let tiers:  [2] Cook.Tier = [{path: local}, {path: shared, shared: true}]
        var second: ShaderCache
        second.open({cook: {tiers: tiers, sharedTimeout: PatientTimeout}})
        Swag.require(second.find(source).origin == .Found)
        Swag.require(second.stats().compiled == 0 and second.stats().cook.sharedHits == 1)
    }

    let baked = Path.combine(directory, "baked")
    expect Directory.create(baked, recurse: true)
    writeShaderFile(baked, ShaderToolchainFileName, Format.toString("%\n", toolchain))
    let local = Path.combine(directory, "third")
    let tiers: [3] Cook.Tier = [{path: local}, {path: baked, access: .Read}, {path: shared, shared: true}]
    var third: ShaderCache
    third.open({cook: {tiers: tiers, sharedTimeout: PatientTimeout}, compile: false})
    Swag.require(not third.canCompile() and third.toolchain() == toolchain)
    let words = expect third.load({text: source.text, stage: .Compute, fileName: "fallback-compute"})
    Swag.require(words[0] == Gpu.Vulkan.Shader.SpirvMagic and third.stats().compiled == 0)
}
