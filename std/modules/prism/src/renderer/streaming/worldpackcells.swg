#global public

using Core

// Reads placement cells from one pack using a shared asynchronous source.
// Open it in place and keep the pack and reader at stable addresses until the reader is dropped.
// Call its methods from the thread that owns the requests. Other threads read and check the
// payloads. Register the returned placements with [[Prism.WorldStreaming.prefetchCell]].
#[Swag.NoCopy, Swag.Opaque]
struct WorldPackCellReader
{
    pack:      maybe *const WorldPack
    firstMesh: u32
    files:     Streaming.FileSource
    source:    Streaming.Pack.Source
    loader:    Streaming.Loader
}

impl WorldPackCellReader
{
    // Binds the reader to `pack` once. Pass the first mesh of the corresponding mount.
    mtd open(pack: *const WorldPack, firstMesh: u32 = 0)
        where .pack keeps pack
    {
        Swag.require(not .pack)
        .pack      = pack
        .firstMesh = firstMesh
        .files     = Streaming.FileSource.create()
        .source.openBorrowed(ref pack.index, pack.path.toString(), ref .files)
        .loader = Streaming.Loader.create({submitOnWorker: true}, "Prism World Cells", 2)
    }

    mtd opDrop()
    {
        .loader.abandon()
        .loader.stop()
    }

    // Queues a cell and returns its request. Higher priorities load first. Missing cells return
    // the zero request. A present cell with an invalid size or too many placements fails.
    mtd request(cell: WorldCell, priority: f32, maxPlacements: u32 = 1_000_000)->Streaming.Request fail
    {
        let pack     = unwrap .pack
        let name     = WorldPack.cellName(cell)
        let resource = pack.index.find(name.toString())
        if resource == Streaming.Pack.NoResource
        {
            return {}
        }

        let first  = .firstMesh
        let layout = try pack.placementLayout(resource, first, maxPlacements)
        let count  = layout.count
        let side   = layout.compactSide
        let bytes  = pack.index.resourceSize(resource)
        let meshes = pack.scene.meshes.count
        let decode = func|first, meshes, count, side|(context: *Streaming.DecodeContext) fail
        {
            if side
            {
                context.output.resizeUninitialized(count * #sizeof(StreamCellPlacement))
                let placements = Swag.makeSlice(cast([*] StreamCellPlacement, context.output.storage()), count)
                try WorldPack.decodeCompactPlacements(placements, context.input, side, meshes, first)
            }
            else
            {
                context.output.add(context.input)
                let placements = Swag.makeSlice(cast([*] StreamCellPlacement, context.output.storage()), count)
                try WorldPack.resolvePlacements(placements, meshes, first)
            }
        }

        return .loader.request({source: ref .source, resource: name.toString(), size: bytes, priority: priority, decode: decode})
    }

    // Appends newly finished requests in priority order, including failed reads.
    mtd pump(finished: *Array!{Streaming.Request})->void => .loader.pump(finished)

    // Consumes a request returned by [[Prism.WorldPackCellReader.pump]], returning owned
    // placements. Always releases the request. Fails when the payload could not be read or
    // validated, or when the request is no longer ready.
    mtd take(request: Streaming.Request)->Array!{StreamCellPlacement} fail
    {
        defer .loader.release(request)
        let state = .loader.state(request)
        if state == .Failed
        {
            fail Errors.InvalidFormatError{.loader.error(request)}
        }

        if state != .Ready
        {
            fail Errors.BadParameterError{"the world cell request is not ready"}
        }

        let bytes = .loader.data(request)
        var result: #returntype
        result.resize(bytes.count / #sizeof(StreamCellPlacement))
        Memory.copy(result.storage(), bytes.buffer, bytes.count)
        return result
    }

    // Releases a queued or completed request and discards any result.
    mtd cancel(request: Streaming.Request)->void => .loader.release(request)
}
