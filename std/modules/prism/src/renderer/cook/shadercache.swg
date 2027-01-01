#global public

using Core

// The cooker of compiled shaders: one SPIR-V module per pack, resource `spirv`.
const ShaderCooker = Cook.Cooker{name: "shader", version: 3}

// Name of the file, in a local tier, that lists the compilers whose shaders the tier holds, one
// identity per line.
const ShaderToolchainFileName = "shader-toolchains.txt"

// Settings of a [[Prism.ShaderCache]].
struct ShaderCacheOptions
{
    public
    {
        cook:    Cook.CacheOptions     // Tiers of the cooked shaders: a local one, a baked set read-only, a shared one.
        compile: bool = true           // Whether to cook what no tier holds.

        // Additional compiler identities eligible for lookup, in order, after the active compiler.
        // A compilerless cache uses these identities alone when the list is nonempty. An empty
        // list selects its read-only tier manifests, or its local writable manifests when none
        // of the read-only tiers lists an identity. The cache keeps its own copies of the names.
        compatibleToolchains: [..] const string = []
    }
}

// Counters of a [[Prism.ShaderCache]].
struct ShaderCacheStats
{
    public
    {
        compiled: u64     // Shaders compiled.
        compiling: u32     // Shaders compiling now.
        found:    u64     // Lookups a tier answered.
        missing:  u64     // Lookups that found nothing and cooked nothing.
        cook:     Cook.CacheStats     // Counters of the tiers.
    }
}

/*
Cooks shaders in Swag into SPIR-V through a [[Prism.Cook.Cache]]: a compiled shader is an asset like
any other, found by the content it is made from in any tier, and compiled only when no tier holds it.

The key of a shader hashes its text with line endings normalized, its stage and the identity of the
compiler, whose number changes with the code that it generates ([[Prism.ShaderCache.toolchain]]).
The source file name labels compiler diagnostics.

A cache that compiles looks up and cooks its own compiler's shaders. Supply
[[Prism.ShaderCacheOptions.compatibleToolchains]] to allow a lookup under other identities.
A compilerless cache uses that list when supplied, or reads [[Prism.ShaderToolchainFileName]]
from its read-only tiers. A locally baked cache can also discover its writable tier's identities
when no read-only tier lists a compiler. Eligible keys can be found in any readable tier.

[[Prism.ShaderCache.find]] only looks up, on the calling thread, and never compiles: a frame uses it
and draws with a fallback while [[Prism.ShaderCache.load]] cooks on another thread. The cache is
opened in place, must not move once open, and is safe to use from several threads.
Concurrent cooks of a stage that share a local writable shader tier wait for the same result.

```swag
let tiers: [1] Cook.Tier = [{path: "cache/shaders"}]
var cache: Prism.ShaderCache
cache.open({cook: {tiers: tiers}})
let words = try cache.load({text: computeText, stage: .Compute})
```
*/
#[Swag.NoCopy]
struct ShaderCache
{
    store:           Cook.Cache
    observerLock:    Swag.Mutex               // Guards the compile and pack observers.
    compiler:        maybe IStageCompiler     // Compiles what no tier holds when present.
    toolchains:      Array!{String}           // Eligible compiler identities, in lookup order.
    assetsLock:      Swag.Mutex
    assets:          Array!{*ShaderAsset}     // Registered by cooks in flight, a few at a time.
    shaderCooker:    ShaderAssetCooker
    cookDirectory:   String                 // The first local tier that can publish and reopen a shader pack.
    countersLock:    Swag.Mutex
    counters:        ShaderCacheStats
    compileObserver: maybe func||()
    packObserver:    maybe func||(ShaderTextSource, string)
    profileCapture:  maybe Gpu.IDeviceProfile
    viewActivity:    maybe *ViewActivityLog     // Set once before the view starts preparing pipelines.
}

// A shader registered for its cook graph.
#[Swag.NoDoc]
struct ShaderAsset
{
    text:       String
    stage:      ShaderTextStage
    fileName:   String
    parameters: Array!{u8}     // The recipe parameters, which hold everything the key hashes.
    name:       String         // Name of the asset.
    users:      u32            // Cooks holding it.
}

#[Swag.NoDoc]
struct ShaderAssetCooker
{
    cache: maybe *ShaderCache
}

#[Swag.NoCopy]
private struct ShaderCookLock
{
    key:           Cook.Key
    directory:     String
    cacheIdentity: u64
    users:         u64
    mutex:         Swag.Mutex
}

private var g_ShaderCookLock: Swag.Mutex
private var g_ShaderCooks: Array!{*ShaderCookLock}

// Gives cooks of one stage a mutex until all callers have finished with it.
private func retainShaderCook(key: Cook.Key, directory: string, cacheIdentity: u64)->struct {lock: *ShaderCookLock, joined: bool}
{
    Sync.scopedLock(ref g_ShaderCookLock)
    for lock in g_ShaderCooks where lock.key == key and lock.directory == directory and lock.cacheIdentity == cacheIdentity
    {
        lock.users += 1
        return {lock, true}
    }

    let lock           = Memory.new!{ShaderCookLock}()
    lock.key           = key
    lock.directory     = directory
    lock.cacheIdentity = cacheIdentity
    lock.users         = 1
    g_ShaderCooks.add(lock)
    return {lock, false}
}

private func releaseShaderCook(lock: *ShaderCookLock)
{
    Sync.scopedLock(ref g_ShaderCookLock)
    lock.users -= 1
    if lock.users == 0
    {
        for active, index in g_ShaderCooks where active == lock
        {
            g_ShaderCooks.removeAt(index)
            break
        }

        Memory.delete(lock)
    }
}

impl ShaderCache
{
    internal mtd open(options: ShaderCacheOptions, compiler: maybe IStageCompiler)
        where .compiler keeps compiler
    {
        var cook = options.cook
        cook.devicePrerequisite = true
        .store.open(cook)
        for tier in .store.tiers where not tier.shared and tier.access == .ReadWrite
        {
            .cookDirectory = tier.path
            break
        }

        .shaderCooker = {me}
        .compiler     = options.compile ? compiler : null
        if let compiler = .compiler
        {
            .toolchains.add(compiler.identity())
        }

        for identity in options.compatibleToolchains
        {
            .addToolchain(identity)
        }

        if .compiler
        {
            for tier in options.cook.tiers where not tier.shared and tier.access != .Read
            {
                .recordToolchain(tier.path)
            }
        }
        else if not options.compatibleToolchains.count
        {
            for tier in options.cook.tiers where not tier.shared and tier.access == .Read
            {
                .readToolchains(tier.path)
            }

            if .toolchains.isEmpty()
            {
                for tier in options.cook.tiers where not tier.shared and tier.access == .ReadWrite
                {
                    .readToolchains(tier.path)
                }
            }
        }
    }

    // Returns whether what no tier holds can be cooked.
    mtd const canCompile()->bool => .compiler != null

    // Sets an optional observer called immediately before a cache miss reaches the compiler.
    //
    // It runs on the compiling thread, one call at a time while the observer lock is held, and
    // compilations on several threads call it from each. The observer must not call back into
    // this cache. Clear it with `null`.
    mtd setCompileObserver(observer: maybe func||())
        where .compileObserver keeps observer
    {
        .observerLock.lock()
        defer .observerLock.unlock()
        .compileObserver = observer
    }

    // Sets an observer of stages newly cooked to packs. It receives the selected source and
    // the path of the verified pack, borrowed for the call. A geometry alias reports the source
    // actually cooked.
    //
    // The observer runs on the cooking thread while the observer lock is held. It must not
    // call back into this cache and must remain valid until cleared with `null` or cache release.
    mtd setPackObserver(observer: maybe func||(source: ShaderTextSource, path: string))
        where .packObserver keeps observer
    {
        .observerLock.lock()
        defer .observerLock.unlock()
        .packObserver = observer
    }

    // Returns the identity of the compiler that cooks shaders, or the first eligible lookup identity.
    mtd const toolchain()->string => .toolchains.count ? .toolchains[0].toString() : ""

    // Returns the cook cache under the shaders, for its manifests and its counters.
    mtd cookCache()->*Cook.Cache => ref .store

    // Returns the counters of the cache.
    mtd stats()->ShaderCacheStats
    {
        .countersLock.lock()
        defer .countersLock.unlock()
        var result = .counters
        result.cook = .store.stats()
        return result
    }

    // Returns the SPIR-V of `source` when a tier holds it, without compiling.
    //
    // Runs on the calling thread and runs no other work there: the cost is a few small reads per
    // compiler the keys may name.
    mtd find(source: ShaderTextSource)->CookedShader
    {
        var sharedText: String
        return .findWithGeometryAlias(source, ref sharedText)
    }

    private mtd findWithGeometryAlias(source: ShaderTextSource, sharedText: *String)->CookedShader
    {
        if .toolchains.isEmpty()
        {
            .count(ref .counters.missing)
            return {error: "no shader compiler is available and no tier lists the compiler of its shaders"}
        }

        var result: #returntype
        var text    = String.from(source.text)
        text.replace("\r\n", "\n")
        deref sharedText = sharedVirtualGeometry(text, source.stage)

        for ref toolchain in .toolchains
        {
            let found = .findForToolchain(text, sharedText.toString(), source, toolchain.toString())
            if found.origin == .Found or not found.error.isEmpty()
            {
                result = #move found
            }

            if result.origin == .Found
            {
                break
            }
        }

        if result.origin == .Missing and result.error.isEmpty()
        {
            result.error = Format.toString("no shader tier holds '%'", source.fileName)
        }

        .count(result.origin == .Missing ? ref .counters.missing : ref .counters.found)
        return result
    }

    private mtd findForToolchain(text, sharedText: string, source: ShaderTextSource, toolchain: string)->CookedShader
    {
        // Reuse a local ordinary stage first. Older packs can still hold the virtual key.
        if sharedText.count
        {
            let local = .findPack(sharedText, source.stage, toolchain, localCacheOnly: true)
            if local.origin == .Found
            {
                return local
            }
        }

        let exact = .findPack(text, source.stage, toolchain, source.localCacheOnly)
        if exact.origin == .Missing and sharedText.count and not source.localCacheOnly
        {
            let shared = .findPack(sharedText, source.stage, toolchain, localCacheOnly: false)
            if shared.origin == .Found
            {
                return shared
            }
        }

        return exact
    }

    private mtd findPack(text: string, stage: ShaderTextStage, toolchain: string, localCacheOnly: bool)->CookedShader
    {
        // The complete stage text forms the recipe regardless of its diagnostic name.
        let recipe = shaderRecipe(text, stage, toolchain)
        let key    = recipe.sourceKey([], [])
        let found  = .store.lookup(ShaderCooker, key, null, localCacheOnly: localCacheOnly)
        return found.isHit() ? .readStagePack(found.path, key, .Found) : CookedShader{}
    }

    // Returns the SPIR-V of `source`: found in a tier, else compiled with the compiler of the
    // cache and published to its writable tiers; missing, with the reason, when no tier holds it
    // and the cache does not compile, or when the source is invalid.
    mtd cook(source: ShaderTextSource)->CookedShader
    {
        var sharedText: String
        var result = .findWithGeometryAlias(source, ref sharedText)
        if result.origin != .Missing
        {
            return result
        }

        if not .compiler
        {
            result.error = Format.toString("the shader '%' needs a compiler or a cooked stage", source.fileName)
            return result
        }

        var selected = source
        if not sharedText.isEmpty()
        {
            selected.text = sharedText.toString()
        }

        return .cookMissing(selected)
    }

    // Returns the SPIR-V of `source`, as [[Prism.ShaderCache.cook]] does.
    //
    // Fails with the compiler's diagnostics when the source does not compile, and when no tier
    // holds the shader and the cache does not compile.
    mtd load(source: ShaderTextSource)->Array!{u32} fail
    {
        var result = .cook(source)
        if result.origin == .Missing
        {
            if not .compiler
            {
                fail Errors.FileNotFoundError{Errors.mkString(result.error)}
            }

            fail Gpu.ShaderCompilationError{Errors.mkString(result.error)}
        }

        return #move result.words
    }

    // Reads the SPIR-V of a cooked stage after verifying the pack and its producer.
    // Fails when the pack is damaged or has no usable SPIR-V resource.
    func readWords(path: string)->Array!{u32} fail
    {
        let bytes = try readResource(path, ShaderCooker, "spirv")
        return try Gpu.decodeShaderWords(bytes.toSlice())
    }
}

internal impl ShaderCache
{
    // Cooks a missing stage under the cache's compiler.
    mtd cookMissing(source: ShaderTextSource)->CookedShader
    {
        let registered = .register(source, 0)
        defer .unregister(registered.name)
        let cacheIdentity = .cookDirectory.isEmpty() ? cast(u64, me) : 0
        let active        = retainShaderCook(registered.key, .cookDirectory, cacheIdentity)
        defer releaseShaderCook(active.lock)
        Sync.scopedLock(ref active.lock.mutex)

        // Another caller may have published while this one was waiting or registering.
        if active.joined or .store.hasLocalCook(ShaderCooker, registered.key)
        {
            let found = .store.lookup(ShaderCooker, registered.key)
            if found.isHit()
            {
                let cooked = .readStagePack(found.path, registered.key, .Found)
                if cooked.origin == .Found
                {
                    return cooked
                }
            }
        }

        var graph = Cook.Graph.create(ref .store, me, {cook: true, concurrent: false})
        graph.add(registered.name)
        graph.run()
        let asset = graph.result(registered.name)
        if asset.state != .Done
        {
            return {error: asset.error}
        }

        let cooked = .readStagePack(asset.path, asset.key, asset.cooked ? .Cooked : .Found)
        if cooked.origin == .Cooked
        {
            .observerLock.lock()
            defer .observerLock.unlock()
            if .packObserver
            {
                .packObserver(source, asset.path)
            }
        }

        return cooked
    }

    mtd readStagePack(path: string, key: Cook.Key, origin: ShaderOrigin)->CookedShader
    {
        var result: #returntype
        var error: Swag.Error
        result.words = catch readWords(path) into error orelse Array!{u32}{}
        if result.words.isEmpty()
        {
            // A result read back damaged is removed and missing.
            .store.remove(ShaderCooker, key)
            result.error = Format.toString("the cooked shader is damaged (%)", error.value() ? Errors.message(error.value()) : "no SPIR-V")
            return result
        }

        result.origin = origin
        return result
    }

    func shaderRecipe(text: string, stage: ShaderTextStage, toolchain: string)->Cook.Recipe
    {
        var recipe = Cook.Recipe.create(ShaderCooker)
        recipe.addParameter("toolchain", toolchain)
        recipe.addParameter("stage", stage.name())
        recipe.addParameter("text", text)
        return recipe
    }

    // Registers `source` under compiler `toolchain` and returns the asset name and content key.
    mtd register(source: ShaderTextSource, toolchain: u64)->struct {name: String, key: Cook.Key}
    {
        var asset: ShaderAsset
        asset.text = source.text
        asset.text.replace("\r\n", "\n")
        asset.stage    = source.stage
        asset.fileName = source.fileName

        var recipe = shaderRecipe(asset.text, asset.stage, .toolchains[toolchain])
        let key    = recipe.sourceKey([], [])
        var result = Format.toString("shader:%:%", source.fileName, key.toString())
        asset.parameters = #move recipe.parameters

        .assetsLock.lock()
        defer .assetsLock.unlock()
        if let found = .findAsset(result)
        {
            found.users += 1
            return {#move result, key}
        }

        let owned = Memory.new!{ShaderAsset}()
        deref owned = #move asset
        owned.name  = result
        owned.users = 1
        .assets.add(owned)
        return {#move result, key}
    }

    // Releases a cook's hold on asset `name`.
    mtd unregister(name: string)
    {
        .assetsLock.lock()
        defer .assetsLock.unlock()
        for index in .assets.count where .assets[index].name == name
        {
            let found = .assets[index]
            found.users -= 1
            if found.users == 0
            {
                Memory.delete(found)
                .assets.removeAt(index)
            }

            return
        }
    }

    // Returns the registered asset `name`, under the lock of the assets.
    mtd findAsset(name: string)->maybe *ShaderAsset
    {
        for index in .assets.count where .assets[index].name == name
        {
            return .assets[index]
        }

        return null
    }

    // Returns the registered asset `name`; the lookup that registered it holds it.
    mtd assetOf(name: string)->*ShaderAsset fail
    {
        .assetsLock.lock()
        defer .assetsLock.unlock()
        if let found = .findAsset(name)
        {
            return found
        }

        fail Errors.InvalidFormatError{"no such shader asset"}
    }

    // Compiles `source`; compilations on different threads run in parallel.
    mtd compile(source: ShaderTextSource)->Array!{u32} fail
        where ends any DebugDraw.Hud.groups
        where ends any ProfileSnapshot.pipelineSpans
        where ends any ProfileSnapshot.streaming
    {
        scope
        {
            .observerLock.lock()
            defer .observerLock.unlock()
            if .compileObserver
            {
                .compileObserver()
            }
        }

        // Observe actual cache misses, including work on the pipeline lanes.
        reportViewCook(.viewActivity, .Shaders, .Started)
        defer #fail reportViewCook(.viewActivity, .Shaders, .Failed)
        defer #nofail reportViewCook(.viewActivity, .Shaders, .Finished)
        let shader = .profileCapture?.begin("Compile shader to SPIR-V", pipeline: true) orelse Gpu.DeviceProfileWork{}
        defer shader.finish(asset: source.fileName)
        return try (unwrap .compiler).compile(source.text)
    }

    // Adds one to a counter.
    mtd noteCompiling(started: bool)
    {
        Sync.scopedLock(ref .countersLock)
        .counters.compiling = started ? .counters.compiling + 1 : .counters.compiling - 1
    }

    mtd count(counter: *u64)
    {
        .countersLock.lock()
        defer .countersLock.unlock()
        deref counter += 1
    }

    // Adds the compilers the local tier `directory` lists.
    mtd readToolchains(directory: string)
        where ends .toolchains
    {
        let path = Path.combine(directory, ShaderToolchainFileName)
        if not File.exists(path)
        {
            return
        }

        let text = catch File.readAllText(path) orelse String{}
        for line in Tokenize.splitLines(text)
        {
            .addToolchain(line)
        }
    }

    private mtd addToolchain(text: string)
        where ends .toolchains
    {
        let identity = Latin1.trim(text)
        if not identity.count
        {
            return
        }

        for ref existing in .toolchains where existing.toString() == identity
        {
            return
        }

        .toolchains.add(identity)
    }

    // Lists the compiler of the cache in the writable local tier `directory`.
    mtd recordToolchain(directory: string)
    {
        let path     = Path.combine(directory, ShaderToolchainFileName)
        var text     = catch File.readAllText(path) orelse String{}
        let identity = .toolchains[0].toString()
        for line in Tokenize.splitLines(text) where Latin1.trim(line) == identity
        {
            return
        }

        text += identity
        text += "\n"
        catch Directory.create(directory, true)
        discard catch File.writeAllText(path, text)
    }

    // Returns resource `name` of the pack `path` written by `cooker`.
    func readResource(path: string, cooker: Cook.Cooker, name: string)->Array!{u8} fail
    {
        let file  = try File.readAllBytes(path)
        let index = try Streaming.Pack.Index.parse(file.toSlice())
        if index.producer != cooker.producer()
        {
            fail Errors.InvalidFormatError{"the pack was not written by this cooker"}
        }

        try index.verify(file.toSlice())
        var memory: Streaming.MemorySource
        memory.add("pack", file.toSlice())
        var source: Streaming.Pack.Source
        source.open(index, "pack", ref memory)
        return try source.readResource(name)
    }
}

impl Cook.IAssetProvider for ShaderCache
{
    mtd impl describe(name: string, recipe: *Cook.Recipe)->Cook.ICooker fail
    {
        let asset = try .assetOf(name)
        recipe.parameters = asset.parameters
        // Allow for compiler state and the intermediate code expanded from the stage text.
        recipe.workingBytes = Cook.addWorkingBytes(64 * 1024 * 1024_u64, asset.text.count, 512)
        return ref .shaderCooker
    }
}

impl Cook.ICooker for ShaderAssetCooker
{
    mtd impl identity()->Cook.Cooker => ShaderCooker
    mtd impl isAvailable()->bool     => .cache?.canCompile() orelse false

    mtd impl cook(context: *Cook.CookContext) fail
    {
        let cache = unwrap .cache
        let asset = try cache.assetOf(context.asset)
        cache.noteCompiling(true)
        defer cache.noteCompiling(false)
        let words = try cache.compile({asset.text, asset.stage, asset.fileName})
        let bytes = Swag.makeSlice(cast([*] const u8, cast([*] const void, words.storage())), words.count * #sizeof(u32))
        let parts: [1] [..] const u8 = [bytes]
        context.pack.add(1, "spirv", parts)
        cache.count(ref cache.counters.compiled)
    }
}

impl Gpu.IShaderStore for ShaderCache
{
    mtd impl findStage(source: ShaderTextSource)->CookedShader        => .find(source)
    mtd impl cookStage(source: ShaderTextSource)->CookedShader        => .cook(source)
    mtd impl compileStage(source: ShaderTextSource)->Array!{u32} fail => try .compile(source)

    mtd const impl specializeCompute(text: string, storageBytes: u64, reloaded: bool)->String
    {
        var result = RayVertexStorage.stageOf(text, storageBytes)
        if reloaded and RayVertexStorage.hasPages(storageBytes)
        {
            result.replace("const HasVertexPages = false", "const HasVertexPages = true")
        }

        return result
    }

    mtd const impl canCookStage()->bool => .canCompile()

    mtd impl counts()->struct {compiled: u64, found: u64, compiling: u32}
    {
        .countersLock.lock()
        defer .countersLock.unlock()
        return {.counters.compiled, .counters.found, .counters.compiling}
    }

    mtd impl release()
    {
        Memory.delete(me)
    }
}
