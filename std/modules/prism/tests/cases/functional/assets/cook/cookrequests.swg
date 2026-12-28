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
