using Core, Assets

// What a file of an [[EnvironmentCache]] holds.
enum BakeKind: u32
{
    Environment = 1     // The cubes and harmonics of one environment.
    BrdfTable   = 2     // The split-sum BRDF table of a baker.
}

// Counts of what an [[EnvironmentCache]] did, for the tests and for diagnostics.
struct EnvironmentCacheStats
{
    reads:  u32     // Files read back and accepted.
    writes: u32     // Files written.
}

// Results of an [[Prism.EnvironmentBaker]] kept in the cook cache of the renderer
// ([[Assets.Cook.Cache]], std.assets.001), so that a later process reads them back instead of
// computing them again (std.prism.019).
//
// A result is a pack of one resource, in the environment or BRDF table section, whose payload the
// baker lays out, published by the cooker `prism-environment` or `prism-brdf`. Its key hashes
// everything the result depends on, the device and the filter shaders included, so a result
// computed by another driver or shader is never read. A pack the cache finds but that does not
// hold the resource is removed and computed again.
struct EnvironmentCache
{
    cook:  maybe *Cook.Cache     // Null for a cache that keeps nothing. Borrowed from the renderer.
    stats: EnvironmentCacheStats
}

impl EnvironmentCache
{
    // Returns whether the cache keeps anything.
    mtd const enabled()->bool => .cook != null

    // Returns the cooker of the results of `kind`.
    func cookerFor(kind: BakeKind)->Cook.Cooker => cookerOf(kind == .Environment ? "prism-environment" : "prism-brdf")

    // Returns the file the result of `kind` and `key` has in the local tier, whether it is there or
    // not; empty for a cache that keeps nothing.
    mtd const path(kind: BakeKind, key: Cook.Key)->String
    {
        if let cook = .cook
        {
            return cook.localPath(cookerFor(kind), key)
        }

        return {}
    }

    // Returns the payload of the result of `kind` and `key`, empty when the cache holds none or
    // holds one without the resource.
    mtd read(kind: BakeKind, key: Cook.Key)->Array!{u8}
    {
        let cook = .cook
        if not cook
        {
            return {}
        }

        let cooker = cookerFor(kind)
        let found  = cook.lookup(cooker, key)
        if not found.isHit()
        {
            return {}
        }

        var result = readCookedResource(found.path, cooker, key, sectionOf(kind), resourceOf(kind))
        if result.count
        {
            .stats.reads += 1
        }
        else
        {
            cook.remove(cooker, key)
        }

        return result
    }

    // Publishes `payload` as the result of `kind` and `key`.
    //
    // Failures are ignored: the cache only saves time, and the next run computes the result again.
    mtd write(kind: BakeKind, key: Cook.Key, payload: [..] const u8)
    {
        let cook = .cook
        if not cook
        {
            return
        }

        let cooker = cookerFor(kind)
        var writer = Streaming.Pack.Writer.create(cooker.producer(), key.value64())
        let parts: [1] [..] const u8 = [payload]
        writer.add(cast(u32, sectionOf(kind)), resourceOf(kind), parts)
        let bytes = writer.finish()
        cook.publish(cooker, key, bytes.toSlice())
        .stats.writes += 1
    }

    // Returns the section of the pack of `kind`.
    func sectionOf(kind: BakeKind)->CookedSection => kind == .Environment ? .Environment : .BrdfTable

    // Returns the name of the resource of the pack of `kind`.
    func resourceOf(kind: BakeKind)->string => kind == .Environment ? "environment" : "brdf"
}

// Appends the bytes of `value` to `bytes`.
func appendValue!{T}(bytes: *Array!{u8}, value: T)
{
    bytes.add(Swag.makeSlice(cast([*] const u8, ref value), #sizeof(T)))
}

// Appends the texels of one level of one face of `view`, first row first, in the layout of
// `format`, which must be `Rgba16Float` or `Rgba32Float`. Waits for the GPU.
func appendTexels(bytes: *Array!{u8}, device: IDevice, view: TextureView, format: TextureFormat) fail
{
    // The device reads back 32-bit floats, which hold every 16-bit float exactly.
    var image = try device.readTexture(view)
    image.flip()
    if format == .Rgba16Float
    {
        let halves = image.convertedTo(.RGBAF16)
        bytes.add(halves.pixels.toSlice())
    }
    else
    {
        bytes.add(image.pixels.toSlice())
    }
}
