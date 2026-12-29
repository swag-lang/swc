#global private

using Swag, Core

const Upper = Cook.Cooker{name: "upper", version: 1}

// Requests the lookup of the recipe of `path` and waits for it.
func lookupOf(loader: *Streaming.Loader, files: *Streaming.FileSource, cache: *Cook.Cache, path: string)->Cook.Lookup
{
    var recipe = Cook.Recipe.create(Upper)
    recipe.addInput(path)
    let request = cache.requestLookup(loader, files, recipe, 1)
    loader.waitFor(request)
    Swag.require(loader.state(request) == .Ready)
    let result = expect Cook.Lookup.decode(loader.data(request))
    loader.release(request)
    return result
}

// A lookup through a loader hashes an unknown input on a worker, gives the key of the recipe, and
// finds the result once it is published; a known input is not read again.
#test
{
    let directory = CookDirectory.create("cookrequest")
    let source    = directory.file("source.txt")
    writeCookText(source, "streamed source")
    let cachePath = directory.file("cache")
    let tiers: [1] Cook.Tier = [{path: cachePath}]
    var cache: Cook.Cache
    cache.open({tiers: tiers, racyWindow: 0})
    var files  = Streaming.FileSource.create()
    var loader = Streaming.Loader.create({manual: true})

    let miss = lookupOf(ref loader, ref files, ref cache, source)
    Swag.require(not miss.isHit() and miss.tier == Cook.Lookup.NoTier)
    Swag.require(cache.stats().sources.hashed == 1 and loader.stats().bytesRead == 15)

    var recipe = Cook.Recipe.create(Upper)
    recipe.addInput(source)
    Swag.require(expect cache.keyOf(recipe) == miss.key)
    cache.publish(Upper, miss.key, cookPack(Upper, miss.key, "STREAMED SOURCE").toSlice())

    let hit = lookupOf(ref loader, ref files, ref cache, source)
    Swag.require(hit.isHit() and hit.tier == 0 and hit.key == miss.key)
    Swag.require(cache.stats().sources.hashed == 1 and loader.stats().bytesRead == 15)

    // A missing source fails the lookup.
    var missing = Cook.Recipe.create(Upper)
    missing.addInput(directory.file("none.txt"))
    let failed = cache.requestLookup(ref loader, ref files, missing, 1)
    loader.waitFor(failed)
    Swag.require(loader.state(failed) == .Failed)
    loader.release(failed)
}

// Ordinary streamed files are observed when the loader runs. A burst shares its observation
// and the digest requests for equal ranges. A later burst sees replacement bytes, even while
// the earlier result still has a holder.
#test
{
    let directory = CookDirectory.create("cookstreamedstamps")
    let source    = directory.file("source.txt")
    let cachePath = directory.file("cache")
    let tiers: [1] Cook.Tier = [{path: cachePath}]
    writeCookText(source, "first contents")
    var cache: Cook.Cache
    cache.open({tiers: tiers, racyWindow: 0})
    var files  = Streaming.FileSource.create()
    var loader = Streaming.Loader.create({manual: true})
    var recipe = Cook.Recipe.create(Upper)
    recipe.addInput(source, 0, 5)
    recipe.addInput(source, 6, 8)
    let oldKey = expect cache.keyOf(recipe)
    cache.publish(Upper, oldKey, cookPack(Upper, oldKey, "FIRST CONTENTS").toSlice())
    let warm = cache.stats().sources
    var first, similar: Streaming.Request
    scope
    {
        var stamps: Cook.SourceStampRequests
        first   = cache.requestLookup(ref loader, ref files, recipe, 1, "first", .Mesh, stamps: ref stamps, fileRanges: true)
        similar = cache.requestLookup(ref loader, ref files, recipe, 2, "similar", .Mesh, stamps: ref stamps, fileRanges: true)
        Swag.require(stamps.requests.count == 1 and loader.stats().coalesced == 2)
        Swag.require(cache.stats().sources.lookups == warm.lookups)
    }

    loader.waitFor(first)
    loader.waitFor(similar)
    Swag.require(loader.state(first) == .Ready and loader.state(similar) == .Ready)
    let hit = expect Cook.Lookup.decode(loader.data(similar))
    Swag.require(hit.isHit() and hit.key == oldKey)
    let reused = cache.stats().sources
    Swag.require(reused.hits == warm.hits + 2 and reused.hashed == warm.hashed)
    loader.release(similar)

    let later = cache.requestLookup(ref loader, ref files, recipe, 1, "later", .Mesh, fileRanges: true)
    waitForFileClock()
    writeCookText(source, "other material")
    loader.waitFor(later)
    Swag.require(loader.state(later) == .Ready)
    let miss = expect Cook.Lookup.decode(loader.data(later))
    Swag.require(not miss.isHit() and miss.key != oldKey and miss.key == expect cache.keyOf(recipe))
    Swag.require(cache.stats().sources.hashed == warm.hashed + 2)
    loader.release(first)
    loader.release(later)
}

// A lookup with an uncached range must not combine bytes from two observations of the file.
#test
{
    let directory = CookDirectory.create("cookchangedstamps")
    let source = directory.file("source.txt")
    writeCookText(source, "first contents")
    var cache: Cook.Cache
    cache.open({racyWindow: 0})
    var loader = Streaming.Loader.create({manual: true})
    var files  = Streaming.FileSource.create()
    var recipe = Cook.Recipe.create(Upper)
    recipe.addInput(source, 0, 5)
    discard expect cache.keyOf(recipe)
    recipe.addInput(source, 6, 8)

    var stamps: Cook.SourceStampRequests
    let observed = stamps.requestOf(ref loader, source, 1, "changing", .Mesh)
    loader.waitFor(observed)
    Swag.require(loader.state(observed) == .Ready)
    waitForFileClock()
    writeCookText(source, "other material")
    let request = cache.requestLookup(ref loader, ref files, recipe, 1, "changing", .Mesh, stamps: ref stamps, fileRanges: true)
    loader.waitFor(request)
    Swag.require(loader.state(request) == .Failed)
    loader.release(request)
}

// Identical lookups in flight hash their input once; cooks keyed by their result run once, by
// priority, and a cook released before it runs is not run nor published.
#test
{
    let directory = CookDirectory.create("cookdedup")
    let source    = directory.file("source.txt")
    writeCookText(source, "shared source")
    let cachePath = directory.file("cache")
    let tiers: [1] Cook.Tier = [{path: cachePath}]
    var cache: Cook.Cache
    cache.open({tiers: tiers, racyWindow: 0})
    var files  = Streaming.FileSource.create()
    var loader = Streaming.Loader.create({manual: true})

    var recipe = Cook.Recipe.create(Upper)
    recipe.addInput(source)
    let first  = cache.requestLookup(ref loader, ref files, recipe, 1)
    let second = cache.requestLookup(ref loader, ref files, recipe, 2)
    loader.waitFor(first)
    loader.waitFor(second)
    Swag.require(cache.stats().sources.hashed == 1 and loader.stats().coalesced == 1)
    let lookup = expect Cook.Lookup.decode(loader.data(second))
    loader.release(first)
    loader.release(second)

    // Two holders of one cook: it runs once and publishes once.
    var runs: AtomicValue!{u32}
    let cache0 = ref cache
    let runsOf = ref runs
    let key    = lookup.key
    let cook   = func|cache0, runsOf, key|(context: *Streaming.DecodeContext) fail
    {
        discard runsOf.add(1)
        if not context.isCancelled()
        {
            cache0.publish(Upper, key, cookPack(Upper, key, "SHARED SOURCE").toSlice())
        }
    }

    let a = loader.request({priority: 1, key: key.value64(), decode: cook})
    let b = loader.request({priority: 5, key: key.value64(), decode: cook})
    loader.waitFor(b)
    Swag.require(runs.load() == 1 and cache.lookup(Upper, key).isHit())
    loader.release(a)
    loader.release(b)

    // Released before it ran: cancelled.
    var builder = Cook.KeyBuilder.create(Upper)
    builder.addNumber("other", 1)
    let other     = builder.finish()
    let cancelled = loader.request({priority: 1, key: other.value64(), decode: cook})
    loader.release(cancelled)
    var delivered: Array!{Streaming.Request}
    loader.pump(ref delivered)
    Swag.require(runs.load() == 1 and not cache.lookup(Upper, other).isHit())
}

// The source digest belongs to the file bytes read, even when a previous lookup kept its path open.
#test
{
    for backend in fileSourceBackends()
    {
        let path = patternFile(7, 8192)
        let replacement = patternFile(13, 8192)
        defer catch File.delete(path.toString())
        defer catch File.delete(replacement.toString())
        var cache: Cook.Cache
        cache.open({racyWindow: 0})
        var verify: Cook.Cache
        verify.open({verifySources: true})
        var files = Streaming.FileSource.create({backend: backend, threads: 1})
        var loader = Streaming.Loader.create({manual: true})

        let old = lookupOf(ref loader, ref files, ref cache, path.toString())
        let ordinary = loader.request({source: ref files, resource: path.toString(), size: 8192})
        loader.waitFor(ordinary)
        let bytes = loader.data(ordinary)
        Swag.require(bytes.count == 8192 and bytes[0] == patternByte(7, 0))
        loader.release(ordinary)

        expect File.move(path.toString(), replacement.toString(), true)
        let updated = lookupOf(ref loader, ref files, ref cache, path.toString())
        var recipe = Cook.Recipe.create(Upper)
        recipe.addInput(path.toString())
        let expected = expect verify.keyOf(recipe)
        Swag.require(old.key != expected)
        Swag.require(updated.key == expected and (expect cache.keyOf(recipe)) == expected)
        Swag.require(cache.stats().sources.hashed == 2, "the current source version should now hit the index")
    }
}

// The old length of a whole-file request cannot put a digest of a prefix under a larger version.
#test
{
    for backend in fileSourceBackends()
    {
        var path = patternFile(7, 4096)
        var replacement = patternFile(13, 8192)
        defer catch File.delete(path.toString())
        defer catch File.delete(replacement.toString())
        var cache: Cook.Cache
        cache.open({racyWindow: 0})
        var loader = Streaming.Loader.create({manual: true})
        var files = Streaming.FileSource.create({backend: backend, threads: 1})
        var recipe = Cook.Recipe.create(Upper)
        recipe.addInput(path.toString())
        var interrupted: Streaming.Request
        loader.batch(func|loader = ref loader, files = ref files, cache = ref cache, ref interrupted, ref recipe, ref path, ref replacement|()
        {
            interrupted = cache.requestLookup(loader, files, recipe, 1)
            expect File.move(path.toString(), replacement.toString(), true)
        })
        loader.waitFor(interrupted)
        Swag.require(loader.state(interrupted) == .Failed and cache.stats().sources.hashed == 0)
        loader.release(interrupted)

        let retried = lookupOf(ref loader, ref files, ref cache, path.toString())
        var verify: Cook.Cache
        verify.open({verifySources: true})
        Swag.require(retried.key == expect verify.keyOf(recipe))
    }
}

// Equal ranges in separate pack mounts can contain different bytes. Only work for
// the same backing source can share a digest request.
#test
{
    const Resource = "catalog.glb"
    var first, second: Streaming.MemorySource
    first.add(Resource, "alpha")
    second.add(Resource, "bravo")
    var loader = Streaming.Loader.create({manual: true})
    var cache: Cook.Cache
    cache.open({})
    var recipe = Cook.Recipe.create(Upper)
    recipe.addInput(Resource, 0, 5)

    let a = cache.requestLookup(ref loader, ref first, recipe, 1, "first", .Mesh, packedResource: Resource)
    let b = cache.requestLookup(ref loader, ref second, recipe, 1, "second", .Mesh, packedResource: Resource)
    let c = cache.requestLookup(ref loader, ref first, recipe, 1, "also first", .Mesh, packedResource: Resource)
    loader.waitFor(a)
    loader.waitFor(b)
    loader.waitFor(c)
    let keyA = (expect Cook.Lookup.decode(loader.data(a))).key
    let keyB = (expect Cook.Lookup.decode(loader.data(b))).key
    let keyC = (expect Cook.Lookup.decode(loader.data(c))).key
    Swag.require(keyA == recipe.sourceKey([Hash.Md5.compute("alpha")], []))
    Swag.require(keyB == recipe.sourceKey([Hash.Md5.compute("bravo")], []), "a pack lookup used another mount's bytes")
    Swag.require(keyC == keyA and loader.stats().coalesced == 1)
    loader.release(a)
    loader.release(b)
    loader.release(c)
}
