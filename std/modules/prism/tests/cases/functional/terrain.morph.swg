#global private

using Core, Core.Math

const MorphTestQuads = 4_u32
const MorphTestSide  = MorphTestQuads + 1
const MorphTestCount = MorphTestSide * (MorphTestSide + 4)

func morphTestSurface(x, z: f64)->TerrainSample fail
{
    let tint = cast(f32, (x * x + z * z) / 128)
    return {cast(f32, (x * x + x * z + z * z) / 8), {tint, 1 - tint, 0.25}}
}

func morphTestVertices(device: *CpuDevice, buffer: BufferHandle)->[..] const Vertex
{
    let bytes = (expect device.bufferBytes(buffer))
    return Swag.makeSlice(cast([*] const Vertex, bytes.buffer), MorphTestCount)
}

func morphTestPaint(device: *CpuDevice, buffer: BufferHandle)->[..] const Vector4
{
    let bytes = (expect device.bufferBytes(buffer))
    return Swag.makeSlice(cast([*] const Vector4, bytes.buffer), MorphTestCount)
}

func requireMorphAnchor(terrain: *const TerrainStreaming, scatter: *WorldStreaming, height: f32)
{
    expect terrain.alignScatterCell(scatter, 1)
    let cell = unwrap scatter.cells.tryFind(1)
    Swag.require(Math.abs(cell.value.placements[0].transform.m[3, 1] - height) < 1e-5)
}

// Publish the four resident children at the parent's actual triangulated surface.
// Reverse before reaching the fine endpoint, then verify both complete transitions.
#test
{
    var files = documentFiles()
    let path  = Path.combine(files.directory, "morph.terrain")
    files.names.add("morph.terrain")
    var scene: Scene
    var marker: Mesh
    var triangle: Primitive
    triangle.positions.add([Vector3{-0.05, 0, 0}, {0, 0.1, 0}, {0.05, 0, 0}])
    triangle.indices.add([0_u32, 1, 2])
    marker.primitives.add(#move triangle)
    scene.meshes.add(#move marker)
    expect scene.writeTerrain(path, {0, 0}, 1, ref morphTestSurface, {cellSize: 4, quads: MorphTestQuads})
    var region = expect TerrainRegion.open(path, 4)
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    renderer.settings = cpuRenderSettings()
    expect renderer.upload(ref scene)
    let eager = renderer.meshStreamingStats().residentBytes
    var world: RenderWorld
    world.extract(ref scene)
    var terrain = expect TerrainStreaming.create(ref renderer, ref world, {0, 0}, 4, 1,
                                  {regionRadius: 0, maxTiles: 5, requestsPerFrame: 1, geomorphSeconds: 0.25})
    expect terrain.mount(ref region)
    let root = ref (unwrap terrain.trees.tryFind(WorldCell{0, 0}.id())).value
    let mesh = renderer.streamedPrimitivesOf(root.firstMesh)[0]
    let primitive = renderer.meshStreaming!.meshes[mesh].primitive
    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    let far = OrbitCamera{target: {4, 0, 4}, distance: 45, halfHeight: 100, sceneRadius: 128, pitch: Angle.fromDegrees(89)}
    var near = far
    near.halfHeight = 5
    near.distance   = 20

    Threading.waitUntil("the parent is drawable", func|renderer = ref renderer, terrain = ref terrain,
                        world = ref world, far = ref far, target|()->bool
    {
        discard expect terrain.updateView(deref far, 16, 0.0625)
        expect renderer.render(world, deref far, target, {})
        return terrain.hasCoverage({0, 0}, 1)
    })
    let coarseVertices = morphTestVertices(device, renderer.primitives[primitive].vertices)
    let coarsePaint    = morphTestPaint(device, renderer.primitives[primitive].extras)
    let coarseHeight   = (coarseVertices[1].position.y + coarseVertices[MorphTestSide].position.y) * 0.5
    let cookedHeight   = (expect morphTestSurface(1, 1)).height
    Swag.require(coarseHeight > cookedHeight)
    var scatter = expect WorldStreaming.create(ref renderer, ref world)
    expect terrain.setScatterOrigin(ref scatter, 2)
    var placements: Array!{StreamCellPlacement}
    placements.add({0, Matrix4x4.createTranslation({1, cookedHeight, 1})})
    expect scatter.prefetchCell(1, {0, 0}, #move placements)
    requireMorphAnchor(ref terrain, ref scatter, coarseHeight)
    func drive(camera: OrbitCamera, renderer: *Renderer, terrain: *TerrainStreaming, world: *RenderWorld,
               target: TargetHandle, step = 0.0625_f32)->TerrainStreamingStats
    {
        let cut = expect terrain.updateView(camera, 16, step)
        expect renderer.render(world, camera, target, {})
        Swag.require(cut.requested <= 5 and cut.newRequests <= 1)
        Swag.require(world.instanceCount() == 1 or world.instanceCount() == 4)
        Swag.require(terrain.hasCoverage({0, 0}, 1))
        return cut
    }

    // Keep the resident parent while the morph pipeline is unavailable, even after every
    // child arrives. Restore the pipeline and exercise the same handoff below.
    let morphPipeline = terrain.morph.pipeline
    terrain.morph.pipeline = {}
    terrain.morph.deferred = true
    Threading.waitUntil("the children are ready while morphing waits", func|renderer = ref renderer, terrain = ref terrain,
                        world = ref world, near = ref near, target, root|()->bool
    {
        discard drive(deref near, renderer, terrain, world, target)
        for offset in 1_u64 to 4
        {
            if not terrain.cells.isReady(root.first + offset, .SecondaryTextureFallbacks)
            {
                return false
            }
        }
        return true
    })
    Swag.require(world.instanceCount() == 1 and terrain.hasCoverage({0, 0}, 1) and terrain.morph.groups.isEmpty())
    terrain.morph.pipeline = morphPipeline
    terrain.morph.deferred = false

    Threading.waitUntil("the group of children replaces the parent", func|renderer = ref renderer, terrain = ref terrain,
                        world = ref world, near = ref near, target|()->bool
    {
        discard drive(deref near, renderer, terrain, world, target)
        return world.instanceCount() == 4
    })

    let group = ref terrain.morph.groups[0]
    Swag.require(group.share == 0 and not terrain.hasCoverage({0, 0}))
    requireMorphAnchor(ref terrain, ref scatter, coarseHeight)
    let first = group.targets[0].grid.primitive
    let fine = morphTestVertices(device, group.targets[0].base.vertices)[MorphTestSide + 1].position.y
    let bound = renderer.meshStreamingStats().residentBytes - group.bytes
    for ref child, quadrant in group.targets
    {
        let part = ref renderer.primitives[child.grid.primitive]
        let vertices = morphTestVertices(device, part.vertices)
        let paint = morphTestPaint(device, part.extras)
        let authored = morphTestVertices(device, child.base.vertices)
        for z in MorphTestSide
        {
            for x in MorphTestSide
            {
                let px = cast(f32, (cast(u32, quadrant) & 1) * MorphTestQuads + x) / 2
                let pz = cast(f32, (cast(u32, quadrant) >> 1) * MorphTestQuads + z) / 2
                let ix = Math.min(cast(u32, px), MorphTestQuads - 1)
                let iz = Math.min(cast(u32, pz), MorphTestQuads - 1)
                let u  = px - cast(f32, ix)
                let v  = pz - cast(f32, iz)
                let a  = iz * MorphTestSide + ix
                let b  = a + 1
                let c  = a + MorphTestSide
                let d  = c + 1
                let i  = z * MorphTestSide + x
                let corner = u + v <= 1 ? a : d
                let w = Math.abs(1 - u - v)
                let s = u + v <= 1 ? u : 1 - v
                let t = u + v <= 1 ? v : 1 - u
                let expectedY = w * coarseVertices[corner].position.y + s * coarseVertices[b].position.y + t * coarseVertices[c].position.y
                let expectedNormal = coarseVertices[corner].normal * w + coarseVertices[b].normal * s + coarseVertices[c].normal * t
                let expectedPaint = coarsePaint[corner] * w + coarsePaint[b] * s + coarsePaint[c] * t
                Swag.require(Math.abs(vertices[i].position.y - expectedY) < 1e-5)
                Swag.require((vertices[i].normal - expectedNormal).length() < 1e-5)
                Swag.require((paint[i] - expectedPaint).length() < 1e-5)
                Swag.require(vertices[i].position.x == authored[i].position.x and vertices[i].position.z == authored[i].position.z)
                Swag.require(vertices[i].texCoord == authored[i].texCoord)
            }
        }

        for i in MorphTestSide * MorphTestSide until MorphTestCount
        {
            Swag.require(vertices[i].position == authored[i].position)
        }
    }

    let tolerance = root.errors[0].meters * 0.9
    Swag.require(not terrain.hasCoverage({0, 0}, 0, tolerance))
    let before = morphTestVertices(device, renderer.primitives[first].vertices)[MorphTestSide + 1].position.y
    discard drive(near, ref renderer, ref terrain, ref world, target)
    let partial = morphTestVertices(device, renderer.primitives[first].vertices)[MorphTestSide + 1].position.y
    Swag.require(partial < before and partial > fine and not terrain.hasCoverage({0, 0}))
    requireMorphAnchor(ref terrain, ref scatter, partial)
    Swag.require(terrain.hasCoverage({0, 0}, 0, tolerance))
    discard drive(far, ref renderer, ref terrain, ref world, target)
    let turn = morphTestVertices(device, renderer.primitives[first].vertices)[MorphTestSide + 1].position.y
    discard drive(far, ref renderer, ref terrain, ref world, target, 0)
    let reversed = morphTestVertices(device, renderer.primitives[first].vertices)[MorphTestSide + 1].position.y
    Swag.require(reversed > turn and world.instanceCount() == 4)
    requireMorphAnchor(ref terrain, ref scatter, reversed)

    Threading.waitUntil("the reversed morph returns to the parent", func|renderer = ref renderer, terrain = ref terrain,
                        world = ref world, far = ref far, target|()->bool
    {
        return drive(deref far, renderer, terrain, world, target).morphedMerges == 1
    })
    Swag.require(world.instanceCount() == 1 and not terrain.hasCoverage({0, 0}))
    requireMorphAnchor(ref terrain, ref scatter, coarseHeight)
    Swag.require(renderer.meshStreamingStats().residentBytes < bound)

    Threading.waitUntil("the children reach their cooked surfaces", func|renderer = ref renderer, terrain = ref terrain,
                        world = ref world, near = ref near, target|()->bool
    {
        return drive(deref near, renderer, terrain, world, target).morphedSplits == 1
    })
    Swag.require(world.instanceCount() == 4 and terrain.hasCoverage({0, 0}))
    requireMorphAnchor(ref terrain, ref scatter, fine)
    Swag.require(morphTestVertices(device, renderer.primitives[first].vertices)[MorphTestSide + 1].position.y == fine)
    Swag.require(renderer.meshStreamingStats().residentBytes == bound)

    Threading.waitUntil("the fine cut coarsens back to its parent", func|renderer = ref renderer, terrain = ref terrain,
                        world = ref world, far = ref far, target|()->bool
    {
        return drive(deref far, renderer, terrain, world, target).morphedMerges == 2
    })
    terrain.clear()
    requireMorphAnchor(ref terrain, ref scatter, cookedHeight)
    Swag.require(world.instanceCount() == 0 and renderer.meshStreamingStats().residentBytes == eager)
}
