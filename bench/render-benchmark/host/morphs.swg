#global private

using Core, Core.Math

const MorphNodes = 4096_u32
const Weights = 128_u32
const Warmup = 20_u32
const Samples = 160_u32

func morphScene()->Scene
{
    var result: Scene
    var mesh: Mesh
    var triangle: Primitive
    triangle.positions.add([Vector3{0, 0, 0}, {0, 1, 0}, {1, 0, 0}])
    triangle.indices.add([0_u32, 1, 2])
    for weight in Weights
    {
        var target: MorphTarget
        let offset = Vector3{cast(f32, weight + 1) * 0.001, 0, 0}
        target.positions.add([offset, offset, offset])
        triangle.targets.add(#move target)
    }
    mesh.primitives.add(#move triangle)
    result.meshes.add(#move mesh)
    for node in MorphNodes
    {
        var placed = Node{mesh: 0}
        placed.weights.resize(Weights)
        result.nodes.add(#move placed)
        result.roots.add(node)
    }
    result.nodes.add({})
    result.roots.add(MorphNodes)
    return result
}

func replayMorph(explicit: bool)
{
    var scene = morphScene()
    var world: RenderWorld
    world.extract(ref scene)
    var dirty: Array!{u32}
    dirty.reserve(MorphNodes)
    const Densities: [5] u32 = [0, 1, 16, 128, MorphNodes]
    for tick in Warmup + Samples
    {
        dirty.clear()
        let count = Densities[tick / 4 % Densities.count]
        for index in count
        {
            let node = (index * 37 + tick * 43) % MorphNodes
            scene.nodes[node].weights[Weights - 1] = cast(f32, tick + 1) / 180
            dirty.add(node)
        }
        let cursor = world.changeCursor()
        let start = Time.monotonicTicks()
        let rows = explicit ? world.refresh(ref scene, [MorphNodes], dirty.toSlice()) : world.refresh(ref scene, [MorphNodes])
        let elapsed = Time.monotonicTicks() - start
        let entries = world.changeCursor().serial - cursor.serial
        Swag.require(rows == 0 and ((entries == 0) == (count == 0)))
        if tick >= Warmup
        {
            let palette = world.deformation.toSlice()
            let boxes = world.boxes.toSlice()
            let paletteHash = Hash.xxHash64(Swag.makeSlice(cast([*] const u8, palette.buffer), palette.count * #sizeof(Vector4)))
            let boundsHash = Hash.xxHash64(Swag.makeSlice(cast([*] const u8, boxes.buffer), boxes.count * #sizeof(WorldBox)))
            Console.printf("morph % % % % % % %\n", cast(u32, explicit), tick - Warmup, count, elapsed, entries, paletteHash, boundsHash)
        }
    }
}

#test
{
    Console.printf("morph clock %\n", Time.monotonicFrequency())
    let reverse = Env.variable("PRISM_HOST_REPLAY_REVERSE") == "1"
    replayMorph(reverse)
    replayMorph(not reverse)
}
