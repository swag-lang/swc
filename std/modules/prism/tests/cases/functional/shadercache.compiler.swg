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

// Distinguishes two compilers by the reflected width they give the same input stage.
struct VersionedStageCompiler
{
    version: string
    output:  string
}

impl IStageCompiler for VersionedStageCompiler
{
    mtd const impl identity()->String => String.from(.version)
    mtd const impl compile(_: string)->Array!{u32} fail => try compileStage(.output)
}

// A development cache must cook the current compiler's stage even when its local tier holds
// the same text from a compiler with a different identity. Reopening must find the new stage.
#test
{
    let directory = emptyTestDirectory("shader-compiler-version")
    defer catch Directory.delete(directory, recurse: true)
    let source = Gpu.ShaderTextSource{text: NarrowStage, stage: .Compute, fileName: "versioned-fill"}
    let tiers: [1] Cook.Tier = [{path: directory}]
    var old = VersionedStageCompiler{version: "compiler-a", output: NarrowStage}
    var current = VersionedStageCompiler{version: "compiler-b", output: WideStage}
    scope
    {
        var first: ShaderCache
        first.open({cook: {tiers: tiers}}, ref old)
        let words = expect first.load(source)
        Swag.require((expect Gpu.Vulkan.Shader.Reflection.parse(words.toSlice())).workgroupSize[0] == 32)
    }

    scope
    {
        var second: ShaderCache
        second.open({cook: {tiers: tiers}}, ref current)
        Swag.require(second.find(source).origin == .Missing, "the previous compiler's pack answered a current lookup")
        let words = expect second.load(source)
        Swag.require(second.stats().compiled == 1)
        Swag.require((expect Gpu.Vulkan.Shader.Reflection.parse(words.toSlice())).workgroupSize[0] == 64)
    }

    var reopened: ShaderCache
    reopened.open({cook: {tiers: tiers}}, ref current)
    let found = reopened.find(source)
    Swag.require(found.origin == .Found and reopened.stats().compiled == 0)
    Swag.require((expect Gpu.Vulkan.Shader.Reflection.parse(found.words.toSlice())).workgroupSize[0] == 64)
}

// An explicitly approved compiler may serve a baked or shared hit. The shipping manifest
// limits the default policy even when a writable local tier lists an older compiler.
#test
{
    let directory = emptyTestDirectory("shader-compiler-approval")
    defer catch Directory.delete(directory, recurse: true)
    let first = Path.combine(directory, "first")
    let oldPacks = Path.combine(first, "shaders")
    let source = Gpu.ShaderTextSource{text: NarrowStage, stage: .Compute, fileName: "approved-fill"}
    var old = VersionedStageCompiler{version: "compiler-a", output: NarrowStage}
    var current = VersionedStageCompiler{version: "compiler-b", output: WideStage}
    let allowOld: [1] string = ["compiler-a"]
    let allowCurrent: [1] string = ["compiler-b"]
    scope
    {
        var producer: ShaderCache
        producer.open({cook: {tiers: [{path: oldPacks}]}}, ref old)
        discard expect producer.load(source)
    }

    let releaseTier = Path.combine(directory, "release")
    expect Directory.create(releaseTier)
    writeShaderFile(releaseTier, ShaderToolchainFileName, "compiler-b\n")
    scope
    {
        let offline = expect Prism.openCpuDevice({cacheDirectory: first, bakedShaders: releaseTier, compileShaders: false})
        defer closeCpuTestDevice(offline)
        let cache = shadersOf(offline)
        Swag.require(cache.toolchain() == "compiler-b" and cache.find(source).origin == .Missing)
    }

    scope
    {
        let offline = expect Prism.openCpuDevice({cacheDirectory: first, bakedShaders: releaseTier, compileShaders: false,
                                                 compatibleShaderToolchains: allowOld})
        defer closeCpuTestDevice(offline)
        let cache = shadersOf(offline)
        let words = expect cache.load(source)
        Swag.require(cache.toolchain() == "compiler-a" and cache.stats().compiled == 0)
        Swag.require((expect Gpu.Vulkan.Shader.Reflection.parse(words.toSlice())).workgroupSize[0] == 32)
    }

    for shared in [false, true]
    {
        let currentPacks = Path.combine(directory, shared ? "from-share" : "from-bake")
        let tiers: [2] Cook.Tier = [{path: currentPacks}, {path: oldPacks, access: .Read, shared: shared}]
        scope
        {
            var compatible: ShaderCache
            compatible.open({cook: {tiers: tiers, sharedTimeout: PatientTimeout}, compatibleToolchains: allowOld}, ref current)
            let found = compatible.cook(source)
            Swag.require(found.origin == .Found and compatible.stats().compiled == 0, found.error)
            Swag.require((expect Gpu.Vulkan.Shader.Reflection.parse(found.words.toSlice())).workgroupSize[0] == 32)
        }

        scope
        {
            var restricted: ShaderCache
            restricted.open({cook: {tiers: tiers, sharedTimeout: PatientTimeout}, compile: false, compatibleToolchains: allowCurrent})
            Swag.require(restricted.find(source).origin == .Missing and restricted.stats().cook.sharedHits == 0)
        }

        var development: ShaderCache
        development.open({cook: {tiers: tiers, sharedTimeout: PatientTimeout}}, ref current)
        let words = expect development.load(source)
        Swag.require(development.stats().compiled == 1)
        Swag.require((expect Gpu.Vulkan.Shader.Reflection.parse(words.toSlice())).workgroupSize[0] == 64)
    }
}

struct ConcurrentStageCompiler
{
    calls:   *Swag.AtomicValue!{u32}
    resume:  *Sync.Event
    failure: maybe *const Swag.AtomicFlag = null
}

impl IStageCompiler for ConcurrentStageCompiler
{
    mtd const impl identity()->String => "counting-concurrent"

    mtd const impl compile(text: string)->Array!{u32} fail
    {
        discard .calls.add(1)
        .resume.wait()
        if .failure?.isRaised() orelse false
        {
            fail Gpu.ShaderCompilationError{"an interrupted shader compile"}
        }

        return try compileStage(text)
    }
}

struct CookRequest
{
    cache: *ShaderCache
    name:  string
    text:  string = NarrowStage
    words: Array!{u32}
}

func cookFromThread(thread: *const Threading.Thread)
{
    let request = expect cast(*CookRequest, thread.userParam)
    var stage   = request.cache.cook({text: request.text, stage: .Compute, fileName: request.name})
    request.words = #move stage.words
}

func checkConcurrentCook(separate: bool, distinctDirectory = false)
{
    let directory = emptyTestDirectory("concurrent-cook")
    defer discard catch Directory.delete(directory, recurse: true)
    let tiers: [1] Cook.Tier = [{path: directory}]
    var calls: Swag.AtomicValue!{u32}
    var resume: Sync.Event
    resume.init(manual: true)
    var compiler = ConcurrentStageCompiler{calls: ref calls, resume: ref resume}
    var first, other: ShaderCache
    first.open({cook: {tiers: tiers}}, ref compiler)
    if separate
    {
        let otherDirectory = distinctDirectory ? Path.combine(directory, "other") : directory
        let otherTiers: [1] Cook.Tier = [{path: otherDirectory}]
        other.open({cook: {tiers: otherTiers}}, ref compiler)
    }

    var requestA = CookRequest{cache: ref first, name: "compute"}
    var requestB = CookRequest{cache: separate ? ref other : ref first, name: "fallback-compute"}
    var workerA, workerB: Threading.Thread
    expect workerA.init(ref cookFromThread, ref requestA)
    expect workerB.init(ref cookFromThread, ref requestB)
    defer resume.signal()
    expect workerA.start()
    Threading.waitUntil("the first stage reaches the compiler", func|ref calls|()->bool => calls.load() >= 1)
    Swag.require(first.find({text: NarrowStage, stage: .Compute}).origin == .Missing)
    expect workerB.start()
    if distinctDirectory
    {
        Threading.waitUntil("the second store independently starts the same stage", func|ref calls|()->bool => calls.load() >= 2)
    }
    else if separate
    {
        Threading.waitUntil("the second cache registers the stage", func|ref other|()->bool
        {
            Sync.scopedLock(ref other.assetsLock)
            return other.assets.count == 1
        })
    }
    else
    {
        Threading.waitUntil("both requests registered the same stage", func|ref first|()->bool
        {
            Sync.scopedLock(ref first.assetsLock)
            return first.assets.count >= 2
        })
    }

    resume.signal()
    workerA.wait()
    workerB.wait()
    Swag.require(requestA.words.count > 5 and requestB.words.count == requestA.words.count)
    for word, index in requestA.words
    {
        Swag.require(requestB.words[index] == word)
    }
    Swag.require(calls.load() == (distinctDirectory ? 2 : 1))
}

// Both callers can complete from one cook in a common tier. A different tier can cook
// the same stage concurrently, and a lookup can report a pending cook as a miss.
#test
{
    checkConcurrentCook(false)
    checkConcurrentCook(true)
    checkConcurrentCook(true, distinctDirectory: true)
}

// The next request can retry the same stage after a compiler failure.
#test
{
    let directory = emptyTestDirectory("retry-shader-cook")
    defer discard catch Directory.delete(directory, recurse: true)
    let tiers: [1] Cook.Tier = [{path: directory}]
    var calls: Swag.AtomicValue!{u32}
    var resume: Sync.Event
    resume.init(manual: true, initState: true)
    var failure: Swag.AtomicFlag
    failure.raise()
    var compiler = ConcurrentStageCompiler{calls: ref calls, resume: ref resume, failure: ref failure}
    var cache: ShaderCache
    cache.open({cook: {tiers: tiers}}, ref compiler)
    let source = Gpu.Vulkan.Shader.Source{text: NarrowStage, stage: .Compute}
    let interrupted = cache.cook(source)
    Swag.require(interrupted.origin == .Missing and interrupted.error.contains("an interrupted shader compile"))

    failure.reset()
    Swag.require(cache.cook(source).origin == .Cooked)
    Swag.require(cache.cook(source).origin == .Found)
    Swag.require(calls.load() == 2)
}

// The workspace estimate admits two distinct stages within one cache budget,
// and a budget smaller than one estimate still admits one device prerequisite.
#test
{
    const Budget = 192 * 1024 * 1024_u64
    const SmallBudget = 1024 * 1024_u64
    let directory = emptyTestDirectory("shader-cook-admission")
    let small     = emptyTestDirectory("shader-cook-small-budget")
    defer discard catch Directory.delete(directory, recurse: true)
    defer discard catch Directory.delete(small, recurse: true)
    let tiers: [1] Cook.Tier = [{path: directory}]
    let smallTiers: [1] Cook.Tier = [{path: small}]
    var calls: Swag.AtomicValue!{u32}
    var resume: Sync.Event
    resume.init(manual: true)
    var compiler = ConcurrentStageCompiler{calls: ref calls, resume: ref resume}
    var cache, smallCache: ShaderCache
    cache.open({cook: {tiers: tiers, cookMemoryBudget: Budget}}, ref compiler)
    var first  = CookRequest{cache: ref cache, name: "compute"}
    var second = CookRequest{cache: ref cache, name: "compute", text: WideStage}
    var workerA, workerB: Threading.Thread
    expect workerA.init(ref cookFromThread, ref first)
    expect workerB.init(ref cookFromThread, ref second)
    defer resume.signal()
    expect workerA.start()
    expect workerB.start()
    Threading.waitUntil("both distinct shaders are admitted", func|ref calls|()->bool => calls.load() == 2)
    let admitted = cache.stats().cook.cookMemoryReserved
    Swag.require(admitted > 0 and admitted < Budget)
    resume.signal()
    workerA.wait()
    workerB.wait()
    Swag.require(first.words.count > 5 and second.words.count > 5)
    Swag.require(cache.stats().cook.cookMemoryReserved == 0)

    smallCache.open({cook: {tiers: smallTiers, cookMemoryBudget: SmallBudget}}, ref compiler)
    Swag.require(smallCache.cook({text: NarrowStage, stage: .Compute}).origin == .Cooked)
    Swag.require(smallCache.stats().cook.cookMemoryPeak == SmallBudget)
}
