#global if #command == Swag.CompilerCommand.Test
#global private

using Swag

const Thumbnail = Cook.Cooker{name: "thumbnail", version: 1}

// A key is the digest of labelled values: the same values give the same key, and no two
// different splits of the same bytes give the same one.
#test
{
    var first = Cook.KeyBuilder.create(Thumbnail)
    first.add("a", "bc")
    first.addNumber("size", 256)
    var second = Cook.KeyBuilder.create(Thumbnail)
    second.add("a", "bc")
    second.addNumber("size", 256)
    let key = first.finish()
    Swag.require(key == second.finish())
    Swag.require(not key.isEmpty())
    Swag.require(Cook.Key{}.isEmpty())

    var split = Cook.KeyBuilder.create(Thumbnail)
    split.add("ab", "c")
    Swag.require(split.finish() != key)

    var later = Cook.KeyBuilder.create({name: "thumbnail", version: 2})
    later.add("a", "bc")
    later.addNumber("size", 256)
    Swag.require(later.finish() != key)

    // Its text and its 64-bit form.
    let text = key.toString()
    Swag.require(text.count == 32)
    Swag.require(expect Cook.Key.parse(text) == key)
    let short = catch Cook.Key.parse("12") orelse Cook.Key{}
    Swag.require(short.isEmpty())
    var low: u64
    Memory.copy(ref low, key.digest.buffer, 8)
    Swag.require(key.value64() == low)
    Swag.require(Thumbnail.producer() != Cook.Cooker{name: "thumbnail", version: 2}.producer())
}

// The key of a recipe depends on the content of its inputs, never on their paths, and on its
// cooker and parameters.
#test
{
    let directory = CookDirectory.create("cookkey")
    writeCookText(directory.file("a.txt"), "same content")
    writeCookText(directory.file("b.txt"), "same content")
    writeCookText(directory.file("c.txt"), "same contenT")
    var cache: Cook.Cache
    cache.open({})

    func keyOf(cache: *Cook.Cache, path: string, size: u64)->Cook.Key
    {
        var recipe = Cook.Recipe.create(Thumbnail)
        recipe.addNumber("size", size)
        recipe.addInput(path)
        return expect cache.keyOf(recipe)
    }

    let a = keyOf(ref cache, directory.file("a.txt"), 64)
    Swag.require(a == keyOf(ref cache, directory.file("b.txt"), 64))
    Swag.require(a != keyOf(ref cache, directory.file("c.txt"), 64))
    Swag.require(a != keyOf(ref cache, directory.file("a.txt"), 128))

    // A range is its own content.
    var head = Cook.Recipe.create(Thumbnail)
    head.addNumber("size", 64)
    head.addInput(directory.file("a.txt"), 0, 4)
    var tail = Cook.Recipe.create(Thumbnail)
    tail.addNumber("size", 64)
    tail.addInput(directory.file("c.txt"), 0, 4)
    Swag.require(expect cache.keyOf(head) == expect cache.keyOf(tail))

    // A file that does not exist, or a range outside its file, has no key.
    var missing = Cook.Recipe.create(Thumbnail)
    missing.addInput(directory.file("none.txt"))
    let noFile = catch cache.keyOf(missing) orelse Cook.Key{}
    Swag.require(noFile.isEmpty())
    var outside = Cook.Recipe.create(Thumbnail)
    outside.addInput(directory.file("a.txt"), 4, 100)
    let noRange = catch cache.keyOf(outside) orelse Cook.Key{}
    Swag.require(noRange.isEmpty())
}

// A manifest goes through its file unchanged, and a damaged one is refused.
#test
{
    var manifest = Cook.Manifest{asset: "scene", cooker: "scene", version: 3}
    manifest.sourceKey.digest[0] = 1
    manifest.key.digest[1]       = 2
    manifest.inputs.add(Cook.Input{"scene.txt", 4, 10})
    manifest.dependencies.add(Cook.ManifestDependency{"material", manifest.key, true})
    var bytes = manifest.encode()
    let read  = expect Cook.Manifest.decode(bytes.toSlice())
    Swag.require(read.asset == "scene" and
                 read.version == 3 and
                 read.sourceKey == manifest.sourceKey and
                 read.key == manifest.key)
    Swag.require(read.inputs.count == 1 and
                 read.inputs[0].path == "scene.txt" and
                 read.inputs[0].offset == 4 and
                 read.inputs[0].size == 10)
    Swag.require(read.dependencies.count == 1 and
                 read.dependencies[0].discovered and
                 read.discoveredKeys().count == 1)

    bytes[bytes.count - 1] ^= 1
    let damaged = catch Cook.Manifest.decode(bytes.toSlice()) orelse Cook.Manifest{}
    Swag.require(damaged.asset.isEmpty())
    let cut = catch Cook.Manifest.decode(bytes.toSlice()[0 until 10]) orelse Cook.Manifest{}
    Swag.require(cut.asset.isEmpty())
}
