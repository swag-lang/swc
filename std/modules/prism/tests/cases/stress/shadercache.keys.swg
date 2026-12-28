#global private

using Core

// A generated shader can span thousands of lines. Measure the source registration
// shared by cache hits and misses without compiling or reading the pack.
#[Swag.TestTag("stress")]
#test
{
    let directory = emptyTestDirectory("shaderkeys")
    defer discard catch Directory.delete(directory, recurse: true)
    discard expect File.writeAllText(Path.combine(directory, ShaderToolchainFileName), "test\n")
    let tiers: [1] Cook.Tier = [{path: directory, access: .Read}]
    var cache: ShaderCache
    cache.open({cook: {tiers: tiers}, compile: false})

    var unix, windows: String
    for _ in 4096
    {
        const Line = "    color += sampleTexture(material, sampler, place).xyz"
        unix    += Line
        unix    += "\n"
        windows += Line
        windows += "\r\n"
    }

    let expected = cache.register({text: unix, stage: .Fragment}, 0)
    cache.unregister(expected)
    var watch: Time.Stopwatch
    watch.start()
    for _ in 16
    {
        let key = cache.register({text: windows, stage: .Fragment}, 0)
        Swag.require(key == expected)
        cache.unregister(key)
    }

    watch.stop()
    Console.printf("16 shader keys in % us, key %\n", watch.elapsedMicroseconds(), expected)
}
