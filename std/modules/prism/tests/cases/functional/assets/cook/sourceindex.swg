#global #[Swag.StrictSafety]
#global private

using Swag, Core

const Copier = Cook.Cooker{name: "copier", version: 1}

func copierKey(cache: *Cook.Cache, path: string)->Cook.Key
{
    var recipe = Cook.Recipe.create(Copier)
    recipe.addInput(path)
    return expect cache.keyOf(recipe)
}

// An unchanged file is hashed once; a touched file with the same content is hashed once more and
// keeps its key; a changed file gets another key. The index survives the cache.
#test
{
    let directory = CookDirectory.create("cooksources")
    let source    = directory.file("source.txt")
    writeCookText(source, "first content")
    let cachePath = directory.file("cache")
    let tiers: [1] Cook.Tier = [{path: cachePath}]

    var key: Cook.Key
    scope
    {
        var cache: Cook.Cache
        cache.open({tiers: tiers, racyWindow: 0})
        key = copierKey(ref cache, source)
        Swag.require(copierKey(ref cache, source) == key)
        Swag.require(cache.stats().sources.hashed == 1 and cache.stats().sources.hits == 1)

        // Touched, the same content: hashed again, once, under the same key.
        waitForFileClock()
        expect File.touch(source)
        Swag.require(copierKey(ref cache, source) == key)
        Swag.require(copierKey(ref cache, source) == key)
        Swag.require(cache.stats().sources.hashed == 2)

        // Changed: another key.
        waitForFileClock()
        writeCookText(source, "second content")
        let changed = copierKey(ref cache, source)
        Swag.require(changed != key)
        Swag.require(cache.stats().sources.hashed == 3)
        key = changed
    }

    // The next process finds the digest in the saved index.
    var cache: Cook.Cache
    cache.open({tiers: tiers, racyWindow: 0})
    Swag.require(copierKey(ref cache, source) == key)
    Swag.require(cache.stats().sources.hashed == 0 and cache.stats().sources.hits == 1)
}

// A file written within the racy window is not trusted to the index, and the option that
// verifies sources hashes every time.
#test
{
    let directory = CookDirectory.create("cookracy")
    let source    = directory.file("source.txt")
    writeCookText(source, "recent")
    var recent: Cook.Cache
    recent.open({racyWindow: 60_000})
    let key = copierKey(ref recent, source)
    Swag.require(copierKey(ref recent, source) == key)
    Swag.require(recent.stats().sources.hashed == 2 and recent.sourceIndex().count() == 0)

    var verifying: Cook.Cache
    verifying.open({racyWindow: 0, verifySources: true})
    Swag.require(copierKey(ref verifying, source) == key)
    Swag.require(copierKey(ref verifying, source) == key)
    Swag.require(verifying.stats().sources.hashed == 2)
}

// A burst of lookups stamps a file once for the ranges that follow each other in it, and a file
// that cannot be read has a zero stamp. The next burst sees what changed since.
#test
{
    let directory = CookDirectory.create("cookstamps")
    let source    = directory.file("source.txt")
    let other     = directory.file("other.txt")
    writeCookText(source, "first")
    writeCookText(other, "another content")

    var burst: Cook.SourceStamps
    Swag.require(burst.stampOf(source).size == 5)
    writeCookText(source, "second content")
    Swag.require(burst.stampOf(source).size == 5)
    Swag.require(burst.stampOf(other).size == 15)
    Swag.require(burst.stampOf(directory.file("missing.txt")).size == 0)

    var next: Cook.SourceStamps
    Swag.require(next.stampOf(source).size == 14)
}

// Two writers may have opened the index before either one had any entries.
#test
{
    let directory = CookDirectory.create("cooksharedindex")
    let first = directory.file("first")
    let second = directory.file("second")
    writeCookText(first, "one")
    writeCookText(second, "two")
    let cachePath = directory.file("cache")
    let tiers: [1] Cook.Tier = [{path: cachePath}]

    var a, b: Cook.Cache
    a.open({tiers: tiers, racyWindow: 0})
    b.open({tiers: tiers, racyWindow: 0})
    let firstKey = copierKey(ref a, first)
    let secondKey = copierKey(ref b, second)
    expect a.flush()
    expect b.flush()

    var reader: Cook.Cache
    reader.open({tiers: tiers, racyWindow: 0})
    Swag.require(copierKey(ref reader, first) == firstKey)
    Swag.require(copierKey(ref reader, second) == secondKey)
    let stats = reader.stats().sources
    Swag.require(stats.hits == 2 and stats.hashed == 0)
}

// Saving a growing index keeps recent ranges and stays within the metadata budget.
#test
{
    let directory = CookDirectory.create("cookboundedindex")
    let path = directory.file("sourceindex")
    let source = directory.file("source")
    writeCookText(source, "recent content")
    var index: Cook.SourceIndex
    let budget = 3 * (source.count + 96)
    index.maxEntryBytes = budget
    index.open(path, 0)
    discard expect index.digestOf({path: source})
    var last: Cook.Input
    for offset in 12
    {
        last = {path: source, offset, size: 1}
        discard expect index.digestOf(last)
    }

    expect index.save()
    let info = expect File.info(path)
    Swag.require(info.size <= budget + 16 and index.count() > 0 and index.count() < 12)
    var reopened: Cook.SourceIndex
    reopened.open(path, 0)
    discard expect reopened.digestOf(last)
    Swag.require(reopened.stats().hits == 1 and reopened.stats().hashed == 0)
}
