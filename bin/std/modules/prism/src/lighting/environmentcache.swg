using Core

// What a file of an [[EnvironmentCache]] holds.
enum BakeKind: u32
{
    Environment = 1     // The cubes and harmonics of one environment.
    BrdfTable   = 2     // The split-sum BRDF table of a baker.
}

// Header of a file of an [[EnvironmentCache]], before its payload.
struct BakeHeader
{
    magic:        u64
    version:      u32
    kind:         BakeKind
    key:          u64          // Key the file was written under, also in its name.
    payloadBytes: u64
    payloadHash:  u64          // xxHash64 of the payload, which tells a damaged file.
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
// A file is a versioned container: a header (magic, version, kind, key, payload size and hash),
// then the payload the baker lays out. Its name is its kind and its key; the key hashes everything
// the result depends on, the device and the filter shaders included, so a result computed by
// another driver or shader is never read. A file whose header, size or hash does not match is
// ignored and replaced by the next write. Writes go to a temporary file renamed over the final
// one, so a reader never sees a file being written.
struct EnvironmentCache
{
    directory: String     // Empty for a cache that keeps nothing.
    stats:     EnvironmentCacheStats
}

impl EnvironmentCache
{
    // Identifies the files of the cache: "PRISMIBL" read as a little-endian u64.
    const Magic = 0x4C42494D53495250_u64

    // Layout of the files; raise it whenever the payload of a kind changes.
    const Version = 1_u32

    // Returns whether the cache keeps anything.
    mtd const enabled()->bool => .directory.count != 0

    // Returns the path of the file of `kind` and `key`.
    mtd const path(kind: BakeKind, key: u64)->String
    {
        let name = Format.toString("%-%{X016}.prismibl", kind == .Environment ? "environment" : "brdf", key)
        return Path.combine(.directory, name)
    }

    // Returns the payload of the file of `kind` and `key`, empty when there is no such file or when
    // it was written by another version, under another key, or damaged.
    mtd read(kind: BakeKind, key: u64)->Array!{u8}
    {
        var result: Array!{u8}
        if not .enabled()
        {
            return result
        }

        let path = .path(kind, key)
        if not File.exists(path)
        {
            return result
        }

        var bytes = catch File.readAllBytes(path) orelse Array!{u8}{}
        if bytes.count < #sizeof(BakeHeader)
        {
            return result
        }

        var header: BakeHeader
        Memory.copy(ref header, unwrap bytes.buffer, #sizeof(BakeHeader))
        let payload = bytes.toSlice()[#sizeof(BakeHeader) to]
        if header.magic != Magic or header.version != Version or header.kind != kind or header.key != key or
           header.payloadBytes != payload.count or header.payloadHash != Hash.xxHash64(payload)
        {
            return result
        }

        result.add(payload)
        .stats.reads += 1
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

        var header = BakeHeader{Magic, Version, kind, key, payload.count, Hash.xxHash64(payload)}
        var bytes: Array!{u8}
        bytes.reserve(#sizeof(BakeHeader) + payload.count)
        bytes.add(Swag.makeSlice(cast([*] const u8, ref header), #sizeof(BakeHeader)))
        bytes.add(payload)

        let path      = .path(kind, key)
        let temporary = Format.toString("%.%{X016}.tmp", path, Guid64.random().value)
        catch Directory.create(.directory, true)
        let written = catch File.writeAllBytes(temporary, bytes.toSlice()) orelse 0
        if written != bytes.count
        {
            catch File.delete(temporary)
            return
        }

        catch File.move(path, temporary)
        {
            catch File.delete(temporary)
            return
        }

        .stats.writes += 1
    }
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
