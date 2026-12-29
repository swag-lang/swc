#global public

using Core, Core.Math, Core.Errors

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
    compactSide: f32
    active:      bool
}

impl WorldPackWriter
{
    // Starts a world pack beside `path`, consuming the catalog bytes before returning.
    // Pass `compactCellSize` in (0, 64] meters to store compatible cells in 24 bytes per placement.
    // A compact cell requires positive uniform scale, a proper rotation, horizontal coordinates
    // within the cell and mesh indices up to 65,535. Other cells store full affine transforms.
    // Compact cells quantize X, Z and rotation and preserve elevation and scale as floats.
    // Fails when `glb` has an invalid mesh table, references external files, or uses inline data
    // that requires eager meshes or images. Also fails if the spool cannot be created or written.
    func create(path: string, glb: [..] const u8, compactCellSize: f32 = 0)->WorldPackWriter fail
    {
        if not Gltf.isGlb(glb)
        {
            fail InvalidFormatError{"a Prism world pack needs a GLB catalog"}
        }

        if not Math.isFinite(compactCellSize) or
           compactCellSize < 0 or
           compactCellSize > CompactCell.MaximumCellSize
        {
            fail BadParameterError{"the compact world pack cell size is out of range"}
        }

        var result: #returntype
        result.meshes      = try WorldPack.validateCatalog(glb, readMeshes: true)
        result.key         = Hash.xxHash64(glb)
        result.compactSide = compactCellSize
        result.writer      = try Streaming.Pack.SequentialWriter.create(path)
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
            let name = WorldPack.cellName(coordinate)
            try .writeCell(name.toString(), placements)
        }

        discard .coordinates.add(id)
    }

    private mtd writeCell(name: string, placements: [..] const StreamCellPlacement) fail
    {
        var records: Array!{CompactPlacement}
        if .compactSide
        {
            for placement in placements
            {
                var record: CompactPlacement
                if not CompactPlacement.encode(placement, .compactSide, ref record)
                {
                    break
                }

                records.add(record)
            }
        }

        if records.count == placements.count
        {
            let format     = CompactCell{side: .compactSide}
            let descriptor = Swag.makeSlice(cast([*] const u8, ref format), #sizeof(format))
            let bytes      = cast([..] const u8, records.toSlice())
            try .writer.add(WorldPack.CellKind, name, bytes, descriptor)
            .key = Hash.xxHash64(bytes, Hash.xxHash64(descriptor, Hash.xxHash64(name, .key)))
            return
        }

        let bytes = StreamCellPlacement.bytesOf(placements)
        try .writer.add(WorldPack.CellKind, name, bytes)
        .key = Hash.xxHash64(bytes, Hash.xxHash64(name, .key))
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
