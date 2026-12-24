#global private

using Core, Core.Math

// Traces a row of rays along z through the top level of an entry, or of an address, and writes the
// distance of the closest hit and its custom index.
const TraceCompute = """
                     #extension GL_EXT_buffer_reference_uvec2 : require
                     layout(local_size_x = 4) in;
                     PRISM_PUSH_CONSTANTS { uvec2 address; uint scene; uint slot; } pc;
                     PRISM_BUFFER(OutWords) { vec2 hits[]; } PRISM_BUFFER_INSTANCE(outBuffers);
                     PRISM_ACCELERATION_STRUCTURES(scenes);
                     void main()
                     {
                         uint index = gl_GlobalInvocationID.x;
                         vec3 origin = vec3(float(index) + 0.25, 0.25, -1.0);
                         rayQueryEXT query;
                         if (pc.address != uvec2(0))
                             rayQueryInitializeEXT(query, accelerationStructureEXT(pc.address), 0, 0xFF, origin, 0.0, vec3(0, 0, 1), 100.0);
                         else
                             rayQueryInitializeEXT(query, scenes[pc.scene], 0, 0xFF, origin, 0.0, vec3(0, 0, 1), 100.0);
                         while (rayQueryProceedEXT(query)) {}
                         vec2 hit = vec2(-1.0);
                         if (rayQueryGetIntersectionTypeEXT(query, true) != 0)
                             hit = vec2(rayQueryGetIntersectionTEXT(query, true), rayQueryGetIntersectionInstanceCustomIndexEXT(query, true));
                         prismBuffer(outBuffers, pc.slot).hits[index] = hit;
                     }
                     """

// Push constants of `TraceCompute`.
struct TracePush
{
    address: u64
    scene:   u32
    slot:    u32
}

// A buffer that acceleration structures read, written by the test.
func inputBuffer(gpu: IDevice, bytes: [..] const u8)->BufferHandle fail
{
    return try gpu.createBuffer(BufferDesc{size: bytes.count, usage: .AccelerationInput}, bytes)
}

// What the tests below trace: a device, the pipeline and its results.
struct TraceRig
{
    device:   *CpuDevice
    pipeline: PipelineHandle
    output:   BufferHandle
    slot:     u32
}

impl TraceRig
{
    func open()->TraceRig fail
    {
        let device       = try openCpuTestDevice(rayQuery: true)
        let gpu: IDevice = device
        let pipeline     = try gpu.createComputePipeline(ComputePipelineDesc{shaders: {glslCompute: TraceCompute, name: "test.TraceCompute"}, pushConstantBytes: 16})
        let output       = try gpu.createBuffer(BufferDesc{size: 64, usage: .Storage, memory: .Upload}, [])
        let slot         = (try gpu.createBufferDescriptor(output, 0, 0)).index
        return {device, pipeline, output, slot}
    }

    // Traces eight rays and requires their distances and custom indices, -1 for a miss.
    mtd requireHits(commands: *CommandList, address: u64, scene: u32, expected: [16] f32, loc = #callerlocation)
    {
        let gpu: IDevice = .device
        commands.setPipeline(.pipeline)
        commands.setPushConstants(TracePush{address, scene, .slot})
        commands.dispatch(2)
        discard expect submitList(gpu, commands)
        let mapped = expect gpu.mapBuffer(.output)
        for index in 16
        {
            let value = deref cast(*const f32, mapped.buffer + index * 4)
            if value != expected[index]
            {
                Console.println(Format.toString("ray %: got % expected %", index / 2, value, expected[index]))
            }

            Swag.require(value == expected[index], "a ray differs", loc)
        }

        commands.clear()
    }
}

// Structures are built from vertices of a stride, with 16-bit indices or without, placed by the
// records of the instances, traced by descriptor and by address, and updated in place.
#test
{
    let rig = expect TraceRig.open()
    defer closeCpuTestDevice(rig.device)
    let gpu: IDevice = rig.device
    Swag.require(gpu.features().rayQuery and gpu.features().maxBindlessAccelerationStructures > 0)

    // Two triangles of right angle at (0, 0) and (1, 0), one unit apart in z; indices reverse them.
    var vertices:   [6] [4] f32 = [[0, 0, 0, 9], [1, 0, 0, 9], [0, 1, 0, 9], [1, 0, 1, 9], [2, 0, 1, 9], [1, 1, 1, 9]]
    let indices:    [7] u16     = [0xFFFF, 5, 4, 3, 2, 1, 0]
    let vertexBuffer            = expect inputBuffer(gpu, Swag.makeSlice(cast(*const u8, ref vertices), #sizeof(vertices)))
    let indexBuffer             = expect inputBuffer(gpu, Swag.makeSlice(cast(*const u8, ref indices), #sizeof(indices)))
    let geometries: [2] AccelerationGeometry = [{vertexBuffer: vertexBuffer, vertexStride: 16, vertexCount: 3},
                                                {vertexBuffer: vertexBuffer, vertexStride: 16, vertexCount: 6, indexBuffer: indexBuffer, indexOffset: 2, indexFormat: .U16, indexCount: 3}]
    let mesh    = expect gpu.createAccelerationStructure({geometries: geometries, allowUpdate: true})
    let address = gpu.accelerationStructureAddress(mesh)
    Swag.require(address != 0)

    let instances: [3] AccelerationInstance = [AccelerationInstance.from(Matrix4x4.createIdentity(), address, customIndex: 5),
                                               AccelerationInstance.from(Matrix4x4.createTranslation({4, 0, 2}), address, customIndex: 0xFF_FFFF),
                                               AccelerationInstance.from(Matrix4x4.createTranslation({6, 0, 0}), address, customIndex: 7)]
    let instanceBuffer = expect inputBuffer(gpu, Swag.makeSlice(cast(*const u8, ref instances), #sizeof(instances)))
    let scene = expect gpu.createAccelerationStructure({level: .Top, instanceBuffer: instanceBuffer, maxInstances: 3, allowUpdate: true})
    let entry = expect gpu.createAccelerationStructureDescriptor(scene)
    Swag.require(entry.kind == .AccelerationStructure and entry.index != 0)

    var commands: CommandList
    commands.buildAccelerationStructure(mesh)
    commands.barrier(Barrier.ofAccelerationStructure(mesh, .AccelerationWrite, .AccelerationRead))
    commands.buildAccelerationStructure(scene, 2)
    rig.requireHits(ref commands, 0, entry.index, [1, 5, 2, 5, -1, -1, -1, -1, 3, 16777215, 4, 16777215, -1, -1, -1, -1])

    // Zero instances mean every one.
    commands.buildAccelerationStructure(scene)
    rig.requireHits(ref commands, gpu.accelerationStructureAddress(scene), 0, [1, 5, 2, 5, -1, -1, -1, -1, 3, 16777215, 4, 16777215, 1, 7, 2, 7])

    // The vertices moved.
    for index in 3
    {
        vertices[index][2] = 0.5
    }

    expect gpu.writeBuffer(vertexBuffer, 0, Swag.makeSlice(cast(*const u8, ref vertices), #sizeof(vertices)))
    commands.updateAccelerationStructure(mesh)
    commands.updateAccelerationStructure(scene, 2)
    rig.requireHits(ref commands, 0, entry.index, [1.5, 5, 2, 5, -1, -1, -1, -1, 3.5, 16777215, 4, 16777215, -1, -1, -1, -1])
    gpu.destroyDescriptor(entry)
    gpu.destroyAccelerationStructure(scene)
    gpu.destroyAccelerationStructure(mesh)
    Swag.require(gpu.accelerationStructureAddress(mesh) == 0)
}

// What a device refuses: buffers of another usage or too short, updates it was not told of, bottom
// levels that are not there, and a trace of a structure that was not built.
#test
{
    let rig = expect TraceRig.open()
    defer closeCpuTestDevice(rig.device)
    let gpu: IDevice = rig.device

    func build(gpu: IDevice, structure: AccelerationStructureHandle, count: u32 = 0, update: bool = false)->String
    {
        var commands: CommandList
        if update
        {
            commands.updateAccelerationStructure(structure, count)
        }
        else
        {
            commands.buildAccelerationStructure(structure, count)
        }

        var outcome: Swag.Error
        discard catch submitList(gpu, ref commands) into outcome
        let err = outcome.value()
        return err ? String.from(Errors.message(err)) : String{}
    }

    let floats: [9] f32 = [0, 0, 0, 1, 0, 0, 0, 1, 0]
    let bytes = Swag.makeSlice(cast(*const u8, ref floats), #sizeof(floats))
    let input = expect inputBuffer(gpu, bytes)
    let plain = expect gpu.createBuffer(BufferDesc{size: 36, usage: .Storage}, bytes)
    let wrong:  [1] AccelerationGeometry = [{vertexBuffer: plain, vertexCount: 3}]
    requireError(try gpu.createAccelerationStructure({geometries: wrong}), message: "an acceleration structure reads a buffer without the usage AccelerationInput, or past its end")
    requireError(try gpu.createAccelerationStructure({}), message: "a bottom level holds at least one geometry")
    requireError(try gpu.createAccelerationStructure({level: .Top, instanceBuffer: input}), message: "a top level holds at least one instance, from an offset that is a multiple of 16")

    let long: [1] AccelerationGeometry = [{vertexBuffer: input, vertexCount: 6}]
    let outside = expect gpu.createAccelerationStructure({geometries: long})
    Swag.require(build(gpu, outside).contains("a vertex of an acceleration structure leaves its buffer"))

    let good:   [1] AccelerationGeometry = [{vertexBuffer: input, vertexCount: 3}]
    let mesh                             = expect gpu.createAccelerationStructure({geometries: good})
    let record: [1] AccelerationInstance = [AccelerationInstance.from(Matrix4x4.createIdentity(), gpu.accelerationStructureAddress(mesh))]
    let instances                        = expect inputBuffer(gpu, Swag.makeSlice(cast(*const u8, ref record), #sizeof(record)))
    let scene                            = expect gpu.createAccelerationStructure({level: .Top, instanceBuffer: instances, maxInstances: 2})
    Swag.require(build(gpu, scene, 1).contains("names no bottom level that was built"))
    Swag.require(build(gpu, mesh, update: true).contains("not created with allowUpdate"))
    Swag.require(build(gpu, mesh).isEmpty())
    Swag.require(build(gpu, mesh, update: true).contains("not created with allowUpdate"))
    Swag.require(build(gpu, scene).contains("leave their buffer"))
    Swag.require(build(gpu, scene, 3).contains("more instances than"))
    requireError(try gpu.createAccelerationStructureDescriptor(mesh), message: "rays trace top level acceleration structures only")

    // The failed builds left nothing to trace, which the checks of the shader report.
    let entry = expect gpu.createAccelerationStructureDescriptor(scene)
    var commands: CommandList
    commands.setPipeline(rig.pipeline)
    commands.setPushConstants(TracePush{0, entry.index, rig.slot})
    commands.dispatch(1)
    var outcome: Swag.Error
    discard catch submitList(gpu, ref commands) into outcome
    let err = outcome.value()
    Swag.require(err != null and String.from(Errors.message(err)).contains("not bound or not built"))
}
