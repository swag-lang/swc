#global private

using Swag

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
        Threading.Thread.sleep(Time.Duration.fromMilliseconds(20))
        expect File.touch(source)
        Swag.require(copierKey(ref cache, source) == key)
        Swag.require(copierKey(ref cache, source) == key)
        Swag.require(cache.stats().sources.hashed == 2)

        // Changed: another key.
        Threading.Thread.sleep(Time.Duration.fromMilliseconds(20))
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
