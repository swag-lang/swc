#global public

using Core, Core.Math

// A mesh placement supplied by the engine for a streamed world cell.
struct StreamCellPlacement
{
    public
    {
        mesh:      u32           // Mesh index in the scene uploaded to the renderer.
        transform: Matrix4x4     // Mesh-local to world transform.
    }
}

// Stable renderer mesh indices assigned when a catalog is mounted.
struct WorldPackMount
{
    public
    {
        firstMesh: u32     // Add a pack-local mesh index to this base for a cell placement.
        meshCount: u32     // Number of consecutive mesh indices in the mount.
    }
}

private struct WorldPackArguments
{
    path: String
}

private struct StreamCell
{
    placements: Array!{StreamCellPlacement}
    instances:  Array!{InstanceHandle}
    meshes:     Array!{u32}
    images:     Array!{u32}
    visible:    bool
}

// Prefetches, places and unloads cells of a world using a single renderer resource catalog.
//
// The engine chooses cells from its spatial index and supplies placements by mesh index. A cell
// holds each mesh and each streamed image its materials read once, even when repeated across
// placements. Prefetched cells hold resources without adding instances. Resources shared by
// several cells stay active until the last cell leaves.
//
// Use one controller per [[Prism.Renderer]] created with
// [[Prism.RendererOptions.streamOnUpload]] disabled. The renderer and [[Prism.RenderWorld]]
// must outlive the controller and use the same scene catalog for its lifetime. Clear or drop
// the controller before replacing that catalog. Call from the renderer's thread between frames.
#[Swag.NoCopy, Swag.Opaque]
struct WorldStreaming
{
    renderer:  maybe *Renderer
    world:     maybe *RenderWorld
    cells:     HashTable!{u64, StreamCell}
    meshRefs:  Array!{u64}
    imageRefs: Array!{u64}
}

impl WorldStreaming
{
    // Mounts a pack file and returns its [[Prism.WorldPackMount]].
    const MountPack = Commands.Spec{
        name: "prism.worldStreaming.mountPack",
        title: "Mount World Pack",
        description: "Open and mount a world pack without prefetching its cells.",
        argumentHelp: "Pass --path with the path to the world pack file.",
        argumentRequired: true}

    // Reads a snapshot of [[Prism.VulkanDeviceStats]] for the renderer's device.
    const MemoryStats = Commands.Spec{
        name: "prism.worldStreaming.memoryStats",
        title: "World Streaming Memory",
        description: "Read device memory commitments, pending retirement, the peak and budget denials in bytes or allocation counts."}

    // Creates a controller for an uploaded renderer and its extracted world.
    //
    // Fails with `BadParameterError` when the renderer starts its streams at upload or the
    // resource catalogs are uninitialized or have different mesh layouts.
    func create(renderer: *Renderer, world: *RenderWorld)->WorldStreaming fail
    {
        if renderer.streamOnUpload or
           renderer.meshFirst.isEmpty() or
           renderer.meshFirst.toSlice() != world.meshFirst.toSlice()
        {
            fail Errors.BadParameterError{"world streaming needs a matching catalog with explicit streaming activation"}
        }

        var result = WorldStreaming{renderer, world}
        result.meshRefs.resize(world.meshBoxes.count)
        if let images = renderer.imageStreaming
        {
            result.imageRefs.resize(images.images.count)
        }

        return result
    }

    // Releases the registered cells and their instances when the controller is dropped.
    mtd opDrop() => .clear()

    // Registers the pack and memory commands for this controller.
    //
    // Run commands between frames on the renderer's thread. Keep this controller at its
    // original address until the target is removed. See [[Core.Commands.Catalog.add]]
    // for registration errors.
    mtd registerCommands(catalog: *Commands.Catalog, target, label: string) fail
    {
        let renderer = unwrap .renderer
        let hasStats = renderer.device is VulkanDevice
        let bindings: [2] Commands.Binding = [
            {spec: MountPack, invoke: func|cells = me|(_, arguments, receive) fail
                {
                    var input: WorldPackArguments
                    discard try CommandLine.parse(ref input, arguments)
                    if input.path.isEmpty()
                    {
                        fail Errors.BadParameterError{"Mounting a world pack requires its path"}
                    }

                    let pack  = try WorldPack.open(input.path.toString())
                    let mount = try cells.mountPack(ref pack)
                    if receive
                    {
                        try receive(mount)
                    }
                }},
            {spec: MemoryStats, disabled: not hasStats, reason: hasStats ? "" : "Device memory statistics are unavailable",
             invoke: func|renderer|(name, arguments, receive) fail
             {
                 try requireNoArguments(name, arguments)
                 if not receive
                 {
                     return
                 }

                 if renderer.device is VulkanDevice as vulkan
                 {
                     let device: *VulkanDevice = vulkan
                     try receive(device.stats())
                 }
             }}]
        try catalog.add(target, label, bindings)
    }

    // Appends the catalog of `pack` without changing the indices of existing assets or cells.
    //
    // Call between frames after opening the pack on a loading thread. Mounting copies catalog
    // metadata and prepares its sampler and placeholder descriptors. Geometry and image reads
    // start when a cell referencing them is prefetched. The pack object can be dropped after
    // this call. Its file must remain available until the renderer's catalog is released.
    mtd mountPack(pack: *const WorldPack)->WorldPackMount fail
    {
        let renderer = unwrap .renderer
        let world    = unwrap .world
        let first    = cast(u32, world.meshBoxes.count)
        try renderer.mountWorldPack(pack)
        world.appendMeshCatalog(ref pack.scene)
        .meshRefs.resize(world.meshBoxes.count)
        if let images = renderer.imageStreaming
        {
            .imageRefs.resize(images.images.count)
        }

        return {first, cast(u32, pack.scene.meshes.count)}
    }

    // Registers `id`, copies its placements and requests their file-backed resources.
    //
    // Fails with `BadParameterError` when `id` is registered or a placement names an unknown
    // mesh. Loads progress as the renderer renders. Call [[Prism.WorldStreaming.setVisible]]
    // to place the instances and [[Prism.WorldStreaming.remove]] to release the cell.
    mtd prefetch(id: u64, placements: [..] const StreamCellPlacement) fail
    {
        if .cells.contains(id)
        {
            fail Errors.BadParameterError{"the streaming cell is already registered"}
        }

        let renderer = unwrap .renderer
        var cell:   StreamCell
        var meshes: HashSet!{u32}
        var images: HashSet!{u32}
        for placement in placements
        {
            let mesh = placement.mesh
            if mesh >= .meshRefs.count
            {
                fail Errors.BadParameterError{"a streaming cell places an unknown mesh"}
            }

            if meshes.contains(mesh)
            {
                continue
            }

            discard meshes.add(mesh)
            cell.meshes.add(mesh)
            if let streaming = renderer.imageStreaming
            {
                for primitive in renderer.meshFirst[mesh] until renderer.meshFirst[mesh + 1]
                {
                    let material = renderer.primitives[primitive].material
                    if material + 1 >= streaming.useFirst.count
                    {
                        continue
                    }

                    for index in streaming.useFirst[material] until streaming.useFirst[material + 1]
                    {
                        let image = streaming.uses[index].image
                        if not images.contains(image)
                        {
                            discard images.add(image)
                            cell.images.add(image)
                        }
                    }
                }
            }
        }

        cell.placements.add(placements)
        for mesh in cell.meshes
        {
            .meshRefs[mesh] += 1
            if .meshRefs[mesh] == 1
            {
                renderer.setMeshStreamingActive(mesh, true)
            }
        }

        for image in cell.images
        {
            .imageRefs[image] += 1
            if .imageRefs[image] == 1
            {
                renderer.setImageStreamingActive(image, true)
            }
        }

        discard .cells.add(id, #move cell)
    }

    // Reports whether `id` is registered, including hidden cells and pending loads.
    mtd const contains(id: u64)->bool => .cells.contains(id)

    // Reports whether `id` has drawable geometry and at least the first data of every image.
    //
    // Unknown cells, pending reads and failed resources return false. Visibility is independent
    // of readiness, so the engine may display partially loaded cells with fallbacks.
    mtd const isReady(id: u64)->bool
    {
        let found = .cells.tryFind(id)
        if not found
        {
            return false
        }

        let renderer = unwrap .renderer
        if let streaming = renderer.meshStreaming
        {
            for mesh in found.value.meshes
            {
                for index in renderer.streamedPrimitivesOf(mesh) where index != MeshStreaming.NotStreamed
                {
                    let primitive = streaming.meshes[index].primitive
                    if not renderer.primitives[primitive].indexCount
                    {
                        return false
                    }
                }
            }
        }

        if let streaming = renderer.imageStreaming
        {
            for image in found.value.images where not streaming.images[image].residentBytes
            {
                return false
            }
        }

        return true
    }

    // Places or takes out the instances of `id`, keeping its resources requested.
    //
    // Returns whether `id` is registered. Setting the same visibility again is idempotent.
    #[Swag.Discardable]
    mtd setVisible(id: u64, visible: bool)->bool
    {
        let found = .cells.tryFind(id)
        if not found
        {
            return false
        }

        let cell = ref found.value
        if visible and not cell.visible
        {
            let world = unwrap .world
            for placement in cell.placements
            {
                cell.instances.add(world.add(placement.mesh, placement.transform))
            }

            cell.visible = true
        }
        else if not visible and cell.visible
        {
            .hide(cell)
        }

        return true
    }

    // Releases `id` and its instances, returning whether it was registered.
    #[Swag.Discardable]
    mtd remove(id: u64)->bool
    {
        let found = .cells.tryFind(id)
        if not found
        {
            return false
        }

        .releaseCell(ref found.value)
        .cells.remove(id)
        return true
    }

    // Releases every registered cell. The same controller can prefetch new cells afterwards.
    mtd clear()
    {
        for ref id, cell in .cells
        {
            discard deref id
            .releaseCell(cell)
        }

        .cells.clear()
    }

    private mtd hide(cell: *StreamCell)
    {
        let world = unwrap .world
        for instance in cell.instances where world.contains(instance)
        {
            world.remove(instance)
        }

        cell.instances.clear()
        cell.visible = false
    }

    private mtd releaseCell(cell: *StreamCell)
    {
        .hide(cell)
        let renderer = unwrap .renderer
        for mesh in cell.meshes
        {
            .meshRefs[mesh] -= 1
            if .meshRefs[mesh] == 0
            {
                renderer.setMeshStreamingActive(mesh, false)
            }
        }

        for image in cell.images
        {
            .imageRefs[image] -= 1
            if .imageRefs[image] == 0
            {
                renderer.setImageStreamingActive(image, false)
            }
        }
    }
}
