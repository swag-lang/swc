#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Push constants of a pipeline that traces one top level.
struct TraceConstants
{
    scene:  u32
    unused: u32
}

// An instance record has the 64-byte layout of Vulkan and Direct3D 12: the rows of the transform
// for column vectors, the custom index under the mask, the flags in the high byte.
#test
{
    Swag.require(#sizeof(AccelerationInstance) == 64)
    Swag.require(#offsetof(AccelerationInstance.customIndexMask) == 48 and #offsetof(AccelerationInstance.structure) == 56)

    let transform = Matrix4x4.createTranslation({1, 2, 3})
    let instance  = AccelerationInstance.from(transform, 0x1234_5678_9000, customIndex: 7, mask: 0x0F, flags: .CullDisable | .ForceOpaque)
    Swag.require(instance.transform[0] == 1 and instance.transform[5] == 1 and instance.transform[10] == 1)
    Swag.require(instance.transform[3] == 1 and instance.transform[7] == 2 and instance.transform[11] == 3)
    Swag.require(instance.transform[1] == 0 and instance.transform[4] == 0)
    Swag.require(instance.customIndexMask == (7 | (0x0F_u32 << 24)))
    Swag.require(instance.offsetFlags == ((1_u32 | 4) << 24) and instance.structure == 0x1234_5678_9000)
}

// A scene of one mesh: the bottom level is built from its buffers, the top level from instances
// that name it by address, then a compute pass traces the top level through its descriptor. Each
// build finds its structure in `AccelerationWrite` and its inputs in `AccelerationInput`, and an
// update refits a structure created to allow it.
#test
{
    var device:   RecordingDevice
    let gpu:      IDevice = ref device
    let positions         = expect gpu.createBuffer(BufferDesc{size: 36, usage: .Vertex | .AccelerationInput}, [])
    let indices           = expect gpu.createBuffer(BufferDesc{size: 12, usage: .Index | .AccelerationInput}, [])
    let geometry: [1] AccelerationGeometry = [{vertexBuffer: positions, vertexCount: 3, indexBuffer: indices, indexCount: 3}]
    let mesh              = expect gpu.createAccelerationStructure({geometries: geometry, allowUpdate: true})
    let address           = gpu.accelerationStructureAddress(mesh)
    Swag.require(address != 0)

    let instances: [2] AccelerationInstance = [AccelerationInstance.from(Matrix4x4.createIdentity(), address),
                                               AccelerationInstance.from(Matrix4x4.createTranslation({4, 0, 0}), address, customIndex: 1)]
    let instanceBuffer = expect gpu.createBuffer(BufferDesc{size: #sizeof(instances), usage: .AccelerationInput, memory: .Upload},
                                                 Swag.makeSlice(cast(*const u8, ref instances[0]), #sizeof(instances)))
    let scene  = expect gpu.createAccelerationStructure({level: .Top, instanceBuffer: instanceBuffer, maxInstances: 2})
    let traced = expect gpu.createAccelerationStructureDescriptor(scene)
    Swag.require(traced.kind == .AccelerationStructure and traced.index == 1)

    let trace = expect gpu.createComputePipeline({shaders: {glslCompute: "compute"}, pushConstantBytes: 8})
    let slots: [1] RecordedSlot = [{kind: .AccelerationStructure, offset: 0}]
    device.declareSlots(trace, slots)

    var commands: CommandList
    commands.declareExplicit()
    commands.barrier(Barrier.ofBuffer(positions, .AnyRead, .AccelerationInput))
    commands.barrier(Barrier.ofBuffer(indices, .AnyRead, .AccelerationInput))
    commands.barrier(Barrier.ofAccelerationStructure(mesh, .AccelerationRead, .AccelerationWrite))
    commands.buildAccelerationStructure(mesh)
    commands.barrier(Barrier.ofAccelerationStructure(mesh, .AccelerationWrite, .AccelerationRead))
    commands.barrier(Barrier.ofBuffer(instanceBuffer, .AnyRead, .AccelerationInput))
    commands.barrier(Barrier.ofAccelerationStructure(scene, .AccelerationRead, .AccelerationWrite))
    commands.buildAccelerationStructure(scene, 2)
    with var ready = Barrier.ofAccelerationStructure(scene, .AccelerationWrite, .AccelerationRead)
    {
        .afterStages = .Compute
    }

    commands.barrier(ready)
    commands.setPipeline(trace)
    commands.setPushConstants(TraceConstants{scene: traced.index})
    commands.dispatch(8, 8)

    // The skinned mesh moved: refit it in place.
    commands.barrier(Barrier.ofAccelerationStructure(mesh, .AccelerationRead, .AccelerationWrite))
    commands.updateAccelerationStructure(mesh)
    commands.barrier(Barrier.ofAccelerationStructure(mesh, .AccelerationWrite, .AccelerationRead))
    discard expect submitList(gpu, ref commands)
    Swag.require(device.builds == 3 and
                 device.descriptorUses.count == 1 and
                 device.descriptorUses[0].kind == .AccelerationStructure)
    Swag.require(device.stateOf(scene.id) == .AccelerationRead and device.stateOf(positions.id) == .AccelerationInput)

    // A build of a structure left readable is caught, and so is a trace of one being built.
    device.lenient = true
    commands.clear()
    commands.declareExplicit()
    commands.buildAccelerationStructure(scene)
    commands.barrier(Barrier.ofAccelerationStructure(scene, .AccelerationRead, .AccelerationWrite))
    commands.setPipeline(trace)
    commands.setPushConstants(TraceConstants{scene: traced.index})
    commands.dispatch(1)
    commands.barrier(Barrier.ofAccelerationStructure(scene, .AccelerationWrite, .AccelerationRead))
    discard expect submitList(gpu, ref commands)
    Swag.require(device.violations.count == 2)
    Swag.require(device.violations[0] == "an acceleration structure is built in another state")
    Swag.require(device.violations[1] == "an acceleration structure is traced in another state")

    gpu.destroyDescriptor(traced)
    gpu.destroyAccelerationStructure(scene)
    gpu.destroyAccelerationStructure(mesh)
    Swag.require(device.liveEntries(.AccelerationStructure) == 0)
}

// A device without ray queries refuses acceleration structures, and gives them no
// address.
#test
{
    var device: RecordingDevice
    device.featureSet.rayQuery = false
    let gpu:      IDevice = ref device
    let positions         = expect gpu.createBuffer(BufferDesc{size: 36, usage: .AccelerationInput}, [])
    let geometry: [1] AccelerationGeometry = [{vertexBuffer: positions, vertexCount: 3}]
    var error:    Swag.Error
    discard catch gpu.createAccelerationStructure({geometries: geometry}) into error
    Swag.require(Errors.message(error.value()) == "the recording device has no ray queries")
}
