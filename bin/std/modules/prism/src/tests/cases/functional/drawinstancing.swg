#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Draws of one primitive in several places become one instanced draw, which reads the instance
// of each place from the frame's draw slot table.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {cook: {enabled: false}})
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
    var constants: ForwardConstants
    var draws     = 0
    var instances = 0_u32
    for command in pass.commands
    {
        switch command.kind
        {
        case .SetPushConstants where command.dataSize == #sizeof(ForwardConstants):
            Memory.copy(ref constants, (unwrap pass.uniforms.buffer) + command.dataOffset, #sizeof(ForwardConstants))
        case .DrawIndexed:
            draws += 1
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
    Swag.require((cast(u64, constants.drawIndex) + Places) * #sizeof(u32) <= bytes.count)
    var seen: [4] bool
    for position in Places
    {
        var slot: u32
        Memory.copy(ref slot, (unwrap bytes.buffer) + (cast(u64, constants.drawIndex) + position) * #sizeof(u32), #sizeof(u32))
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
}
