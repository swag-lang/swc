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

#assert(#sizeof(StreamCellPlacement) == #sizeof(u32) + 16 * #sizeof(f32))

internal impl StreamCellPlacement
{
    // The cell and HLOD packs store these fixed-width little-endian records.
    func bytesOf(placements: [..] const StreamCellPlacement)->[..] const u8
    {
        return Swag.makeSlice(cast([*] const u8, placements.buffer), placements.count * #sizeof(StreamCellPlacement))
    }

    mtd const translated(offset: Vector3)->Matrix4x4
    {
        var result = .transform
        result.m[3, 0] += offset.x
        result.m[3, 2] += offset.z
        return result
    }
}

// Chooses which texture failures can use placeholders when a world cell is otherwise ready.
enum WorldCellReadiness
{
    Strict     // Every image used by the cell has resident data.
    SecondaryTextureFallbacks     // Failed normal, metallic-roughness and occlusion maps may use placeholders.
}

// Work remaining in this frame for cell activation and optional transition pipeline preparation.
struct WorldCellActivationBudget
{
    public
    {
        placements:   u64 = Swag.U64.Max     // Maximum number of placements still to prepare, which the time alone bounds by default. Zero stops preparation.
        microseconds: u64 = 1000     // Soft time remaining. Zero stops new preparation.
    }
}

// Result of the `prism.world.cell.detail.advance` command after one transition step.
struct WorldCellDetailProgress
{
    public
    {
        complete:              bool     // The requested representation has taken over.
        proxyVisible:          bool     // The proxy is currently placed in the world.
        visibleChildren:       u64      // Children currently placed in the world.
        totalChildren:         u64      // Children in this transition.
        remainingMicroseconds: u64      // Unspent soft preparation time.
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

// Additional catalog entries guaranteed by [[Prism.WorldStreaming.ReserveHlod]].
struct HlodReservation
{
    public
    {
        meshes:     u32     // Additional meshes.
        primitives: u32     // Additional primitive descriptors across those meshes.
    }
}

private var g_MountId: u64 = 1

// Arguments of [[Prism.WorldStreaming.MountPack]].
struct WorldPackArguments
{
    public
    {
        path: String     // Path of the world pack file.
    }
}

private struct DetailFade
{
    children: Array!{u64}
    share:    f32
}

private struct CellImage
{
    index:    u32
    required: bool
}

// Opt-in breakdown of the pipeline checks for one cell transition.
private struct CellPipelineTrace
{
    resolveTicks: u64
    readyTicks:   u64
    primitives:   u64
    cacheEntries: u64
}

private struct StreamCell
{
    placements: Array!{StreamCellPlacement}
    instances:  Array!{InstanceHandle}
    prepared:   Array!{PreparedStreamPlacement}
    preparedWindRevision: u64
    pipelineMesh:      u32     // Next cell mesh whose transition variants have not been requested.
    pipelinePrimitive: u32     // Offset within that mesh.
    pipelineMode:      u8      // Zero before preparation; otherwise fade and G-buffer state.
    pipelinePrepared:  bool
    terrainAnchorBase: Array!{f32}
    terrainAnchorStamp: [4] u64
    terrainAnchorOwner: u64
    meshes:     Array!{u32}
    images:     Array!{CellImage}
    visible:    bool
    onGrid:     bool
    coordinate: WorldCell
    fading:     bool
    handoff:    bool
    fadeProxy:  u64
    windMoved:  bool
}

private impl StreamCell
{
    mtd const offset(origin: WorldCell, size: u32)->Vector3
    {
        if not .onGrid
        {
            return {}
        }

        // Subtract before converting to the renderer's precision. Adjacent columns can
        // otherwise become indistinguishable long before reaching the edge of the grid.
        let dx = cast(s64, .coordinate.x) - cast(s64, origin.x)
        let dz = cast(s64, .coordinate.z) - cast(s64, origin.z)
        return {cast(f32, dx) * cast(f32, size), 0, cast(f32, dz) * cast(f32, size)}
    }
}

// Prefetches, places and unloads cells of a world using a single renderer resource catalog.
//
// The engine chooses cells from its spatial index and supplies placements by mesh index. A cell
// holds each mesh and each streamed image its materials read once, even when repeated across
// placements. Prefetched cells hold resources without adding instances. A mesh or image
// stays active while any cell of the renderer references it or the renderer requests it
// directly through [[Prism.Renderer.setMeshStreamingActive]] or
// [[Prism.Renderer.setImageStreamingActive]].
//
// Use a [[Prism.Renderer]] created with [[Prism.RendererOptions.streamOnUpload]] disabled.
// The renderer and each controller's [[Prism.RenderWorld]] must use the same scene catalog
// and outlive the controller. Clear or drop every controller before replacing that catalog.
// Call from the renderer's thread between frames.
#[Swag.NoCopy, Swag.Opaque]
struct WorldStreaming
{
    renderer:      maybe *Renderer
    world:         maybe *RenderWorld
    mountId:       u64
    cells:         HashTable!{u64, StreamCell}
    fades:         HashTable!{u64, DetailFade}
    origin:        WorldCell
    cellSize:      u32 = 1
    windResponses: HashTable!{u32, f32}
    traceThresholdUs: u64     // Optional slow-transition diagnostic; zero leaves it disabled.
}

private struct AdvanceCellDetailArguments
{
    proxy:          u64
    children:       Array!{u64}
    detailed:       bool
    elapsedSeconds: f32
    durationSeconds: f32 = 0.25
    readiness:      WorldCellReadiness = .SecondaryTextureFallbacks
    microseconds:   u64 = 1000
}

private const AdvanceCellDetail = Commands.Spec{
    name: "prism.world.cell.detail.advance",
    title: "Advance Cell Detail",
    description: "Advance a cell replacement while sharing a pipeline preparation time budget",
    argumentHelp: "Pass proxy:, children:, detailed: and elapsedSeconds:; optionally durationSeconds:, readiness: and microseconds:",
    argumentType: AdvanceCellDetailArguments,
    argumentRequired: true}

private struct SetWindArguments
{
    x, y, z:        f32
    gustSpeed:      f32
    gustPeriod:     f32 = 6
    gustWavelength: f32 = 24
}

private struct SetMeshWindArguments
{
    mesh:        u32
    branchBend:  f32
    leafFlutter: f32
}

private struct MeshWindArguments
{
    mesh: u32
}

private struct PrepareCellActivationArguments
{
    cell:         u64
    placements:   u64 = Swag.U64.Max
    microseconds: u64 = 1000
}

private const PrepareCellActivation = Commands.Spec{
    name: "prism.world.cell.activation.prepare",
    title: "Prepare Cell Activation",
    description: "Prepare instance transforms and bounds for a hidden cell",
    argumentHelp: "Pass cell: as the cell ID and optionally placements: and microseconds: as the work limits",
    argumentType: PrepareCellActivationArguments,
    argumentRequired: true}

private const SetMeshWindCommand = Commands.Spec{
    name: "prism.world.wind.mesh.set",
    title: "Set Mesh Wind",
    description: "Set the GPU vertex wind response of a catalog mesh",
    argumentHelp: "Pass mesh: as the catalog index and branchBend: and leafFlutter: as peak offsets in mesh units",
    argumentType: SetMeshWindArguments,
    argumentRequired: true}

private const MeshWindCommand = Commands.Spec{
    name: "prism.world.wind.mesh.get",
    title: "Read Mesh Wind",
    description: "Read the branch bend and leaf flutter of a catalog mesh",
    argumentHelp: "Pass mesh: as the catalog index",
    argumentType: MeshWindArguments,
    argumentRequired: true}

private struct SampleWindArguments
{
    x, y, z: f64
    seconds: f64
}

private const SetWindCommand = Commands.Spec{
    name: "prism.world.wind.set",
    title: "Set World Wind",
    description: "Set the mean air velocity and travelling gusts of the streamed world.",
    argumentHelp: "Pass x:, y:, z: and gustSpeed: in meters per second, gustPeriod: in seconds and gustWavelength: in meters.",
    argumentType: SetWindArguments,
    argumentRequired: true}

private const SampleWindCommand = Commands.Spec{
    name: "prism.world.wind.sample",
    title: "Sample World Wind",
    description: "Read wind velocity at an absolute world position and simulation time.",
    argumentHelp: "Pass world x:, y:, z: in meters and seconds: on the simulation clock.",
    argumentType: SampleWindArguments,
    argumentRequired: true}

private struct HandoffPriorityArguments
{
    cell:    u64
    enabled: bool
}

impl WorldStreaming
{
    // Mounts a pack file and returns its [[Prism.WorldPackMount]].
    const MountPack = Commands.Spec{
        name: "prism.worldStreaming.mountPack",
        title: "Mount World Pack",
        description: "Open and mount a world pack without prefetching its cells.",
        argumentHelp: "Pass path: with the path to the world pack file.",
        argumentType: WorldPackArguments,
        argumentRequired: true}

    // Reserves space for future mounts and returns the accepted [[Prism.HlodReservation]].
    const ReserveHlod = Commands.Spec{
        name: "prism.worldStreaming.reserveHlod",
        title: "Reserve HLOD Catalog Space",
        description: "Grow the catalog ahead of time without registering meshes.",
        argumentHelp: "Pass meshes: and primitives: with additional positive entry counts.",
        argumentType: HlodReservation,
        argumentRequired: true}

    // Marks a registered cell as an imminent replacement.
    const HandoffPriority = Commands.Spec{
        name: "prism.worldStreaming.cell.handoffPriority.set",
        title: "Set Cell Handoff Priority",
        description: "Prioritize the first drawable geometry and textures of a hidden cell before a handoff.",
        argumentHelp: "Pass cell: with the registered ID and enabled: with the desired state.",
        argumentType: HandoffPriorityArguments,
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
        where ends renderer
    {
        if renderer.streamOnUpload or
           renderer.meshFirst.isEmpty() or
           renderer.meshFirst.toSlice() != world.meshFirst.toSlice()
        {
            fail Errors.BadParameterError{"world streaming needs a matching catalog with explicit streaming activation"}
        }

        renderer.resizeCellAssetRefs()
        var result = WorldStreaming{renderer, world, Atomic.add(ref g_MountId, 1)}
        result.traceThresholdUs = catch StrConv.toU64(Env.variable("SWAG_PRISM_WORLD_TRACE_US")) orelse 0
        return #move result
    }

    // Emits only operations that exceed the opt-in threshold. The trace itself costs time.
    private mtd traceSlow(stage: string, id, start: u64, publicationTicks: u64 = 0)
    {
        let elapsed = Gpu.monotonicTicksToNanoseconds(Time.monotonicTicks() - start) / 1000
        if elapsed >= .traceThresholdUs
        {
            var grid = false
            var coordinate: WorldCell
            if let found = .cells.tryFind(id)
            {
                grid = found.value.onGrid
                coordinate = found.value.coordinate
            }
            Console.printf("world-streaming-slow stage=% cell=% grid=% x=% z=% elapsed_us=% publication_us=%\n",
                           stage, id, grid, coordinate.x, coordinate.z, elapsed,
                           Gpu.monotonicTicksToNanoseconds(publicationTicks) / 1000)
        }
    }

    // Releases the registered cells and their instances when the controller is dropped.
    mtd opDrop()->void => .clear()

    // Registers pack, HLOD, cell, memory and world wind commands for this controller.
    //
    // Run commands between frames on the renderer's thread. Keep this controller at its
    // original address until the target is removed. See [[Core.Commands.Catalog.add]]
    // for registration errors.
    mtd registerCommands(catalog: *Commands.Catalog, target, label: string) fail
        where ends catalog
    {
        let renderer = unwrap .renderer
        let hasStats = renderer.device is VulkanDevice
        let world    = unwrap .world
        let bindings: [10] Commands.Binding = [
            {spec: SetMeshWindCommand, invoke: func|world|(_, arguments, receive) fail
                {
                    var input: SetMeshWindArguments
                    discard try Commands.parse(ref input, arguments)
                    try world.setMeshWind(input.mesh, {input.branchBend, input.leafFlutter})
                    if receive
                    {
                        try receive(world.meshWindResponse(input.mesh))
                    }
                }},
            {spec: MeshWindCommand, invoke: func|world|(_, arguments, receive) fail
                {
                    var input: MeshWindArguments
                    discard try Commands.parse(ref input, arguments)
                    if receive
                    {
                        try receive(world.meshWindResponse(input.mesh))
                    }
                }},
            {spec: SetWindCommand, invoke: func|world|(_, arguments, receive) fail
                {
                    var input: SetWindArguments
                    discard try Commands.parse(ref input, arguments)
                    try world.setWind({{input.x, input.y, input.z}, input.gustSpeed,
                                       input.gustPeriod, input.gustWavelength})
                    if receive
                    {
                        try receive(world.wind())
                    }
                }},
            {spec: SampleWindCommand, invoke: func|world|(_, arguments, receive) fail
                {
                    var input: SampleWindArguments
                    discard try Commands.parse(ref input, arguments)
                    let field    = world.wind()
                    let velocity = try field.sample(input.x, input.y, input.z, input.seconds)
                    if receive
                    {
                        try receive(velocity)
                    }
                }},
            {spec: MountPack, invoke: func|cells = me|(_, arguments, receive) fail
                {
                    var input: WorldPackArguments
                    discard try Commands.parse(ref input, arguments)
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
            {spec: ReserveHlod, invoke: func|cells = me|(_, arguments, receive) fail
                {
                    var input: HlodReservation
                    discard try Commands.parse(ref input, arguments)
                    try cells.reserveHlod(input.meshes, input.primitives)
                    if receive
                    {
                        try receive(input)
                    }
                }},
            {spec: HandoffPriority, invoke: func|cells = me|(_, arguments, receive) fail
                {
                    var input: HandoffPriorityArguments
                    discard try Commands.parse(ref input, arguments)
                    if not cells.setHandoffPriority(input.cell, input.enabled)
                    {
                        fail Errors.BadParameterError{"the handoff cell is not registered"}
                    }

                    if receive
                    {
                        try receive(input)
                    }
                }},
            {spec: PrepareCellActivation, invoke: func|cells = me|(_, arguments, receive) fail
                {
                    var input: PrepareCellActivationArguments
                    discard try Commands.parse(ref input, arguments)
                    if not cells.contains(input.cell)
                    {
                        fail Errors.BadParameterError{"the activation cell is not registered"}
                    }

                    var budget = WorldCellActivationBudget{input.placements, input.microseconds}
                    let ready  = cells.prepareActivation(input.cell, ref budget)
                    if receive
                    {
                        try receive(ready)
                    }
                }},
            {spec: AdvanceCellDetail, invoke: func|cells = me|(_, arguments, receive) fail
                {
                    var input: AdvanceCellDetailArguments
                    let parsed = try Commands.parse(ref input, arguments)
                    if not parsed.isSet(ref input.proxy) or not parsed.isSet(ref input.detailed) or
                       not parsed.isSet(ref input.elapsedSeconds) or input.children.isEmpty() or
                       not cells.contains(input.proxy) or input.elapsedSeconds < 0 or input.durationSeconds < 0 or
                       not Math.isFinite(input.elapsedSeconds) or not Math.isFinite(input.durationSeconds)
                    {
                        fail Errors.BadParameterError{"The cell transition needs a registered proxy, children and nonnegative finite times"}
                    }
                    var unique: HashSet!{u64}
                    for child in input.children
                    {
                        if child == input.proxy or not cells.contains(child) or unique.contains(child)
                        {
                            fail Errors.BadParameterError{"Each transition child must be registered, distinct and different from the proxy"}
                        }
                        discard unique.add(child)
                    }
                    var budget = WorldCellActivationBudget{microseconds: input.microseconds}
                    var result: WorldCellDetailProgress
                    result.complete = cells.advanceDetail(input.proxy, input.children.toSlice(), input.detailed,
                                                          input.elapsedSeconds, input.durationSeconds, input.readiness, ref budget)
                    if receive
                    {
                        result.proxyVisible = cells.isVisible(input.proxy)
                        result.totalChildren = input.children.count
                        for child in input.children where cells.isVisible(child)
                        {
                            result.visibleChildren += 1
                        }
                        result.remainingMicroseconds = budget.microseconds
                        try receive(result)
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
        where ends any Renderer.cellImageRefs
        where ends any Renderer.cellMeshRefs
    {
        let renderer = unwrap .renderer
        let world    = unwrap .world
        let first    = cast(u32, world.meshBoxes.count)
        try renderer.mountWorldPack(pack)
        world.appendMeshCatalog(ref pack.scene)
        renderer.resizeCellAssetRefs()

        return {first, cast(u32, pack.scene.meshes.count)}
    }

    // Sets the grid cell at the local origin and the cell width in meters.
    //
    // The default is cell (0, 0) with one-meter cells. Zero width fails with
    // `BadParameterError`. A change waits for submitted frames and resets view histories.
    // Visible grid instances keep their handles and resources. Hidden ones use the new
    // origin when shown. Placements registered with [[Prism.WorldStreaming.prefetch]]
    // stay in render space. Move cameras, lights and other objects separately.
    //
    // Use `preserveExposure` for a coordinate shift with the same physical camera positions.
    // The meter and its adaptation clock carry over. Spatial histories restart with the new grid.
    // Call [[Prism.Renderer.resetView]] for a view that also makes a camera cut.
    mtd setGridOrigin(origin: WorldCell, cellSize: u32, preserveExposure = false) fail
    {
        if not cellSize
        {
            fail Errors.BadParameterError{"the grid cell width must be positive"}
        }

        if not .matchesGridOrigin(origin, cellSize)
        {
            .prepareGridRebase(preserveExposure)
            if .applyGridOrigin(origin, cellSize)
            {
                (unwrap .world).notePlacementChange(depthChanged: true)
            }
        }
    }

    internal mtd const matchesGridOrigin(origin: WorldCell, cellSize: u32)->bool
        => .origin.id() == origin.id() and .cellSize == cellSize

    // Joins frame preparation and resets each view's histories once before a shared rebase.
    internal mtd const prepareGridRebase(preserveExposure: bool)
    {
        let renderer = unwrap .renderer
        renderer.finishFrames()
        renderer.viewState.restart(preserveExposure)
        for slot in renderer.views where slot.state
        {
            slot.state.restart(preserveExposure)
        }
    }

    // Applies a preflighted grid change and reports whether any placement moved.
    internal mtd applyGridOrigin(origin: WorldCell, cellSize: u32)->bool
    {
        .origin   = origin
        .cellSize = cellSize
        let world = unwrap .world
        world.setWindOrigin(cast(f64, origin.x) * cellSize, cast(f64, origin.z) * cellSize)
        let batch = .cells.count > 1 and world.instanceCount() >= StreamGridParallelMin
        var moves: Array!{StreamPlacementMove}
        var changed = false
        for ref id, cell in .cells
        {
            discard deref id
            if not cell.onGrid
            {
                continue
            }

            cell.prepared.free()
            if not cell.visible
            {
                continue
            }

            let move = StreamPlacementMove{placements: cell.placements.toSlice(), handles: cell.instances.toSlice(), offset: cell.offset(origin, cellSize)}
            if batch
            {
                moves.add(move)
            }
            else
            {
                changed = world.moveStreamPlacements(move.placements, move.handles, move.offset) or changed
            }
        }

        return batch ? world.moveStreamGrid(moves.toSlice()) : changed
    }

    // Prefetches placements relative to the lower X and Z boundaries of a grid cell.
    //
    // Uses [[Prism.WorldCell.id]] as the key for all subsequent operations. The copied
    // transforms stay cell-local across [[Prism.WorldStreaming.setGridOrigin]] calls.
    // Registration and errors follow [[Prism.WorldStreaming.prefetch]].
    mtd prefetchCell(coordinate: WorldCell, placements: [..] const StreamCellPlacement) fail
    {
        try .registerCell(coordinate.id(), placements, true, coordinate)
    }

    // Takes ownership of a loaded cell's placements after validating its mesh references.
    mtd prefetchCell(coordinate: WorldCell, placements: #move Array!{StreamCellPlacement}) fail
    {
        try .registerCell(coordinate.id(), placements.toSlice(), true, coordinate, ref placements)
    }

    // Prefetches another representation at the same grid coordinate under a caller-supplied
    // cell ID. Use distinct IDs to keep proxy and detail ready for a switch or crossfade.
    mtd prefetchCell(id: u64, coordinate: WorldCell, placements: #move Array!{StreamCellPlacement}) fail
    {
        try .registerCell(id, placements.toSlice(), true, coordinate, ref placements)
    }

    // Registers `id`, copies its placements and requests their file-backed resources.
    //
    // Fails with `BadParameterError` when `id` is registered or a placement names an unknown
    // mesh. Loads progress as the renderer renders. Call [[Prism.WorldStreaming.setVisible]]
    // to place the instances and [[Prism.WorldStreaming.remove]] to release the cell.
    mtd prefetch(id: u64, placements: [..] const StreamCellPlacement) fail
    {
        try .registerCell(id, placements, false, {})
    }

    private mtd registerCell(id: u64, placements: [..] const StreamCellPlacement, onGrid: bool, coordinate: WorldCell, owned: maybe *Array!{StreamCellPlacement} = null) fail
    {
        // The first distinct resource already has a slot in the cell. Keep just the
        // others in the set so single-asset cells need no temporary hash allocation.
        func addUnique(items: *Array!{u32}, others: *HashSet!{u32}, index: u32)->bool
        {
            if items.count
            {
                if items[0] == index
                {
                    return false
                }

                let count = others.count
                discard others.add(index)
                if others.count == count
                {
                    return false
                }
            }

            items.add(index)
            return true
        }

        if .cells.contains(id)
        {
            fail Errors.BadParameterError{"the streaming cell is already registered"}
        }

        let renderer = unwrap .renderer
        let world    = unwrap .world
        var cell     = StreamCell{onGrid: onGrid, coordinate: coordinate}
        var meshes: HashSet!{u32}
        var images: HashTable!{u32, u32}
        for placement in placements
        {
            let mesh = placement.mesh
            if mesh >= world.meshBoxes.count or mesh >= renderer.cellMeshRefs.count
            {
                fail Errors.BadParameterError{"a streaming cell places an unknown mesh"}
            }

            if not addUnique(ref cell.meshes, ref meshes, mesh)
            {
                continue
            }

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
                        let use      = ref streaming.uses[index]
                        let required = use.slot != cast(u32, TextureSlot.Normal) and
                                       use.slot != cast(u32, TextureSlot.MetallicRoughness) and
                                       use.slot != cast(u32, TextureSlot.Occlusion)
                        if let found = images.tryFind(use.image)
                        {
                            cell.images[found.value].required = cell.images[found.value].required or required
                        }
                        else
                        {
                            discard images.add(use.image, cast(u32, cell.images.count))
                            cell.images.add({use.image, required})
                        }
                    }
                }
            }
        }

        if let source = owned
        {
            cell.placements = #move deref source
        }
        else
        {
            cell.placements.add(placements)
        }

        var meshStamps: Cook.SourceStampRequests
        for mesh in cell.meshes
        {
            renderer.cellMeshRefs[mesh] += 1
            if renderer.cellMeshRefs[mesh] == 1 and not renderer.explicitMeshStreams.contains(mesh)
            {
                renderer.applyMeshStreamingActive(mesh, true, ref meshStamps)
            }
        }

        var imageStamps: Cook.SourceStampRequests
        for use in cell.images
        {
            let image = use.index
            renderer.cellImageRefs[image] += 1
            if renderer.cellImageRefs[image] == 1 and not renderer.explicitImageStreams.contains(image)
            {
                renderer.applyImageStreamingActive(image, true, ref imageStamps)
            }
        }

        discard .cells.add(id, #move cell)
    }

    // Reports whether `id` is registered, including hidden cells and pending loads.
    mtd const contains(id: u64)->bool => .cells.contains(id)

    // Reports whether a cell's instances are in the world, including during a crossfade.
    mtd const isVisible(id: u64)->bool
    {
        let found = .cells.tryFind(id)
        return found and found.value.visible
    }

    // Reports whether `id` has drawable geometry and the texture data required by `readiness`.
    //
    // The default [[Prism.WorldCellReadiness.Strict]] requires resident data for every image.
    // [[Prism.WorldCellReadiness.SecondaryTextureFallbacks]] also accepts failed secondary
    // maps when the cell uses that image only for slots with placeholders. Unknown cells
    // and images awaiting their first data return false. Readiness is independent of visibility.
    mtd const isReady(id: u64, readiness = WorldCellReadiness.Strict)->bool
    {
        let found = .cells.tryFind(id)
        return found and .cellReady(ref found.value, readiness)
    }

    private mtd const cellReady(cell: *const StreamCell, readiness: WorldCellReadiness)->bool
    {
        let renderer = unwrap .renderer
        if let streaming = renderer.meshStreaming
        {
            for mesh in cell.meshes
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
            for use in cell.images
            {
                let image = ref streaming.images[use.index]
                if not image.residentBytes and not image.decodedReady and (readiness != .SecondaryTextureFallbacks or use.required or image.stage != .Failed)
                {
                    return false
                }
            }
        }

        return true
    }

    // Gives a hidden cell's first drawable data the priority of visible base data.
    //
    // Use this between frames for a replacement that must become drawable before a transition.
    // Upload budgets still apply. The priority is shared across cells using the same assets and
    // released when this cell is shown or removed. Returns false for an unknown cell.
    #[Swag.Discardable]
    mtd setHandoffPriority(id: u64, enabled: bool)->bool
    {
        let found = .cells.tryFind(id)
        if not found
        {
            return false
        }

        .updateHandoff(ref found.value, enabled and not found.value.visible)
        return true
    }

    private mtd updateHandoff(cell: *StreamCell, enabled: bool)
    {
        if enabled == cell.handoff
        {
            return
        }

        cell.handoff = enabled
        let renderer = unwrap .renderer
        if let streaming = renderer.meshStreaming
        {
            for mesh in cell.meshes
            {
                for index in renderer.streamedPrimitivesOf(mesh) where index != MeshStreaming.NotStreamed
                {
                    let primitive = ref streaming.meshes[index]
                    primitive.handoffRefs = enabled ? primitive.handoffRefs + 1 : primitive.handoffRefs - 1
                    streaming.followDemandOf(index)
                }
            }
        }

        for use in cell.images
        {
            renderer.editStreamedImage({image: use.index, kind: .Handoff, enabled: enabled})
        }
    }

    // Prepares a prefetched cell's transforms and culling bounds for atomic visibility.
    //
    // Reuse one `budget` across cells before a frame. The call consumes both remaining limits
    // and checks time after batches of at most 32 placements. Allocations can overrun the
    // soft time limit. Returns true when every placement is prepared or the cell is already
    // visible. Unknown cells return false. Asset readiness is reported separately by
    // [[Prism.WorldStreaming.isReady]]. The cell remains hidden until it is shown with
    // [[Prism.WorldStreaming.setVisible]] or [[Prism.WorldStreaming.trySetDetail]].
    //
    // Repeat pending preparations in later frames. Hiding or removing the cell releases its
    // prepared data. Rebasing a grid or changing the world's mesh wind response invalidates
    // affected preparation. Use the completed preparation before changing those settings.
    mtd prepareActivation(id: u64, budget: *WorldCellActivationBudget)->bool
    {
        let found = .cells.tryFind(id)
        if not found
        {
            return false
        }

        let cell = ref found.value
        if cell.visible
        {
            return true
        }

        let world = unwrap .world
        if cell.preparedWindRevision != world.meshWindRevision
        {
            cell.prepared.clear()
            cell.preparedWindRevision = world.meshWindRevision
        }

        let first = cell.prepared.count
        let limit = first + Math.min(cell.placements.count - first, budget.placements)
        if first < limit and budget.microseconds
        {
            var watch: Time.Stopwatch
            watch.start()
            cell.prepared.reserve(cell.placements.count)
            let offset = cell.offset(.origin, .cellSize)
            var used = watch.elapsedMicroseconds()
            while cell.prepared.count < limit and used < budget.microseconds
            {
                let end = cell.prepared.count + Math.min(limit - cell.prepared.count, 32)
                for index in cell.prepared.count until end
                {
                    cell.prepared.add(world.prepareStreamPlacement(ref cell.placements[index], offset))
                }

                used = watch.elapsedMicroseconds()
            }

            budget.placements   -= cell.prepared.count - first
            budget.microseconds -= Math.min(used, budget.microseconds)
        }

        return cell.prepared.count == cell.placements.count
    }

    // Places or takes out the instances of `id`, keeping its resources requested.
    //
    // Returns whether `id` is registered. Setting the same visibility again is idempotent.
    // Uses completed data from [[Prism.WorldStreaming.prepareActivation]] when available.
    // Hiding a cell discards any pending preparation.
    #[Swag.Discardable]
    mtd setVisible(id: u64, visible: bool)->bool
        where ends any RenderWorld.freeSlots
    {
        let started = .traceThresholdUs ? Time.monotonicTicks() : 0_u64
        defer if started { .traceSlow(visible ? "show" : "hide", id, started) }
        let found = .cells.tryFind(id)
        if not found
        {
            return false
        }

        let cell = ref found.value
        if not visible and cell.fading
        {
            .finishFade(cell.fadeProxy, id == cell.fadeProxy)
            return true
        }

        if visible and not cell.visible
        {
            .updateHandoff(cell, false)
            let world  = unwrap .world
            let offset = cell.offset(.origin, .cellSize)
            if cell.prepared.count == cell.placements.count and cell.preparedWindRevision == world.meshWindRevision
            {
                world.addPreparedStreamPlacements(cell.placements.toSlice(), offset, cell.prepared.toSlice(), ref cell.instances)
            }
            else
            {
                world.addStreamPlacements(cell.placements.toSlice(), offset, ref cell.instances)
            }

            cell.prepared.free()
            cell.visible = true
        }
        else if not visible
        {
            .hide(cell)
        }

        return true
    }

    // Sets a streamed mesh's instance sway in radians per meter per second of horizontal wind.
    //
    // Zero disables sway and restores the authored placements on the next [[Prism.WorldStreaming.advanceWind]].
    // The catalog must contain `mesh`. A negative or non-finite response fails without changing it.
    mtd setMeshWindSway(mesh: u32, radiansPerMeterPerSecond: f32) fail
    {
        let world = unwrap .world
        if mesh >= world.meshBoxes.count or
           not Math.isFinite(radiansPerMeterPerSecond) or
           radiansPerMeterPerSecond < 0
        {
            fail Errors.BadParameterError{"Wind sway needs a catalog mesh and a finite nonnegative response"}
        }

        if radiansPerMeterPerSecond > 0
        {
            discard .windResponses.add(mesh, radiansPerMeterPerSecond)
        }
        else
        {
            .windResponses.remove(mesh)
        }
    }

    // Samples the shared wind and updates visible instances with sway before rendering a frame.
    //
    // `focus` and `radius` use render-local meters. Sway fades out across the outer third of the
    // radius and zero restores the rest pose. A grid rebase does not change the sampled wind.
    // Normal instance transforms carry the motion to culling, shadows and temporal reprojection.
    // Fails without moving instances if the focus, time or radius is invalid.
    mtd advanceWind(seconds: f64, focus: Vector3, radius: f32) fail
    {
        if not Math.isFinite(seconds) or
           not focus.isFinite() or
           not Math.isFinite(radius) or
           radius < 0
        {
            fail Errors.BadParameterError{"Wind animation needs finite time, focus and a nonnegative range"}
        }

        let world = unwrap .world
        let field = world.wind()
        for ref id, cell in .cells where cell.visible
        {
            discard id
            var responsive = false
            for mesh in cell.meshes where .windResponses.contains(mesh)
            {
                responsive = true
                break
            }

            if not responsive and not cell.windMoved
            {
                continue
            }

            let offset = cell.offset(.origin, .cellSize)
            let cellX  = cell.onGrid ? cast(f64, cell.coordinate.x) * .cellSize : 0
            let cellZ  = cell.onGrid ? cast(f64, cell.coordinate.z) * .cellSize : 0
            var moved  = false
            for instance, index in cell.instances where world.contains(instance)
            {
                let placement = ref cell.placements[index]
                let response  = .windResponses.tryFind(placement.mesh)
                let rest      = placement.translated(offset)
                let pivot     = rest.transformPoint(Vector3.Zero)
                let distance  = (pivot - focus).length()
                if response and distance < radius
                {
                    let local = placement.transform.transformPoint(Vector3.Zero)
                    let wind  = field.sampleFinite(cellX + local.x, local.y, cellZ + local.z, seconds)
                    let axis  = Vector3{wind.z, 0, -wind.x}
                    let speed = axis.length()
                    let fade  = 1 - Math.smoothstep(radius * (2.0_f32 / 3.0_f32), radius, distance)
                    let angle = Math.min(0.24, response.value * speed) * fade
                    if angle > 0 and speed > 1e-5
                    {
                        let rotation = Quaternion.fromAxisAngle(axis / speed, angle)
                        var pose     = rest.multiplied(rotation.toMatrix4x4())
                        pose.m[3, 0] = pivot.x
                        pose.m[3, 1] = pivot.y
                        pose.m[3, 2] = pivot.z
                        .applyWindPose(instance, pose)
                        moved = true
                        continue
                    }
                }

                if cell.windMoved
                {
                    .applyWindPose(instance, rest)
                }
            }

            cell.windMoved = moved
        }
    }

    private mtd applyWindPose(instance: InstanceHandle, pose: Matrix4x4)
    {
        let world = unwrap .world
        if Memory.compare(ref world.transforms[instance.slot], ref pose, #sizeof(Matrix4x4)) != 0
        {
            world.setTransform(instance, pose)
        }
    }

    // Switches between one proxy cell and its detailed cells when the replacement is ready.
    //
    // With `detailed` set, every child must pass [[Prism.WorldStreaming.isReady]] with the
    // given `readiness`. Otherwise only the proxy must be ready. The default allows
    // [[Prism.WorldCellReadiness.SecondaryTextureFallbacks]]. Visibility stays as it is while
    // the replacement's camera variants cook, or when `children` is empty or includes `proxy`.
    //
    // Call between frames with the complete group. A successful switch hides the outgoing
    // cells and shows the replacement, keeping both sets requested. Repeating the selection
    // preserves instance handles. Use [[Prism.WorldStreaming.remove]] to retire hidden cells.
    // When `pipelineBudget` is supplied, share its remaining time across transitions before a
    // frame. Pipeline requests resume in later calls; one request can overrun the soft limit.
    // The placement count is unchanged. Coverage stays on the outgoing side until the complete
    // readiness check succeeds. Changes to settings or residency during preparation can add
    // work to that final check. Without a budget, requests are made in the current call.
    mtd trySetDetail(proxy: u64, children: [..] const u64, detailed: bool, readiness = WorldCellReadiness.SecondaryTextureFallbacks, pipelineBudget: maybe *WorldCellActivationBudget = null)->bool
        where ends any RenderWorld.freeSlots
    {
        let started = .traceThresholdUs ? Time.monotonicTicks() : 0_u64
        defer if started { .traceSlow("transition", proxy, started) }
        if not children.count
        {
            return false
        }

        if .fades.count
        {
            if let active = .fades.tryFind(proxy)
            {
                if active.value.children.toSlice() != children
                {
                    return false
                }

                // A cell can lose its resources during the fade, while the other side still draws.
                if not .sideReady(proxy, children, detailed, readiness) or
                   not .detailPipelinesReady(proxy, children, detailed, fading: false, budget: pipelineBudget)
                {
                    return false
                }

                .finishFade(proxy, detailed)
                return true
            }

            if .belongsToFade(proxy, children)
            {
                return false
            }
        }

        if not detailed
        {
            if not .isReady(proxy, readiness)
            {
                return false
            }

            for child in children where child == proxy
            {
                return false
            }

            if not .isVisible(proxy) and not .detailPipelinesReady(proxy, children, detailed, fading: false, budget: pipelineBudget)
            {
                return false
            }

            for child in children
            {
                let found = .cells.tryFind(child)
                if found and found.value.visible
                {
                    .hide(ref found.value)
                }
            }

            return .setVisible(proxy, true)
        }

        // Check the whole replacement before touching the current representation.
        // Repeated selections need only the readiness lookup for each child.
        var showChildren = false
        for child in children
        {
            let found = .cells.tryFind(child)
            if child == proxy or not found or not .cellReady(ref found.value, readiness)
            {
                return false
            }

            showChildren = showChildren or not found.value.visible
        }

        if showChildren and not .detailPipelinesReady(proxy, children, detailed, fading: false, budget: pipelineBudget)
        {
            return false
        }

        // Vacate the proxy slots first so the render world can reuse them immediately.
        .setVisible(proxy, false)
        if showChildren
        {
            for child in children
            {
                .setVisible(child, true)
            }
        }

        return true
    }

    // Advances a reversible screen-space crossfade between a proxy and its children.
    //
    // Call once per frame before rendering all views. Supply the same ordered child IDs
    // and readiness until the fade ends. The default duration is 0.25 seconds. Zero duration switches
    // immediately. Returns true when the requested representation is fully visible.
    // Pending replacements or camera pipelines, overlapping groups and invalid times return false.
    // Applies the same `readiness` and optional `pipelineBudget` policies as
    // [[Prism.WorldStreaming.trySetDetail]].
    //
    // The camera draws both representations during a fade. Keep both resident. Removing
    // or hiding a participant immediately restores full coverage on the opposite side.
    // A group without a visible starting representation switches as soon as ready.
    mtd advanceDetail(proxy: u64, children: [..] const u64, detailed: bool, elapsedSeconds: f32, durationSeconds: f32 = 0.25, readiness = WorldCellReadiness.SecondaryTextureFallbacks, pipelineBudget: maybe *WorldCellActivationBudget = null)->bool
        where ends any RenderWorld.freeSlots
    {
        if not children.count or
           elapsedSeconds < 0 or
           durationSeconds < 0 or
           not Math.isFinite(elapsedSeconds) or
           not Math.isFinite(durationSeconds)
        {
            return false
        }

        if elapsedSeconds >= durationSeconds
        {
            return .trySetDetail(proxy, children, detailed, readiness, pipelineBudget)
        }

        let step = elapsedSeconds / durationSeconds
        if let active = .fades.tryFind(proxy)
        {
            if active.value.children.toSlice() != children
            {
                return false
            }

            let next = active.value.share + (detailed ? step : -step)
            if next <= 0 or next >= 1
            {
                // Hold both sides until the requested one can cover the view alone.
                if not .sideReady(proxy, children, detailed, readiness) or
                   not .detailPipelinesReady(proxy, children, detailed, fading: false, budget: pipelineBudget)
                {
                    return false
                }

                .finishFade(proxy, detailed)
                return true
            }

            active.value.share = next
            .applyFade(proxy, children, next)
            return false
        }

        if not .canFade(proxy, children, detailed, readiness)
        {
            return .trySetDetail(proxy, children, detailed, readiness, pipelineBudget)
        }

        if step > 0 and .detailPipelinesReady(proxy, children, detailed, fading: true, budget: pipelineBudget)
        {
            let share = detailed ? step : 1 - step
            var fade  = DetailFade{share: share}
            fade.children.add(children)
            .fades.add(proxy, #move fade)
            .applyFade(proxy, children, share)
        }

        return false
    }

    // Queue the camera variants before changing coverage. A fade needs both sides;
    // a switch needs the normal variants on the side that will remain visible.
    private mtd detailPipelinesReady(proxy: u64, children: [..] const u64, detailed, fading: bool, budget: maybe *WorldCellActivationBudget)->bool
    {
        let started = .traceThresholdUs ? Time.monotonicTicks() : 0_u64
        var publicationTicks = 0_u64
        var trace: CellPipelineTrace
        defer if started
        {
            .traceSlow("pipelines", proxy, started, publicationTicks)
            if Gpu.monotonicTicksToNanoseconds(Time.monotonicTicks() - started) / 1000 >= .traceThresholdUs
            {
                Console.printf("world-streaming-pipelines cell=% primitives=% cache_entries_added=% resolve_us=% ready_us=%\n",
                               proxy, trace.primitives, trace.cacheEntries, Gpu.monotonicTicksToNanoseconds(trace.resolveTicks) / 1000,
                               Gpu.monotonicTicksToNanoseconds(trace.readyTicks) / 1000)
            }
        }
        let renderer = unwrap .renderer
        if let device = renderer.deferredPipelines
        {
            for ref slot in renderer.frameSlots where slot.pending and not slot.jobs.isDone()
            {
                return false
            }

            let publishing = started ? Time.monotonicTicks() : 0_u64
            device.publishCompletedPipelines()
            if publishing
            {
                publicationTicks = Time.monotonicTicks() - publishing
            }
            let camera = ref renderer.frameSlots[renderer.frameSlot].camera
            if let limited = budget
            {
                // Request only a time slice now. A full readiness check still follows, so a
                // settings or residency change during preparation cannot uncover the transition.
                var prepared = true
                if fading or not detailed
                {
                    let cell = unwrap .cells.tryFind(proxy)
                    prepared = .prepareCellPipelines(ref cell.value, fading, camera.usesGBuffer(), limited, started ? ref trace : null)
                }
                if fading or detailed
                {
                    for child in children
                    {
                        let cell = unwrap .cells.tryFind(child)
                        prepared = .prepareCellPipelines(ref cell.value, fading, camera.usesGBuffer(), limited, started ? ref trace : null) and prepared
                    }
                }
                if not prepared
                {
                    return false
                }
            }
            var ready = true
            if fading or not detailed
            {
                let cell = unwrap .cells.tryFind(proxy)
                ready = .cellPipelinesReady(ref cell.value, fading, camera.usesGBuffer(), started ? ref trace : null)
            }

            if fading or detailed
            {
                for child in children
                {
                    let cell = unwrap .cells.tryFind(child)
                    ready = .cellPipelinesReady(ref cell.value, fading, camera.usesGBuffer(), started ? ref trace : null) and ready
                }
            }

            return ready
        }

        return true
    }

    // Continue one cell in placement-independent mesh order. The caller checks all variants
    // again before changing visibility, including those whose inputs changed since this pass.
    private mtd prepareCellPipelines(cell: *StreamCell, fading, gbuffer: bool, budget: *WorldCellActivationBudget, trace: maybe *CellPipelineTrace)->bool
    {
        let mode = 1_u8 + (fading ? 1 : 0) + (gbuffer ? 2 : 0)
        if cell.pipelineMode != mode
        {
            cell.pipelineMode      = mode
            cell.pipelineMesh      = 0
            cell.pipelinePrimitive = 0
            cell.pipelinePrepared  = false
        }
        if cell.pipelinePrepared
        {
            return true
        }
        if not budget.microseconds
        {
            return false
        }

        let renderer = unwrap .renderer
        var watch: Time.Stopwatch
        watch.start()
        defer budget.microseconds -= Math.min(watch.elapsedMicroseconds(), budget.microseconds)
        var stepped = false
        while cell.pipelineMesh < cell.meshes.count
        {
            let mesh  = cell.meshes[cell.pipelineMesh]
            let first = renderer.meshFirst[mesh]
            let end   = renderer.meshFirst[mesh + 1]
            while first + cell.pipelinePrimitive < end
            {
                if stepped and watch.elapsedMicroseconds() >= budget.microseconds
                {
                    return false
                }
                let primitive = ref renderer.primitives[first + cell.pipelinePrimitive]
                if primitive.indexCount
                {
                    let resolving = trace ? Time.monotonicTicks() : 0_u64
                    let before = trace ? renderer.pipelines.count() : 0_u64
                    catch { discard try renderer.cameraPipelines(primitive, false, false, fading, gbuffer, false) }
                    {
                        return false
                    }
                    if let detail = trace
                    {
                        detail.resolveTicks += Time.monotonicTicks() - resolving
                        detail.cacheEntries += renderer.pipelines.count() - before
                        detail.primitives += 1
                    }
                }
                cell.pipelinePrimitive += 1
                stepped = true
            }
            cell.pipelineMesh += 1
            cell.pipelinePrimitive = 0
        }
        cell.pipelinePrepared = true
        return true
    }

    private mtd cellPipelinesReady(cell: *const StreamCell, fading, gbuffer: bool, trace: maybe *CellPipelineTrace)->bool
    {
        let renderer = unwrap .renderer
        var ready = true
        for mesh in cell.meshes
        {
            for index in renderer.meshFirst[mesh] until renderer.meshFirst[mesh + 1]
            {
                let primitive = ref renderer.primitives[index]
                if primitive.indexCount
                {
                    catch
                    {
                        // Cell placements start with undeformed geometry. The canonical Vulkan
                        // pipeline also covers mirrored placements, and classic draws cover pending pages.
                        let resolving = trace ? Time.monotonicTicks() : 0_u64
                        let before = trace ? renderer.pipelines.count() : 0_u64
                        let pipelines = try renderer.cameraPipelines(primitive, false, false, fading, gbuffer, false)
                        let checking = trace ? Time.monotonicTicks() : 0_u64
                        ready = (try renderer.cameraPipelinesReady(primitive, pipelines, optional: true)) and ready
                        if let detail = trace
                        {
                            detail.resolveTicks += checking - resolving
                            detail.cacheEntries += renderer.pipelines.count() - before
                            detail.readyTicks += Time.monotonicTicks() - checking
                            detail.primitives += 1
                        }
                    }
                    {
                        return false
                    }
                }
            }
        }

        return ready
    }

    // Reports whether the proxy, or with `detailed` every child, has what it draws.
    private mtd const sideReady(proxy: u64, children: [..] const u64, detailed: bool, readiness: WorldCellReadiness)->bool
    {
        if not detailed
        {
            return .isReady(proxy, readiness)
        }

        for child in children
        {
            if not .isReady(child, readiness)
            {
                return false
            }
        }

        return true
    }

    private mtd const canFade(proxy: u64, children: [..] const u64, detailed: bool, readiness: WorldCellReadiness)->bool
    {
        let parent = .cells.tryFind(proxy)
        if not parent or parent.value.visible != detailed or not .cellReady(ref parent.value, readiness)
        {
            return false
        }

        if parent.value.fading
        {
            return false
        }

        for child in children
        {
            let found = .cells.tryFind(child)
            if child == proxy or
               not found or
               found.value.fading or
               not .cellReady(ref found.value, readiness) or
               found.value.visible == detailed
            {
                return false
            }
        }

        return true
    }

    private mtd const belongsToFade(proxy: u64, children: [..] const u64)->bool
    {
        if let parent = .cells.tryFind(proxy) where parent.value.fading
        {
            return true
        }

        for child in children
        {
            if let found = .cells.tryFind(child) where found.value.fading
            {
                return true
            }
        }

        return false
    }

    private mtd applyFade(proxy: u64, children: [..] const u64, share: f32)
    {
        .setCoverage(proxy, proxy, -share)
        for child in children
        {
            .setCoverage(child, proxy, share)
        }
    }

    private mtd setCoverage(id, proxy: u64, coverage: f32)
    {
        .setVisible(id, true)
        let found = unwrap .cells.tryFind(id)
        let cell  = ref found.value

        cell.fading    = coverage != 0
        cell.fadeProxy = proxy
        let world = unwrap .world
        var traceChanged = false
        for instance in cell.instances where world.contains(instance)
        {
            let slot = instance.slot
            if world.cellFades[slot] != coverage
            {
                traceChanged = traceChanged or RenderWorld.tracesCell(world.cellFades[slot]) != RenderWorld.tracesCell(coverage)
                world.cellFades[slot] = coverage
                world.logChange(slot)
            }
        }

        if traceChanged
        {
            world.notePlacementChange()
        }
    }

    private mtd finishFade(proxy: u64, detailed: bool)
    {
        let active = unwrap .fades.tryFind(proxy)
        .applyFade(proxy, active.value.children.toSlice(), 0)
        if detailed
        {
            .setVisible(proxy, false)
        }
        else
        {
            for child in active.value.children
            {
                .setVisible(child, false)
            }
        }

        .fades.remove(proxy)
    }

    // Releases `id` and its instances, returning whether it was registered.
    #[Swag.Discardable]
    mtd remove(id: u64)->bool
        where ends any RenderWorld.freeSlots
    {
        let started = .traceThresholdUs ? Time.monotonicTicks() : 0_u64
        let found = .cells.tryFind(id)
        if not found
        {
            return false
        }

        if found.value.fading
        {
            let proxy = found.value.fadeProxy
            .finishFade(proxy, id == proxy)
        }

        let entry = unwrap .cells.tryFind(id)
        .releaseCell(ref entry.value)
        // Record while the cell's grid coordinates are still available.
        if started
        {
            .traceSlow("release", id, started)
        }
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

        .cells.free()
        .fades.free()
    }

    private mtd hide(cell: *StreamCell)
    {
        let world = unwrap .world
        world.removeStreamPlacements(cell.instances.toSlice())
        cell.instances.clear()
        cell.prepared.free()
        cell.visible   = false
        cell.windMoved = false
    }

    private mtd releaseCell(cell: *StreamCell)
    {
        .updateHandoff(cell, false)
        .hide(cell)
        let renderer = unwrap .renderer
        for mesh in cell.meshes
        {
            renderer.cellMeshRefs[mesh] -= 1
            if renderer.cellMeshRefs[mesh] == 0 and not renderer.explicitMeshStreams.contains(mesh)
            {
                renderer.applyMeshStreamingActive(mesh, false)
            }
        }

        for use in cell.images
        {
            let image = use.index
            renderer.cellImageRefs[image] -= 1
            if renderer.cellImageRefs[image] == 0 and not renderer.explicitImageStreams.contains(image)
            {
                renderer.applyImageStreamingActive(image, false)
            }
        }
    }
}

internal impl Renderer
{
    // Grows ownership tables to match the renderer catalog without resetting existing cells.
    mtd resizeCellAssetRefs()
        where ends .cellImageRefs
        where ends .cellMeshRefs
    {
        .cellMeshRefs.resize(.meshFirst.count - 1)
        .cellImageRefs.resize(.imageStreaming?.images.count orelse 0)
    }
}
