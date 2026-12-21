#global public

using Core, Vulkan, Vulkan.Shader

// The cooker of compiled shaders: one SPIR-V module per pack, resource `spirv`.
const ShaderCooker = Cook.Cooker{name: "shader", version: 2}

// The cooker of include files: the text of one file with its own includes expanded, resource
// `text`.
const ShaderIncludeCooker = Cook.Cooker{name: "shader-include", version: 1}

// Name of the file, in a local tier, that lists the compilers whose shaders the tier holds, one
// identity per line.
const ShaderToolchainFileName = "shader-toolchains.txt"

// Settings of a [[Prism.ShaderCache]].
struct ShaderCacheOptions
{
    public
    {
        cook:     Cook.CacheOptions          // Tiers of the cooked shaders: a local one, a baked set read-only, a shared one.
        compile:  bool = true                // Whether to cook what no tier holds. Discovers shaderc when no compiler is supplied.
        compiler: maybe Shader.ICompiler     // Application compiler used when `compile` is true. It must outlive the cache.
        includeDirectories: [..] const string = []     // Directories `#include "name"` searches after the directory of the including file.
    }
}

// Where [[Prism.ShaderCache.find]] or [[Prism.ShaderCache.load]] got a shader.
enum ShaderOrigin
{
    Missing     // No tier holds it and it was not cooked.
    Found       // A tier held it.
    Cooked      // It was compiled by this call.
}

// The SPIR-V of a shader and where it came from.
struct CookedShader
{
    public
    {
        origin: ShaderOrigin
        words:  Array!{u32}     // The SPIR-V words; empty when missing.
        error:  String          // Why it is missing or could not be cooked.
    }
}

// Counters of a [[Prism.ShaderCache]].
struct ShaderCacheStats
{
    public
    {
        compiled: u64     // Shaders compiled.
        includes: u64     // Include files cooked.
        found:    u64     // Lookups a tier answered.
        missing:  u64     // Lookups that found nothing and cooked nothing.
        cook:     Cook.CacheStats     // Counters of the tiers.
    }
}

/*
Cooks GLSL into SPIR-V through a [[Prism.Cook.Cache]]: a compiled shader is an asset like any
other, found by the content it is made from in any tier, and compiled only when no tier holds it.

The key of a shader hashes its text with line endings normalized, its stage, entry point,
dialect, [[Prism.Vulkan.Shader.Source]] `compileOptions`, sorted definitions, device features, target
([[Prism.Vulkan.Shader.TargetEnvironment]]), include directories and compiler identity
([[Prism.Vulkan.Shader.ICompiler.compilerIdentity]]), along with the key of every included file. Included files are
discovered dependencies of a [[Prism.Cook.Graph]]: each file is an asset of its own, keyed by its
content and includes, and a manifest beside the shader lists them. A later lookup finds the shader
without reading its text again, and a changed include cooks again exactly the shaders above it
([[Prism.Cook.ReverseIndex]]).

A cache without a compiler (`compile` off, or shaderc not installed) still finds what any tier
holds. Its keys then name the compilers listed by the local tiers in
[[Prism.ShaderToolchainFileName]]: a baked set shipped read-only with a program lists the compiler
that cooked it, so a program that ships no compiler finds the shaders its build cooked. A cache
with a compiler looks the shaders of its own compiler up first, then those of the listed ones,
and cooks with its own.

[[Prism.ShaderCache.find]] only looks up, on the calling thread, and never compiles: a frame uses it
and draws with a fallback while [[Prism.ShaderCache.load]] cooks on another thread. The cache is
opened in place, must not move once open, and is safe to use from several threads; compilations
on different threads run in parallel, each with a shaderc compiler of its own.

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
    compiler:        Shader.Compiler
    provider:        maybe Shader.ICompiler
    observerLock:    Swag.Mutex     // Guards the compile observer.
    hasCompiler:     bool
    toolchains:      Array!{String}     // Identities keys may name: the compiler's first, then those the local tiers list.
    directories:     Array!{String}
    assetsLock:      Swag.Mutex
    assets:          Array!{*ShaderAsset}     // Registered by lookups in flight, a few at a time.
    shaderCooker:    ShaderAssetCooker
    includeCooker:   IncludeAssetCooker
    countersLock:    Swag.Mutex
    counters:        ShaderCacheStats
    loadFailure:     String     // Why no compiler is available, when `compile` asked for one.
    compileObserver: maybe func||()
    profileCapture:  maybe *ProfileSnapshot
    viewActivity:    maybe *ViewActivityLog     // Set once before the view starts preparing pipelines.
}

// A shader registered for the graphs that cook or look it up.
#[Swag.NoDoc]
struct ShaderAsset
{
    text:           String
    stage:          Stage
    entryPoint:     String
    fileName:       String
    dialect:        Dialect
    compileOptions: CompileOptions
    names:          Array!{String}
    values:         Array!{String}
    parameters:     Array!{u8}     // The recipe parameters, which hold everything the key hashes.
    name:           String         // Name of the asset.
    users:          u32            // Lookups holding it.
}

#[Swag.NoDoc]
struct ShaderAssetCooker
{
    cache: maybe *ShaderCache
}

#[Swag.NoDoc]
struct IncludeAssetCooker
{
    cache: maybe *ShaderCache
}

impl ShaderCache
{
    // Prefix of the names of include assets, before the path of the file.
    const IncludePrefix = "include:"

    // Opens the tiers of `options`, selects the supplied or discovered compiler when `compile`
    // is enabled, and reads the compiler identities from the local tiers.
    //
    // A missing compiler is not an error: [[Prism.ShaderCache.compilerError]] tells why, and only the
    // tiers answer.
    mtd open(options: ShaderCacheOptions)
    {
        .store.open(options.cook)
        .shaderCooker  = {me}
        .includeCooker = {me}
        for directory in options.includeDirectories
        {
            .directories.add(directory)
        }

        if options.compile
        {
            .provider = options.compiler
            if not .provider
            {
                catch
                {
                    .compiler = try Shader.Compiler.load()
                    .provider = ref .compiler
                }
                    as error
                {
                    .loadFailure = Errors.message(error)
                }
            }

            if let provider = .provider
            {
                .hasCompiler = true
                .toolchains.add(provider.compilerIdentity())
            }
        }

        for tier in options.cook.tiers where not tier.shared
        {
            .readToolchains(tier.path)
            if .hasCompiler and tier.access != .Read
            {
                .recordToolchain(tier.path)
            }
        }
    }

    // Returns why no compiler is available, when the options asked for one; empty otherwise.
    mtd const compilerError()->string => .loadFailure

    // Returns whether a compiler is loaded: what no tier holds can be cooked.
    mtd const canCompile()->bool => .hasCompiler

    // Sets an optional observer called immediately before a cache miss reaches the compiler.
    //
    // It runs on the compiling thread, one call at a time while the observer lock is held, and
    // compilations on several threads call it from each. The observer must not call back into
    // this cache. Clear it with `null`.
    mtd setCompileObserver(observer: maybe func||())
    {
        .observerLock.lock()
        defer .observerLock.unlock()
        .compileObserver = observer
    }

    // Returns the identity of the compiler shaders are cooked with, or the first one the local
    // tiers list; empty when there is neither.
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
    // compiler the keys may name, and a stamp of each included file.
    mtd find(source: Source)->CookedShader
    {
        var result: #returntype
        for index in .toolchains.count
        {
            result = .run(source, index, false)
            if result.origin != .Missing
            {
                break
            }
        }

        if result.origin == .Missing and .toolchains.isEmpty()
        {
            result.error = "no compiler is loaded and no tier lists the compiler of its shaders"
        }

        .count(result.origin == .Missing ? ref .counters.missing : ref .counters.found)
        return result
    }

    // Returns the SPIR-V of `source`: found in a tier, else compiled with the compiler of the
    // cache and published to its writable tiers; missing, with the reason, when no tier holds it
    // and there is no compiler, or when it does not compile.
    mtd cook(source: Source)->CookedShader
    {
        var result = .find(source)
        if result.origin != .Missing
        {
            return result
        }

        if not .hasCompiler
        {
            result.error = Format.toString("the shader '%' is cooked in no tier and no compiler is available", source.fileName)
            return result
        }

        return .run(source, 0, true)
    }

    // Returns the SPIR-V of `source`, as [[Prism.ShaderCache.cook]] does.
    //
    // Fails with the compiler's diagnostics when the source does not compile, and when no tier
    // holds the shader and no compiler is loaded.
    mtd load(source: Source)->Array!{u32} fail
    {
        var result = .cook(source)
        if result.origin == .Missing
        {
            if not .hasCompiler
            {
                fail Errors.FileNotFoundError{Errors.mkString(result.error)}
            }

            fail CompileError{Errors.mkString(result.error)}
        }

        return #move result.words
    }
}

internal impl ShaderCache
{
    // Looks `source` up, or cooks it, under the compiler `toolchain` of the list.
    mtd run(source: Source, toolchain: u64, cook: bool)->CookedShader
    {
        var result: #returntype
        let name = .register(source, toolchain)
        defer .unregister(name)

        var graph = Cook.Graph.create(ref .store, me, {cook: cook, concurrent: false})
        graph.add(name)
        graph.run()
        let asset = graph.result(name)
        if asset.state != .Done
        {
            result.error = asset.error
            return result
        }

        var error: Swag.Error
        result.words = catch readWords(asset.path) into error orelse Array!{u32}{}
        if result.words.isEmpty()
        {
            // A result read back damaged is removed and missing.
            .store.remove(ShaderCooker, asset.key)
            result.error = Format.toString("the cooked shader is damaged (%)", error.value() ? Errors.message(error.value()) : "no SPIR-V")
            return result
        }

        result.origin = asset.cooked ? .Cooked : .Found
        return result
    }

    // Registers `source` keyed under compiler `toolchain` and returns the name of its asset.
    mtd register(source: Source, toolchain: u64)->String
    {
        var asset: ShaderAsset
        asset.text = source.text
        asset.text.replace("\r\n", "\n")
        asset.stage          = source.stage
        asset.entryPoint     = source.entryPoint
        asset.fileName       = source.fileName
        asset.dialect        = source.dialect
        asset.compileOptions = source.compileOptions

        var sorted: Array!{Define}
        sorted.add(source.defines)
        sorted.sort(func(a, b: Define)->s32 => Utf8.compare(a.name, b.name, .Latin1))
        for define in sorted
        {
            asset.names.add(define.name)
            asset.values.add(define.value)
        }

        var recipe = Cook.Recipe.create(ShaderCooker)
        recipe.addParameter("toolchain", .toolchains[toolchain])
        recipe.addParameter("target", TargetEnvironment)
        recipe.addParameter("stage", source.stage.name())
        recipe.addParameter("entry", source.entryPoint)
        recipe.addNumber("dialect", cast(u64, source.dialect))
        recipe.addNumber("optimization", cast(u64, source.compileOptions.optimization))
        recipe.addNumber("debug info", source.compileOptions.debugInfo ? 1 : 0)
        recipe.addNumber("auto bind uniforms", source.compileOptions.autoBindUniforms ? 1 : 0)
        recipe.addNumber("auto map locations", source.compileOptions.autoMapLocations ? 1 : 0)
        for name, index in asset.names
        {
            recipe.addParameter("define", deref name)
            recipe.addParameter("value", asset.values[index])
        }

        recipe.addParameter("features", source.features)
        for directory in .directories
        {
            recipe.addParameter("include directory", deref directory)
        }

        recipe.addParameter("text", asset.text)
        asset.parameters = #move recipe.parameters

        var builder = Cook.KeyBuilder.create(ShaderCooker)
        builder.add("parameters", asset.parameters.toSlice())
        let result = Format.toString("shader:%:%", source.fileName, builder.finish().toString())

        .assetsLock.lock()
        defer .assetsLock.unlock()
        if let found = .findAsset(result)
        {
            found.users += 1
            return result
        }

        let owned = Memory.new!{ShaderAsset}()
        deref owned = #move asset
        owned.name  = result
        owned.users = 1
        .assets.add(owned)
        return result
    }

    // Releases a lookup's hold on asset `name`.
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
    mtd compile(source: Source)->Array!{u32} fail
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

        // Observe actual cache misses, including work on the background cook threads.
        reportViewCook(.viewActivity, .Shaders, .Started)
        defer #fail reportViewCook(.viewActivity, .Shaders, .Failed)
        defer #nofail reportViewCook(.viewActivity, .Shaders, .Finished)
        let shader = .profileCapture?.beginWork("Compile GLSL to SPIR-V", pipeline: true) orelse ProfileWork{}
        defer shader.finish(asset: source.fileName)
        return try (unwrap .provider).compileShader(source)
    }

    // Adds one to a counter.
    mtd count(counter: *u64)
    {
        .countersLock.lock()
        defer .countersLock.unlock()
        deref counter += 1
    }

    // Adds the compilers the local tier `directory` lists.
    mtd readToolchains(directory: string)
    {
        let path = Path.combine(directory, ShaderToolchainFileName)
        if not File.exists(path)
        {
            return
        }

        let text = catch File.readAllText(path) orelse String{}
        for line in Tokenize.splitLines(text)
        {
            let identity = Latin1.trim(line)
            var known    = false
            for existing in .toolchains where deref existing == identity
            {
                known = true
            }

            if identity.count and not known
            {
                .toolchains.add(identity)
            }
        }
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

    // Returns the text of `text` with each `#include "name"` line replaced by the expanded text of
    // the file it names, found in `directory`, then in the include directories, and depended on as
    // an asset of `context`.
    mtd expandIncludes(context: *Cook.CookContext, text: string, directory: string)->String fail
    {
        var result: String
        for line in Tokenize.splitLines(text)
        {
            let name = includedName(line)
            if not name.count
            {
                result += line
                result += "\n"
                continue
            }

            let path = try .resolveInclude(name, directory)
            var asset: String = IncludePrefix
            asset += path
            let cooked = try context.dependency(asset)
            let bytes  = try readResource(cooked, ShaderIncludeCooker, "text")
            result += cast(string, bytes.toSlice())
        }

        return result
    }

    // Returns the path of the file `#include "name"` names, from `directory`, then the include
    // directories.
    mtd resolveInclude(name: string, directory: string)->String fail
    {
        if directory.count
        {
            let local = Path.combine(directory, name)
            if File.exists(local)
            {
                return local
            }
        }

        for root in .directories
        {
            let path = Path.combine(deref root, name)
            if File.exists(path)
            {
                return path
            }
        }

        fail Errors.FileNotFoundError{Errors.mkString(Format.toString("the included file '%' is in no include directory", name))}
    }

    // Returns the name of `#include "name"` when `line` is one, else an empty string.
    func includedName(line: string)->string
    {
        var rest = Latin1.trim(line)
        if not Utf8.startsWith(rest, "#")
        {
            return ""
        }

        rest = Latin1.trim(rest[1 to])
        if not Utf8.startsWith(rest, "include")
        {
            return ""
        }

        rest = Latin1.trim(rest[7 to])
        if rest.count < 2 or rest[0] != '"' or rest[rest.count - 1] != '"'
        {
            return ""
        }

        return rest[1 until rest.count - 1]
    }

    // Returns the SPIR-V words of the shader pack `path`.
    func readWords(path: string)->Array!{u32} fail
    {
        let bytes = try readResource(path, ShaderCooker, "spirv")
        return try wordsFromBytes(bytes.toSlice())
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
        if Utf8.startsWith(name, IncludePrefix)
        {
            recipe.addInput(name[IncludePrefix.count to])
            for directory in .directories
            {
                recipe.addParameter("include directory", deref directory)
            }

            return ref .includeCooker
        }

        let asset = try .assetOf(name)
        recipe.parameters = asset.parameters
        return ref .shaderCooker
    }
}

impl Cook.ICooker for ShaderAssetCooker
{
    mtd impl identity()->Cook.Cooker => ShaderCooker
    mtd impl isAvailable()->bool     => .cache?.hasCompiler orelse false

    mtd impl cook(context: *Cook.CookContext) fail
    {
        let cache = unwrap .cache
        let asset = try cache.assetOf(context.asset)
        let text  = try cache.expandIncludes(context, asset.text, "")

        var defines: Array!{Define}
        for name, index in asset.names
        {
            defines.add(Define{deref name, asset.values[index]})
        }

        let source = Source{text: text, stage: asset.stage, entryPoint: asset.entryPoint,
                            fileName: asset.fileName, defines: defines.toSlice(),
                            dialect: asset.dialect, compileOptions: asset.compileOptions}
        let words = try cache.compile(source)
        let bytes = Swag.makeSlice(cast([*] const u8, cast([*] const void, words.storage())), words.count * #sizeof(u32))
        let parts: [1] [..] const u8 = [bytes]
        context.pack.add(1, "spirv", parts)
        cache.count(ref cache.counters.compiled)
    }
}

impl Cook.ICooker for IncludeAssetCooker
{
    mtd impl identity()->Cook.Cooker => ShaderIncludeCooker
    mtd impl isAvailable()->bool     => true

    mtd impl cook(context: *Cook.CookContext) fail
    {
        let cache        = unwrap .cache
        let bytes        = try context.read(0)
        var text: String = cast(string, bytes.toSlice())
        text.replace("\r\n", "\n")
        let path     = context.recipe().inputs[0].path
        let expanded = try cache.expandIncludes(context, text, Path.directoryName(path) orelse "")
        let parts: [1] [..] const u8 = [expanded.toSlice()]
        context.pack.add(1, "text", parts)
        cache.count(ref cache.counters.includes)
    }
}
