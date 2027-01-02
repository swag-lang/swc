#global if #os == Swag.TargetOs.Windows
#global private
#global #[Swag.StrictSafety]

using Core

// Only the large open file that explains what was read is reported, and only for a slow opening.
#test
{
    let root = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("gpu-driver-cache-%", Guid128.random()))
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)
    let name    = "7a2eed5effeace50d00ad2f3f06efc3c2b44866b96c922bf60f07816f1ad669f"
    let path    = Path.combine(root, name)
    let foreign = Path.combine(root, "0000000000000000000000000000000000000000000000000000000000000000")
    let size    = DriverShaderCache.MinSize + 5
    var bytes: Array!{u8}
    bytes.resize(size)
    discard expect File.writeAllBytes(foreign, bytes.toSlice())
    Swag.require(not DriverShaderCache.find(root, 2000, size).isValid())

    for c, index in cast([..] const u8, "INSC")
    {
        bytes[index] = c
    }

    discard expect File.writeAllBytes(path, bytes.toSlice())
    Swag.require(not DriverShaderCache.find(root, 2000, size).isValid())

    let twin = Path.combine(root, "1111111111111111111111111111111111111111111111111111111111111111")
    discard expect File.writeAllBytes(twin, bytes.toSlice())
    var held = expect File.open(path, .Open, .Read, .Read)
    Swag.require(not DriverShaderCache.find(root, 100, size).isValid())
    Swag.require(not DriverShaderCache.find(root, 2000, size - 1).isValid())
    Swag.require(not DriverShaderCache.find(root, 2000, size + DriverShaderCache.ReadSlack + 1).isValid())
    let found = DriverShaderCache.find(root, 2000, size + 1000)
    Swag.require(found.size == size and Path.equals(found.path, path))

    // Another open cache of that size leaves a doubt.
    var other = expect File.open(twin, .Open, .Read, .Read)
    Swag.require(not DriverShaderCache.find(root, 2000, size + 1000).isValid())
    other.close()
    held.close()

    // The request names the file once, and removes nothing else.
    let request = Path.combine(root, "note", "request.txt")
    expect found.scheduleRemoval(request)

    // While a program holds the cache, the request waits for a later start.
    var busy = expect File.open(path, .Open, .Read, .Read)
    Swag.require(not DriverShaderCache.removeNoted(request, root, 30_ms) and File.exists(path) and File.exists(request))
    busy.close()
    Swag.require(File.exists(path) and DriverShaderCache.removeNoted(request, root))
    Swag.require(not File.exists(path) and not File.exists(request) and File.exists(foreign) and File.exists(twin))
    Swag.require(not DriverShaderCache.removeNoted(request, root))
    for name in [Path.fileName(foreign) orelse "", "../gpu.txt", ""]
    {
        discard expect File.writeAllText(request, name)
        Swag.require(not DriverShaderCache.removeNoted(request, root) and File.exists(foreign))
    }
}
