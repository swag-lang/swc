#global private

using Core, Core.Math

// Draws of one primitive in several places become one instanced draw, which reads the instance
// of each place from the frame's draw slot table.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.settings.neutralLighting = true
    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)

    const Places = 4_u32
    var scene = screenCube()
    for index in 1 until Places
    {
        scene.nodes.add(Node{mesh: 0, translation: {cast(f32, index) * 2, 0, 0}})
        scene.roots.add(index)
    }

    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    expect renderer.render(ref world, camera, target, {})

    // The shading pass draws the four places at once.
    let pass      = device.lastPassInto(.Rgba16Float)
    var constants: Shading.ForwardPush
    var draws     = 0
    var instances = 0_u32
    for command in pass.commands
    {
        switch command.kind
        {
        case .SetPushConstants where command.dataSize == #sizeof(Shading.ForwardPush):
            Memory.copy(ref constants, (unwrap pass.uniforms.buffer) + command.dataOffset, #sizeof(Shading.ForwardPush))

        case .DrawIndexed:
            draws     += 1
            instances = command.instances

        default:
            break
        }
    }

    Swag.require(draws == 1 and instances == Places)
    Swag.require(constants.drawSlots != 0)

    // Its slots name each place once.
    let buffer = device.tables[cast(u32, DescriptorKind.Buffer)][constants.drawSlots].id
    Swag.require(buffer != 0)
    let bytes = device.contents[buffer - 1]
    Swag.require((cast(u64, constants.draw) + Places) * #sizeof(u32) <= bytes.count)
    var seen: [4] bool
    for position in Places
    {
        var slot: u32
        Memory.copy(ref slot, (unwrap bytes.buffer) + (cast(u64, constants.draw) + position) * #sizeof(u32), #sizeof(u32))
        var found = false
        for node in Places
        {
            if world.instanceOf(node).slot == slot
            {
                Swag.require(not seen[node])
                seen[node] = true
                found      = true
            }
        }

        Swag.require(found)
    }

    // Through a gate, the first instances name the slots. Each command covers a contiguous
    // range of the original records up to the device limit.
    let gate = DrawGate{buffer: expect gpu.createBuffer(BufferDesc{size: 256, usage: .Indirect}, []), offset: 40}
    defer gpu.destroyBuffer(gate.buffer)
    let firstSlot = constants.draw
    for limit in [Places, 3_u32, 2_u32, 1_u32]
    {
        let placed = limit > 1
        device.featureSet.indirectCount = placed
        device.featureSet.maxIndirectDrawCount = limit
        var commands: CommandList
        recordDraws(ref renderer, ref world, renderer.recordedDraws.keys, .Opaque, ref commands, 1, firstSlot, gate: gate)
        var gated: Array!{Command}
        for command in commands.commands where command.kind == .DrawIndexedIndirect
        {
            gated.add(command)
        }

        Swag.require(gated.count == (Places + limit - 1) / limit)
        for command, position in gated
        {
            let first = cast(u32, position) * limit
            Swag.require(command.count == Math.min(limit, Places - first))
            Swag.require(command.offset == gate.offset + first * DrawGate.ArgumentBytes)
        }

        Memory.copy(ref constants, commands.pushConstantData().buffer, #sizeof(Shading.ForwardPush))
        Swag.require((constants.drawSlots != 0) == placed)
        Swag.require(not placed or constants.draw == 0)
    }

    // Clearing the world retires its per-frame slot buffers. A later world can
    // create them again and draw the same placements.
    world.clear()
    expect renderer.render(ref world, camera, target, {})
    Swag.require(device.kinds[buffer - 1] == .Free and renderer.drawSlots.buffers.isEmpty())
    world.extract(ref scene)
    expect renderer.render(ref world, camera, target, {})
    let restored = device.lastPassInto(.Rgba16Float)
    var restoredInstances = 0_u32
    for command in restored.commands where command.kind == .DrawIndexed
    {
        restoredInstances += command.instances
    }
    Swag.require(restoredInstances == Places)
}

// Deformed placements of one primitive share a draw, with one range per instance. A mirrored
// placement keeps its own pipeline and reusing a slot refreshes the range even at the same pose.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.settings.neutralLighting = true
    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)

    var scene     = screenCube()
    let primitive = ref scene.meshes[0].primitives[0]
    var skin:  SkinInfluences
    var morph: MorphTarget
    for _ in primitive.positions.count
    {
        let joints: [4] u16 = [0, 0, 0, 0]
        skin.joints.add(joints)
        skin.weights.add({1, 0, 0, 0})
        morph.positions.add({0, 1, 0})
    }

    primitive.influences.add(#move skin)
    primitive.targets.add(#move morph)
    scene.nodes.clear()
    scene.roots.clear()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)

    let middle   = Matrix4x4.createTranslation({2, 0, 0})
    let left     = world.addDeformed(0, Matrix4x4.createIdentity(), jointCount: 1, weightCount: 2)
    let right    = world.addDeformed(0, middle, jointCount: 2, weightCount: 1)
    let mirror   = Matrix4x4.createScale({-1, 1, 1}).multiplied(Matrix4x4.createTranslation({4, 0, 0}))
    let mirrored = world.addDeformed(0, mirror, jointCount: 1, weightCount: 1)
    var camera: OrbitCamera
    camera.fit(world.bounds())
    expect renderer.render(ref world, camera, target, {})

    let pass = device.lastPassInto(.Rgba16Float)
    var merged, singles: u32
    for command in pass.commands where command.kind == .DrawIndexed
    {
        if command.instances == 2
        {
            merged += 1
        }
        else if command.instances == 1
        {
            singles += 1
        }
    }

    Swag.require(merged == 1 and singles == 1)
    let leftRecord   = renderer.drawTable().records[left.slot].deformation
    let rightRecord  = renderer.drawTable().records[right.slot].deformation
    let mirrorRecord = renderer.drawTable().records[mirrored.slot].deformation
    Swag.require(Swag.vecAll(leftRecord == [0, 1, 3, 2]))
    Swag.require(Swag.vecAll(rightRecord == [4, 2, 10, 1]))
    Swag.require(Swag.vecAll(mirrorRecord == [11, 1, 14, 1]))

    world.remove(right)
    let replacement = world.addDeformed(0, middle, jointCount: 4, weightCount: 5)
    Swag.require(replacement.slot == right.slot)
    expect renderer.render(ref world, camera, target, {})
    Swag.require(Swag.vecAll(renderer.drawTable().records[replacement.slot].deformation == [15, 4, 27, 5]))
}
