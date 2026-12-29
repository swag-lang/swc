#global private

using Core, Core.Math, Core.Threading

const RigGroups = 32_u32
const RigsPerGroup = 32_u32
const JointsPerRig = 32_u32
const JointNodes = RigGroups * JointsPerRig
const RigNodes = RigGroups * RigsPerGroup
const Unrelated = JointNodes + RigNodes
const RigWarmup = 24_u32
const RigSamples = 192_u32

enum JointLoad { Unrelated, Sparse, LastEach, Half, Dense, All }

struct RigTiming
{
    release, started, finished: u64
}

func rigScene(groups, rigs, joints: u32, shared: bool)->Scene
{
    var result: Scene
    var mesh: Mesh
    var triangle: Primitive
    triangle.positions.add([Vector3{0, 0, 0}, {0, 1, 0}, {1, 0, 0}])
    triangle.indices.add([0_u32, 1, 2])
    var influences: SkinInfluences
    influences.joints.resize(12)
    let weight = Vector4{1, 0, 0, 0}
    influences.weights.add([weight, weight, weight])
    triangle.influences.add(#move influences)
    mesh.primitives.add(#move triangle)
    result.meshes.add(#move mesh)

    result.nodes.resize(groups * joints)
    let identity = Matrix4x4.createIdentity()
    for group in groups
    {
        var skin: Skin
        for joint in joints
        {
            skin.joints.add(group * joints + joint)
            skin.inverseBindMatrices.add(identity)
        }

        let index = cast(u32, result.skins.count)
        if shared
        {
            result.skins.add(skin)
        }
        for _ in rigs
        {
            let binding = shared ? index : cast(u32, result.skins.count)
            if not shared
            {
                result.skins.add(skin)
            }
            result.nodes.add(Node{mesh: 0, skin: binding})
        }
    }

    result.nodes.add({})
    for index in result.nodes.count
    {
        result.roots.add(cast(u32, index))
    }
    return result
}

func jointIndexBytes(world: *const RenderWorld)->u64
    => (world.deformJointStarts.capacity + world.deformJointUsers.capacity + world.deformSkinNodes.capacity) * #sizeof(u32) +
       world.deformSkinGroups.capacity * #sizeof(DeformSkinGroup)

func editsOf(load: JointLoad, edits: *Array!{u32})
{
    edits.clear()
    const ChangedJoints: [6] u32 = [1, 1, 1, 16, 24, 32]
    if load == .Unrelated
    {
        edits.add(Unrelated)
        return
    }

    let changed = ChangedJoints[cast(u32, load)]
    let groups = load == .Sparse ? 1 : RigGroups
    for group in groups
    {
        for joint in JointsPerRig - changed until JointsPerRig
        {
            edits.add(group * JointsPerRig + joint)
        }
    }
}

func replayRigDiscovery(shared: bool) fail
{
    var scene = rigScene(RigGroups, RigsPerGroup, JointsPerRig, shared)
    var world: RenderWorld
    let extracting = Time.monotonicTicks()
    world.extract(ref scene)
    Console.printf("rig index % % % % %\n", cast(u32, shared), scene.skins.count, world.deformJointUsers.count,
                   jointIndexBytes(ref world), Time.monotonicTicks() - extracting)
    var graph: TaskGraph
    var edits: Array!{u32}
    const Loads: [6] JointLoad = [.Unrelated, .Sparse, .LastEach, .Half, .Dense, .All]
    for tick in RigWarmup + RigSamples
    {
        graph.reset()
        let load = Loads[tick / 4 % Loads.count]
        editsOf(load, ref edits)
        let nodes = edits.toSlice()
        let phase = cast(f32, tick) * 0.075
        let cursor = world.changeCursor()
        var timing: RigTiming
        let release = graph.addCaller(func|ref timing|(_) { timing.release = Time.monotonicTicks() })
        let animate = graph.add(func|ref scene, nodes, phase|(_)
        {
            for node in nodes
            {
                scene.nodes[node].translation = {phase, sin(phase + cast(f32, node % 17)), 0}
            }
        })
        let refresh = graph.addCaller(func|ref world, ref scene, nodes, ref timing|(_)
        {
            timing.started = Time.monotonicTicks()
            Swag.require(world.refresh(ref scene, nodes) == 0)
            timing.finished = Time.monotonicTicks()
        })
        graph.precede(release, animate)
        graph.precede(animate, refresh)
        var routes: [2] f32
        for ref route, index in routes
        {
            let work = graph.add(func|route, phase, index|(_)
            {
                var total = 0.0_f32
                for cell in 16384
                {
                    let x = cast(f32, cell % 128) * 0.01 + phase
                    let y = cast(f32, cell / 128 + index) * 0.01
                    total += sqrt(1 + x * x + y * y) + sin(x + y)
                }
                deref route = total
            })
            graph.precede(release, work)
        }

        try graph.run()
        let finished = Time.monotonicTicks()
        let entries = world.changeCursor().serial - cursor.serial
        Swag.require((load == .Unrelated and entries == 0) or (load != .Unrelated and entries != 0))
        if tick >= RigWarmup
        {
            let palette = world.deformation.toSlice()
            let boxes = world.boxes.toSlice()
            let paletteHash = Hash.xxHash64(Swag.makeSlice(cast([*] const u8, palette.buffer), palette.count * #sizeof(Vector4)))
            let boundsHash = Hash.xxHash64(Swag.makeSlice(cast([*] const u8, boxes.buffer), boxes.count * #sizeof(WorldBox)))
            Console.printf("rig tick % % % % % % % % %\n", cast(u32, shared), tick - RigWarmup, cast(u32, load),
                           timing.finished - timing.started, finished - timing.release, entries, paletteHash, boundsHash,
                           routes[0] + routes[1])
        }
    }
}

#test
{
    Console.printf("rig clock % workers %\n", Time.monotonicFrequency(), Swag.workerCount())
    const Shapes: [2] bool = [true, false]
    let reverse = Env.variable("PRISM_HOST_REPLAY_REVERSE") == "1"
    for index in Shapes.count
    {
        expect replayRigDiscovery(Shapes[reverse ? Shapes.count - index - 1 : index])
    }
    var scaled = rigScene(1, 10000, 100, true)
    var world: RenderWorld
    let extracting = Time.monotonicTicks()
    world.extract(ref scaled)
    Console.printf("rig scale % % %\n", world.deformJointUsers.count, jointIndexBytes(ref world), Time.monotonicTicks() - extracting)
}
