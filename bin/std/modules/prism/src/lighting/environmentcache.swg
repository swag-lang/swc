using Core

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

// Results of an [[Prism.EnvironmentBaker]] kept in the files of a directory, one per bake, so that
// a later process reads them back instead of computing them again (std.prism.019).
//
// A file is a cooked pack ([[Core.Streaming.PackWriter]]) of one resource, in the environment or
// BRDF table section, whose payload the baker lays out. Its name is its kind and its key; the
// key hashes everything the result depends on, the device and the filter shaders included, so a
// result computed by another driver or shader is never read. A file that is not such a pack (one
// of the earlier `PRISMIBL` format among them), or was written by another producer, under another
// key, or is damaged, is ignored and replaced by the next write. Writes go to a temporary file
// renamed over the final one, so a reader never sees a file being written.
struct EnvironmentCache
{
    directory: String     // Empty for a cache that keeps nothing.
    stats:     EnvironmentCacheStats
}

impl EnvironmentCache
{
    // Returns whether the cache keeps anything.
    mtd const enabled()->bool => .directory.count != 0

    // Returns the path of the file of `kind` and `key`.
    mtd const path(kind: BakeKind, key: u64)->String
    {
        let name = Format.toString("%-%{X016}.prismibl", kind == .Environment ? "environment" : "brdf", key)
        return Path.combine(.directory, name)
    }

    // Returns the payload of the file of `kind` and `key`, empty when there is no such file or when
    // it was written by another producer or format, under another key, or damaged.
    mtd read(kind: BakeKind, key: u64)->Array!{u8}
    {
        if not .enabled()
        {
            return {}
        }

        var result = readCookedResource(.path(kind, key), key, sectionOf(kind), resourceOf(kind))
        if result.count
        {
            .stats.reads += 1
        }

        return result
    }

    // Writes `payload` as the file of `kind` and `key`, replacing any file of that name.
    //
    // Failures are ignored: the cache only saves time, and the next run computes the result again.
    mtd write(kind: BakeKind, key: u64, payload: [..] const u8)
    {
        if not .enabled()
        {
            return
        }

        var writer = Streaming.PackWriter.create(cookedProducer(), key)
        let parts: [1] [..] const u8 = [payload]
        writer.add(cast(u32, sectionOf(kind)), resourceOf(kind), parts)
        catch writer.save(.path(kind, key))
        {
            return
        }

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
