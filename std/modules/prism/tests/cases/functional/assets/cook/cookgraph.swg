#global private

using Swag, Core

// Kinds of the assets of the test hierarchy: a scene declares its materials; a material is a file
// listing its textures, which it discovers as it cooks; a texture is a file.
enum TestKind
{
    Texture
    Material
    Scene
}

struct TestAsset
{
    kind:     TestKind
    file:     String
    declared: Array!{String}
}

// Cooks one kind of the test assets, counting what it cooked.
struct TestCooker
{
    kind:   TestKind
    assets: maybe *TestAssets
}

// The assets of the test, by name, and the cooks of each.
#[Swag.NoCopy]
struct TestAssets
{
    assets:  HashTable!{String, TestAsset}
    cookers: [3] TestCooker
    mutex:   Mutex
    cooks:   HashTable!{String, u32}
    absent:  bool     // Whether the material cooker is unavailable, as a compiler a shipped program lacks.
    replacement: string = ""    // Test replacement before the cooker reads the source.
    fallbackAfterReadFailure: bool
    inputSize: u64 = Swag.U64.Max
}

impl TestAssets
{
    mtd setup()
    {
        let kinds: [3] TestKind = [.Texture, .Material, .Scene]
        for kind, index in kinds
        {
            .cookers[index] = {kind, me}
        }
    }

    mtd add(name: string, kind: TestKind, file: string, declared: [..] const string = [])
    {
        var asset = TestAsset{kind: kind, file: file}
        for dependency in declared
        {
            asset.declared.add(dependency)
        }

        .assets.add(name, asset)
    }

    mtd cooked(name: string)->u32
    {
        .mutex.lock()
        defer .mutex.unlock()
        return .cooks.getOrDefault(name, 0)
    }

    mtd count(name: string)
    {
        .mutex.lock()
        defer .mutex.unlock()
        .cooks.findOrAdd(name).value += 1
    }
}

impl Cook.IAssetProvider for TestAssets
{
    mtd impl describe(name: string, recipe: *Cook.Recipe)->Cook.ICooker fail
    {
        let found = .assets.tryFind(name)
        if not found
        {
            fail Errors.InvalidFormatError{"no such asset"}
        }

        recipe.addInput(found.value.file, size: .inputSize)
        for dependency in found.value.declared
        {
            recipe.addDependency(deref dependency)
        }

        return ref .cookers[cast(u32, found.value.kind)]
    }
}

impl Cook.ICooker for TestCooker
{
    mtd impl identity()->Cook.Cooker
    {
        switch .kind
        {
        case .Texture:  return {name: "texture", version: 1}
        case .Material: return {name: "material", version: 1}
        default:        return {name: "scene", version: 1}
        }
    }

    mtd impl isAvailable()->bool => .kind != .Material or not (.assets?.absent orelse false)

    mtd impl cook(context: *Cook.CookContext) fail
    {
        if let assets = .assets where assets.replacement.count
        {
            writeCookText(context.recipe().inputs[0].path.toString(), assets.replacement)
        }

        var content: Array!{u8}
        if .assets?.fallbackAfterReadFailure orelse false
        {
            var fallback: Array!{u8}
            fallback.add("fallback")
            content = catch context.read(0) orelse #move fallback
        }
        else
        {
            content = try context.read(0)
        }

        var result: String = cast(string, content.toSlice())
        switch .kind
        {
        case .Texture:
            if result == "broken"
            {
                fail Errors.InvalidFormatError{"the texture is broken"}
            }

        case .Material:

            // The textures are known once the file is read.
            for line in Tokenize.splitLines(cast(string, content.toSlice()))
            {
                let parent = Path.directoryName(context.asset) orelse ""
                let name = parent.count ? Format.toString("%/%", parent, line) : String.from(line)
                let path  = try context.dependency(name)
                let index = try Streaming.Pack.Index.load(path)
                result += Format.toString(" %:%", line, index.resourceSize(0))
            }

        default:
            for dependency in context.recipe().dependencies
            {
                discard try context.dependency(deref dependency)
            }
        }

        let parts: [1] [..] const u8 = [result.toSlice()]
        context.pack.add(1, "data", parts)
        .assets?.count(context.asset)
    }
}

// Writes the files of the hierarchy and describes its assets.
func testHierarchy(assets: *TestAssets, directory: *const CookDirectory)
{
    assets.setup()
    writeCookText(directory.file("texA.txt"), "alpha")
    writeCookText(directory.file("texB.txt"), "beta")
    writeCookText(directory.file("texShared.txt"), "shared")
    writeCookText(directory.file("matA.txt"), "texA\ntexShared")
    writeCookText(directory.file("matB.txt"), "texB\ntexShared")
    writeCookText(directory.file("scene.txt"), "scene")
    assets.add("texA", .Texture, directory.file("texA.txt"))
    assets.add("texB", .Texture, directory.file("texB.txt"))
    assets.add("texShared", .Texture, directory.file("texShared.txt"))
    assets.add("matA", .Material, directory.file("matA.txt"))
    assets.add("matB", .Material, directory.file("matB.txt"))
    let materials: [2] string = ["matA", "matB"]
    assets.add("scene", .Scene, directory.file("scene.txt"), materials)
}

// Cooks `name` in a new graph and returns the graph's counters.
func cookAsset(cache: *Cook.Cache, assets: *TestAssets, name: string, options: Cook.GraphOptions = {})->struct {stats: Cook.GraphStats, result: Cook.AssetResult}
{
    var graph = Cook.Graph.create(cache, assets, options)
    graph.add(name)
    graph.run()
    var result: #returntype
    result.stats  = graph.stats()
    result.result = graph.result(name)
    return result
}

// A three-level hierarchy: the dependencies cook first, a shared child once; a second run finds
// everything, keying the materials from their manifests; a changed leaf cooks exactly its
// ancestors again, which the reverse index tells without cooking.
#test
{
    let directory = CookDirectory.create("cookgraph")
    let cachePath = directory.file("cache")
    let tiers: [1] Cook.Tier = [{path: cachePath}]
    var cache: Cook.Cache
    cache.open({tiers: tiers, racyWindow: 0})
    var assets: TestAssets
    testHierarchy(ref assets, directory)

    let cold = cookAsset(ref cache, ref assets, "scene")
    Swag.require(cold.result.state == .Done and cold.result.cooked)
    Swag.require(cold.stats.assets == 6 and
                 cold.stats.cooked == 6 and
                 cold.stats.found == 0 and
                 cold.stats.restarts >= 2)
    for name in ["texA", "texB", "texShared", "matA", "matB", "scene"]
    {
        Swag.require(assets.cooked(name) == 1)
    }

    let content = expect File.readAllBytes(cold.result.path)
    let index   = expect Streaming.Pack.Index.parse(content.toSlice())
    Swag.require(index.key == cold.result.key.value64())

    // Warm: found, the materials keyed from their manifests without cooking.
    let warm = cookAsset(ref cache, ref assets, "scene")
    Swag.require(warm.result.state == .Done and not warm.result.cooked and warm.result.key == cold.result.key)
    Swag.require(warm.stats.assets == 6 and warm.stats.found == 6 and warm.stats.cooked == 0)
    Swag.require(assets.cooked("matA") == 1 and assets.cooked("scene") == 1)

    // What a change of texA affects, from the manifests alone.
    let reverse  = Cook.ReverseIndex.build(cache.manifests().toSlice())
    let affected = reverse.affectedBy(directory.file("texA.txt"))
    Swag.require(affected.count == 3)
    for name in affected
    {
        Swag.require(deref name == "texA" or deref name == "matA" or deref name == "scene")
    }

    let above = reverse.ancestorsOf("texShared")
    Swag.require(above.count == 3)

    // texA changes: texA, matA and the scene cook again, nothing else.
    writeCookText(directory.file("texA.txt"), "alpha, changed")
    let changed = cookAsset(ref cache, ref assets, "scene")
    Swag.require(changed.result.state == .Done and changed.result.key != cold.result.key)
    Swag.require(changed.stats.cooked == 3 and changed.stats.found == 3)
    Swag.require(assets.cooked("texA") == 2 and assets.cooked("matA") == 2 and assets.cooked("scene") == 2)
    Swag.require(assets.cooked("texB") == 1 and assets.cooked("matB") == 1 and assets.cooked("texShared") == 1)
}

// A cycle, declared or discovered, fails with the cycle in its error; a failing child fails its
// parents with the chain down to it; an unknown asset fails.
#test
{
    let directory = CookDirectory.create("cookgraphfail")
    let cachePath = directory.file("cache")
    let tiers: [1] Cook.Tier = [{path: cachePath}]
    var cache: Cook.Cache
    cache.open({tiers: tiers, racyWindow: 0})
    var assets: TestAssets
    testHierarchy(ref assets, directory)

    writeCookText(directory.file("cycle.txt"), "cycle")
    let cycleB: [1] string = ["cycB"]
    let cycleA: [1] string = ["cycA"]
    assets.add("cycA", .Scene, directory.file("cycle.txt"), cycleB)
    assets.add("cycB", .Scene, directory.file("cycle.txt"), cycleA)
    let cycle = cookAsset(ref cache, ref assets, "cycA")
    Swag.require(cycle.result.state == .Failed)
    Swag.require(Utf8.contains(cycle.result.error, "a cycle of dependencies: cycA -> cycB -> cycA"))

    writeCookText(directory.file("self.txt"), "matSelf")
    assets.add("matSelf", .Material, directory.file("self.txt"))
    let selfCycle = cookAsset(ref cache, ref assets, "matSelf")
    Swag.require(selfCycle.result.state == .Failed and Utf8.contains(selfCycle.result.error, "a cycle of dependencies: matSelf"))

    writeCookText(directory.file("broken.txt"), "broken")
    writeCookText(directory.file("matBad.txt"), "texA\ntexBad")
    assets.add("texBad", .Texture, directory.file("broken.txt"))
    assets.add("matBad", .Material, directory.file("matBad.txt"))
    let bad: [1] string = ["matBad"]
    assets.add("sceneBad", .Scene, directory.file("scene.txt"), bad)
    let failed = cookAsset(ref cache, ref assets, "sceneBad")
    Swag.require(failed.result.state == .Failed)
    Swag.require(failed.result.error == "sceneBad -> matBad -> texBad: the texture is broken")
    Swag.require(failed.stats.failed == 3 and assets.cooked("texA") == 1)

    let unknown = cookAsset(ref cache, ref assets, "nothing")
    Swag.require(unknown.result.state == .Failed and unknown.result.error == "nothing: no such asset")
}

// Availability is not failure: with the material cooker absent, what no tier holds is missing up
// the chain and nothing is cooked above it, while every result some tier holds is still found.
// A graph that only looks up finds or misses without cooking; one that runs on its caller's
// thread settles like one on the workers.
#test
{
    let directory = CookDirectory.create("cookgraphmissing")
    let cachePath = directory.file("cache")
    let tiers: [1] Cook.Tier = [{path: cachePath}]
    var cache: Cook.Cache
    cache.open({tiers: tiers, racyWindow: 0})
    var assets: TestAssets
    testHierarchy(ref assets, directory)

    let lookup = cookAsset(ref cache, ref assets, "scene", {cook: false, concurrent: false})
    Swag.require(lookup.result.state == .Missing and lookup.stats.cooked == 0 and assets.cooked("scene") == 0)
    Swag.require(lookup.result.error == "scene -> matA: no tier holds it" or lookup.result.error == "scene -> matB: no tier holds it")

    assets.absent = true
    let absent = cookAsset(ref cache, ref assets, "scene")
    Swag.require(absent.result.state == .Missing and absent.stats.failed == 0)
    Swag.require(Utf8.contains(absent.result.error, "no tier holds it and its cooker is unavailable"))
    Swag.require(assets.cooked("scene") == 0 and assets.cooked("matA") == 0)

    // Cooked where the cooker exists, found where it does not.
    assets.absent = false
    let cold = cookAsset(ref cache, ref assets, "scene", {concurrent: false})
    Swag.require(cold.result.state == .Done and cold.stats.cooked == 6)
    assets.absent = true
    let found = cookAsset(ref cache, ref assets, "scene")
    Swag.require(found.result.state == .Done and found.stats.found == 6 and found.result.key == cold.result.key)
    let only = cookAsset(ref cache, ref assets, "scene", {cook: false, concurrent: false})
    Swag.require(only.result.state == .Done and only.stats.found == 6 and only.stats.cooked == 0)

    // A changed leaf below an absent cooker: the leaf cooks, the material above it is missing.
    writeCookText(directory.file("texA.txt"), "alpha, changed")
    let changed = cookAsset(ref cache, ref assets, "scene")
    Swag.require(changed.result.state == .Missing and assets.cooked("texA") == 2 and assets.cooked("matA") == 1)
    Swag.require(changed.stats.missing == 2 and changed.stats.failed == 0)
}

// A cooked graph node without a readable publication fails, including when
// the cooker ran successfully but the only tier is smaller than the pack.
#test
{
    let directory = CookDirectory.create("graph-full")
    let source    = directory.file("texture.txt")
    writeCookText(source, "texture")
    var assets: TestAssets
    assets.setup()
    assets.add("texture", .Texture, source)
    var cache: Cook.Cache
    cache.open({tiers: [{path: directory.path.toString()}], localBudget: 1})
    var graph = Cook.Graph.create(ref cache, ref assets)
    graph.add("texture")
    graph.run()
    let failed = graph.result("texture")
    Swag.require(failed.state == .Failed and failed.path.isEmpty() and not failed.error.isEmpty())
    Swag.require(cache.stats().localCacheFull != 0)
}

// A file replaced after the graph keys the recipe cannot publish under the old bytes' key.
#test
{
    let directory = CookDirectory.create("cookgraphchangedinput")
    let cachePath = directory.file("cache")
    let tiers: [1] Cook.Tier = [{path: cachePath}]
    var cache: Cook.Cache
    cache.open({tiers: tiers, racyWindow: 0})
    let input = directory.file("source.txt")
    writeCookText(input, "original")
    var assets: TestAssets
    assets.setup()
    assets.add("texture", .Texture, input)
    let texture: Cook.ICooker = ref assets.cookers[0]
    let cooker = texture.identity()
    var recipe = Cook.Recipe.create(cooker)
    recipe.addInput(input)
    let original = expect cache.keyOf(recipe)

    assets.replacement = "replacement"
    let changed = cookAsset(ref cache, ref assets, "texture", {concurrent: false})
    Swag.require(changed.result.state == .Failed, "the graph accepted a replaced source under the previous key")
    Swag.require(not cache.lookup(cooker, original).isHit())
    Swag.require(Utf8.contains(changed.result.error, "the cook source changed after it was keyed"))

    assets.replacement = ""
    let recovered = cookAsset(ref cache, ref assets, "texture", {concurrent: false})
    Swag.require(recovered.result.state == .Done and recovered.result.cooked and recovered.result.key != original)
    Swag.require(recovered.result.key == expect cache.keyOf(recipe))
}


// A graph with a shared writer still publishes the same pack and manifest as a local-only graph.
#test
{
    let directory = CookDirectory.create("graph-publication-tiers")
    let input = directory.file("source.txt")
    writeCookText(input, "texture data")
    var assets: TestAssets
    assets.setup()
    assets.add("texture", .Texture, input)
    let texture: Cook.ICooker = ref assets.cookers[0]
    let cooker = texture.identity()
    var local: Cook.Cache
    local.open({tiers: [{path: directory.file("local")}], localFreeSpaceReserve: 0})
    let first = cookAsset(ref local, ref assets, "texture")
    Swag.require(first.result.state == .Done and first.result.cooked)
    let expected = expect File.readAllBytes(first.result.path)
    let manifest = local.readManifest(cooker, first.result.key)
    Swag.require(manifest.found)

    let shared = directory.file("shared")
    var mixed: Cook.Cache
    mixed.open({tiers: [{path: directory.file("mixed")}, {path: shared, shared: true}], localFreeSpaceReserve: 0})
    let second = cookAsset(ref mixed, ref assets, "texture")
    Swag.require(second.result.state == .Done and second.result.cooked and second.result.key == first.result.key)
    Swag.require((expect File.readAllBytes(second.result.path)) == expected)
    mixed.tiers[1].work.wait()

    var reader: Cook.Cache
    reader.open({tiers: [{path: shared, access: .Read, shared: true}], copyShared: false, sharedTimeout: PatientTimeout})
    let remote = reader.lookup(cooker, first.result.key)
    Swag.require(remote.isHit())
    Swag.require((expect File.readAllBytes(remote.path)) == expected)
    let remoteManifest = reader.readManifest(cooker, first.result.key)
    Swag.require(remoteManifest.found and remoteManifest.manifest.encode() == manifest.manifest.encode())
}

// An index built from multiple manifests keeps first-seen order and returns each affected
// asset once, even if stale manifests contain the same edge or close a cycle.
#test
{
    var manifests: [7] Cook.Manifest
    manifests[0].asset = "root"
    manifests[0].inputs.add({path: "source"})
    manifests[0].inputs.add({path: "source"})
    manifests[1].asset = "left"
    manifests[1].dependencies.add({name: "root"})
    manifests[2].asset = "right"
    manifests[2].dependencies.add({name: "root"})
    manifests[3].asset = "sink"
    manifests[3].dependencies.add({name: "left"})
    manifests[3].dependencies.add({name: "right", discovered: true})
    manifests[4].asset = "another"
    manifests[4].inputs.add({path: "source"})
    manifests[5].asset = "root"
    manifests[5].dependencies.add({name: "sink"})
    manifests[6].asset = "left"
    manifests[6].dependencies.add({name: "root", discovered: true})

    let original = Cook.ReverseIndex.build(manifests)
    let affected = original.affectedBy("source")
    let ordered: [5] string = ["root", "left", "sink", "right", "another"]
    Swag.require(affected.count == ordered.count)
    for name, index in ordered
    {
        Swag.require(affected[index] == name)
    }

    let ancestors = original.ancestorsOf("root")
    Swag.require(ancestors.count == 3)
    for index in 3
    {
        Swag.require(ancestors[index] == ordered[index + 1])
    }

    // Rebuilding after renaming an input and removing both versions of an edge
    // drops that edge without changing the order of the surviving readers.
    manifests[0].inputs.clear()
    manifests[0].inputs.add({path: "renamed"})
    manifests[1].dependencies.clear()
    manifests[6].dependencies.clear()
    let updated = Cook.ReverseIndex.build(manifests)
    let renamed = updated.affectedBy("renamed")
    Swag.require(renamed.count == 3 and renamed[0] == "root" and renamed[1] == "right" and renamed[2] == "sink")
    let old = updated.affectedBy("source")
    Swag.require(old.count == 1 and old[0] == "another")
    Swag.require(original.affectedBy("source").count == ordered.count)
}

// Traverse a long chain and enough direct readers to take the hashed membership path for one
// source. Duplicate readers are returned once in the same order.
#test
{
    const Roots = 32_u32
    const Depth = 24_000_u32
    var manifests: Array!{Cook.Manifest}
    manifests.reserve(Depth)
    for index in Depth
    {
        var item = Cook.Manifest{asset: Format.toString("node-%", index)}
        if index < Roots
        {
            item.inputs.add({path: "shared"})
            item.inputs.add({path: "shared"})
        }
        else
        {
            item.dependencies.add({name: Format.toString("node-%", index - 1)})
        }

        manifests.add(#move item)
    }

    let reverse = Cook.ReverseIndex.build(manifests.toSlice())
    let affected = reverse.affectedBy("shared")
    Swag.require(affected.count == Depth)
    for ref name, index in affected
    {
        Swag.require(deref name == manifests[index].asset)
    }
}

// A cooker can catch a read failure to produce a fallback. Once the context has observed a
// different revision from the recipe's key, it must discard the whole attempt, including a
// fallback pack. A new graph can cook the current contents after reopening the cache.
#[Swag.TestTag("cook.reject-stale-fallback")]
#test
{
    for verifySources in [false, true]
    {
        for replacement in ["replaced", "cut"]
        {
            let directory = CookDirectory.create("cookgraphstalereread")
            let cachePath = directory.file("cache")
            let tiers: [1] Cook.Tier = [{path: cachePath}]
            let options = Cook.CacheOptions{tiers: tiers, racyWindow: 0, verifySources: verifySources, localFreeSpaceReserve: 0}
            let input = directory.file("source.txt")
            writeCookText(input, "original")
            let written = (expect File.info(input)).lastWriteTime
            var assets: TestAssets
            assets.setup()
            assets.inputSize = 8
            assets.add("texture", .Texture, input)
            let texture: Cook.ICooker = ref assets.cookers[0]
            let cooker = texture.identity()
            var recipe = Cook.Recipe.create(cooker)
            recipe.addInput(input, size: assets.inputSize)
            var original: Cook.Key
            scope
            {
                var cache: Cook.Cache
                cache.open(options)
                original = expect cache.keyOf(recipe)
                assets.replacement = replacement
                assets.fallbackAfterReadFailure = true
                let changed = cookAsset(ref cache, ref assets, "texture", {concurrent: false})
                Swag.check(changed.result.state == .Failed and changed.result.path.isEmpty())
                Swag.check(Utf8.contains(changed.result.error, "could not be verified against its key"))
                Swag.check(Utf8.contains(changed.result.error, "source.txt"))
                Swag.check(not cache.lookup(cooker, original).isHit())
                Swag.check(not cache.readManifest(cooker, original).found)
                expect cache.flush()
            }

            assets.replacement = ""

            // The new contents have the size of the first ones and no window of distrust, so only
            // their time tells them apart: write them until the file system gives them another one.
            writeCookText(input, "replaced")
            while (expect File.info(input)).lastWriteTime == written
            {
                Threading.Thread.sleep(2_ms)
                writeCookText(input, "replaced")
            }

            var reopened: Cook.Cache
            reopened.open(options)
            let recovered = cookAsset(ref reopened, ref assets, "texture", {concurrent: false})
            Swag.require(recovered.result.state == .Done and recovered.result.cooked and recovered.result.key != original)
            Swag.require(recovered.result.key == expect reopened.keyOf(recipe))
            Swag.check(not reopened.lookup(cooker, original).isHit())
        }
    }
}

// Two zones can share one content-keyed texture pack while reading independent
// source files. A source edit must find just its own zone after reopening the cache.
#test
{
    let directory = CookDirectory.create("cookzoneprovenance")
    let store = directory.file("incremental")
    let cleanStore = directory.file("clean")
    let west = directory.file("west.txt")
    let east = directory.file("east.txt")
    let westMaterial = directory.file("west-material.txt")
    let eastMaterial = directory.file("east-material.txt")
    let zone = directory.file("zone.txt")
    writeCookText(west, "same texture")
    writeCookText(east, "same texture")
    writeCookText(westMaterial, "westTexture")
    writeCookText(eastMaterial, "eastTexture")
    writeCookText(zone, "zone")
    var assets: TestAssets
    assets.setup()
    assets.add("westTexture", .Texture, west)
    assets.add("eastTexture", .Texture, east)
    assets.add("westMaterial", .Material, westMaterial)
    assets.add("eastMaterial", .Material, eastMaterial)
    assets.add("westZone", .Scene, zone, ["westMaterial"])
    assets.add("eastZone", .Scene, zone, ["eastMaterial"])

    var oldEast, oldWest: Cook.Key
    scope
    {
        var textureWrites: AtomicValue!{u64}
        var cache: Cook.Cache
        cache.open({tiers: [{path: store}], racyWindow: 0})
        cache.beforeLocalWrite = func|ref textureWrites|(name: string)
        {
            if Utf8.startsWith(name, "texture-") and Utf8.endsWith(name, Cook.Cache.PackExtension)
            {
                discard textureWrites.add(1)
            }
        }

        oldWest = cookAsset(ref cache, ref assets, "westZone").result.key
        oldEast = cookAsset(ref cache, ref assets, "eastZone").result.key
        Swag.require(not oldWest.isEmpty() and not oldEast.isEmpty())
        let textures = expect cache.entries(0)
        var count = 0_u64
        for entry in textures where entry.cooker == "texture"
        {
            count += 1
        }

        Swag.require(count == 1 and textureWrites.load() == 1, "equal source bytes were published more than once")
    }

    var cache: Cook.Cache
    cache.open({tiers: [{path: store}], racyWindow: 0})
    let reverse = Cook.ReverseIndex.build(cache.manifests().toSlice())
    let left = reverse.affectedBy(west)
    let right = reverse.affectedBy(east)
    Swag.check(left.count == 3 and left.contains(String.from("westTexture")) and
               left.contains(String.from("westMaterial")) and left.contains(String.from("westZone")))
    Swag.check(right.count == 3 and right.contains(String.from("eastTexture")) and
               right.contains(String.from("eastMaterial")) and right.contains(String.from("eastZone")),
               Format.toString("the second texture source retained % of its 3 invalidation targets", right.count))
    writeCookText(east, "changed texture")
    let unchanged = cookAsset(ref cache, ref assets, "westZone")
    let updated = cookAsset(ref cache, ref assets, "eastZone")
    Swag.require(unchanged.result.key == oldWest and unchanged.stats.cooked == 0)
    Swag.require(updated.result.key != oldEast and updated.stats.cooked == 3)
    var clean: Cook.Cache
    clean.open({tiers: [{path: cleanStore}], racyWindow: 0})
    let rebuilt = cookAsset(ref clean, ref assets, "eastZone")
    Swag.require(updated.result.key == rebuilt.result.key)
    let updatedPack = expect File.readAllBytes(updated.result.path)
    let rebuiltPack = expect File.readAllBytes(rebuilt.result.path)
    Swag.require(updatedPack.toSlice() == rebuiltPack.toSlice())
}

// The same material recipe can discover a relative dependency under either zone.
// Its source key alone cannot tell the lookup which named edge to follow.
#test
{
    let directory = CookDirectory.create("cookzonerelative")
    let store = directory.file("incremental")
    let cleanStore = directory.file("clean")
    let west = directory.file("west.txt")
    let east = directory.file("east.txt")
    let material = directory.file("material.txt")
    writeCookText(west, "short")
    writeCookText(east, "different and longer")
    writeCookText(material, "map")
    var assets: TestAssets
    assets.setup()
    assets.add("west/map", .Texture, west)
    assets.add("east/map", .Texture, east)
    assets.add("west/material", .Material, material)
    assets.add("east/material", .Material, material)

    var cache: Cook.Cache
    cache.open({tiers: [{path: store}], racyWindow: 0})
    let left = cookAsset(ref cache, ref assets, "west/material")
    // Simulate an existing cache whose first reader predates provenance filenames.
    var recipe = Cook.Recipe.create({name: "material", version: 1})
    recipe.addInput(material)
    let source = recipe.sourceKey([Hash.Md5.compute("map")], [])
    let scopedName = Cook.Cache.graphManifestName("west/material", ref recipe, source)
    expect File.delete(Path.combine(store, scopedName))

    let right = cookAsset(ref cache, ref assets, "east/material")
    Swag.require(left.result.state == .Done and right.result.state == .Done)
    Swag.require(left.result.key != right.result.key)
    Swag.require(assets.cooked("west/map") == 1 and assets.cooked("east/map") == 1)

    var reopened: Cook.Cache
    reopened.open({tiers: [{path: store}], racyWindow: 0})
    let leftHit = cookAsset(ref reopened, ref assets, "west/material", {cook: false})
    let rightHit = cookAsset(ref reopened, ref assets, "east/material", {cook: false})
    Swag.require(leftHit.result.key == left.result.key and leftHit.stats.cooked == 0)
    Swag.require(rightHit.result.key == right.result.key and rightHit.stats.cooked == 0)

    var clean: Cook.Cache
    clean.open({tiers: [{path: cleanStore}], racyWindow: 0})
    let rebuilt = cookAsset(ref clean, ref assets, "east/material")
    Swag.require(rebuilt.result.key == right.result.key and rebuilt.result.key != left.result.key)
    let warmBytes = expect File.readAllBytes(rightHit.result.path)
    let cleanBytes = expect File.readAllBytes(rebuilt.result.path)
    Swag.require(warmBytes.toSlice() == cleanBytes.toSlice())
}
