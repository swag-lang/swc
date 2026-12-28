#global public

using Core, Core.Errors

// Writes a [[Prism.WorldPack]] while keeping only the index and a chunk in memory.
//
// Create the writer with a shared catalog, add cells as they are cooked, and publish once.
// The writer borrows each cell for its add call. Drop it to abandon the cook and clean up
// its staging file. Use it from one cooking thread.
#[Swag.NoCopy, Swag.Opaque]
struct WorldPackWriter
{
    writer:      Streaming.Pack.SequentialWriter
    coordinates: HashSet!{u64}
    meshes:      u64
    key:         u64
    active:      bool
}

impl WorldPackWriter
{
    // Starts a world pack beside `path`, consuming the catalog bytes before returning.
    // Fails when `glb` has no valid mesh table or when the spool cannot be created or written.
    func create(path: string, glb: [..] const u8)->WorldPackWriter fail
    {
        if not Gltf.isGlb(glb)
        {
            fail InvalidFormatError{"a Prism world pack needs a GLB catalog"}
        }

        var result: #returntype
        result.meshes = try WorldPack.catalogMeshCount(glb)
        result.key    = Hash.xxHash64(glb)
        result.writer = try Streaming.Pack.SequentialWriter.create(path)
        try result.writer.add(0, WorldPack.Resource, glb)
        result.active = true
        return result
    }

    // Adds one cell in cook order. Coordinates must be unique, even for empty cells.
    // Fails if a placement references an invalid mesh or its transform is not finite and affine.
    // A spool write failure invalidates the writer and leaves the published path untouched.
    mtd add(coordinate: WorldCell, placements: [..] const StreamCellPlacement) fail
    {
        let id = coordinate.id()
        if not .active or .coordinates.contains(id)
        {
            fail BadParameterError{"the world pack writer is closed or already has this cell"}
        }

        for placement in placements where not WorldPack.validPlacement(placement, .meshes)
        {
            fail BadParameterError{"a world pack cell has an unknown mesh or an invalid transform"}
        }

        if placements.count
        {
            let name  = WorldPack.cellName(coordinate)
            let bytes = StreamCellPlacement.bytesOf(placements)
            try .writer.add(WorldPack.CellKind, name.toString(), bytes)
            .key = Hash.xxHash64(bytes, Hash.xxHash64(name.toSlice(), .key))
        }

        discard .coordinates.add(id)
    }

    // Closes the cook and atomically replaces the target with the completed pack.
    // A publication failure leaves the previous target available.
    mtd publish() fail
    {
        if not .active
        {
            fail BadParameterError{"the world pack writer is closed"}
        }

        try .writer.publish(WorldPack.Producer, .key)
        .active = false
    }
}
