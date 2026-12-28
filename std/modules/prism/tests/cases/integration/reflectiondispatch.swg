#global private

using Core

const MissReplay = """
    struct MissReplayPush
    {
        misses, visits, count, finalize: u32
    }

    groupshared var MissBase: u32

    #[Swag.Shader.Compute(64)]
    func compactMisses(push: MissReplayPush)
    {
        let lane  = Swag.Shader.localInvocationId().x
        let first = reflectionMissLane() - lane
        if first >= push.count
        {
            return
        }

        let count = Swag.min(push.count - first, 64_u32)
        if lane == 0
        {
            MissBase = reserveReflectionMisses(push.misses, count, push.finalize)
        }

        Swag.Shader.workgroupBarrier()
        if lane < count
        {
            writableAt!{u32}(push.misses)[ReflectionMissOffset + MissBase + lane] = first + lane
        }
    }

    #[Swag.Shader.Compute(64)]
    func visitMisses(push: MissReplayPush)
    {
        let index = reflectionMissLane()
        if index < bufferAt!{ReflectionMissHeader}(push.misses)[0].count
        {
            let cell = bufferAt!{u32}(push.misses)[ReflectionMissOffset + index]
            let visits = writableAt!{u32}(push.visits)
            discard Swag.Shader.atomicAdd(ref visits[cell], 1)
        }
    }
    """

struct MissReplayPush
{
    misses, visits, count, finalize: u32
}

// Replays the indirect dispatch boundary with the real grid calculation and lane mapping.
// Count visits by cell to detect duplicate visits, omissions and writes beyond the list.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    const Boundary = Shading.ReflectionSingleRowCapacity
    const Largest  = 8294400_u32
    const HeaderSize = #sizeof(Shading.ReflectionMissHeader)
    const Bytes = (cast(u64, Largest) + 1) * #sizeof(u32)
    if gpu.features().maxStorageBufferBytes < Bytes + HeaderSize
    {
        reportSkippedCase()
        return
    }

    let misses = expect gpu.createBuffer({size: Bytes + HeaderSize, usage: .Storage | .Indirect | .CopySource}, [])
    let visits = expect gpu.createBuffer({size: Bytes, usage: .Storage | .CopySource}, [])
    let readback = expect gpu.createBuffer({size: Bytes + HeaderSize, usage: .CopyDest, memory: .Readback}, [])
    let missEntry = expect gpu.createBufferDescriptor(misses, 0, 0)
    let visitEntry = expect gpu.createBufferDescriptor(visits, 0, 0)
    defer gpu.destroyBuffer(misses)
    defer gpu.destroyBuffer(visits)
    defer gpu.destroyBuffer(readback)
    defer gpu.destroyDescriptor(missEntry)
    defer gpu.destroyDescriptor(visitEntry)

    const Files = [SwagScreenSpace, SwagReflections]
    const Compact = #run testStage("compactMisses", MissReplay, files: Files)
    const Visit   = #run testStage("visitMisses", MissReplay, files: Files)
    let grid = expect gpu.createComputePipeline({shaders: TracedReflections.ClearShaders, pushConstantBytes: ScreenDispatch.PushConstantBytes})
    let compact = expect gpu.createComputePipeline({shaders: {compute: Compact, name: "test.reflection.compact"}, pushConstantBytes: #sizeof(MissReplayPush)})
    let visit = expect gpu.createComputePipeline({shaders: {compute: Visit, name: "test.reflection.visit"}, pushConstantBytes: #sizeof(MissReplayPush)})
    defer gpu.destroyPipeline(grid)
    defer gpu.destroyPipeline(compact)
    defer gpu.destroyPipeline(visit)

    const Counts = [0_u32, 1, Boundary, Boundary + 1, Largest]
    var commands: CommandList
    for count, run in Counts
    {
        let groups = (count + 63) / 64
        let finalize = count > Boundary
        let bytes = (cast(u64, count) + 1) * #sizeof(u32)
        commands.clear()
        if run != 0
        {
            commands.barrier(Barrier.ofBuffer(readback, .HostRead, .CopyDest))
        }

        commands.barrier(Barrier.ofBuffer(misses, .AnyRead, .ShaderWrite))
        commands.barrier(Barrier.ofBuffer(visits, .AnyRead, .ShaderWrite))
        commands.setPipeline(grid)
        commands.setPushConstants(Shading.ReflectionClearPush{misses: missEntry.index})
        commands.dispatch(1)
        if groups
        {
            commands.barrier(Barrier.ofBuffer(misses, .ShaderWrite, .ShaderWrite))
            commands.setPipeline(compact)
            commands.setPushConstants(MissReplayPush{missEntry.index, visitEntry.index, count, cast(u32, finalize)})
            commands.dispatch(Math.min(groups, 1024), (groups + 1023) / 1024)
        }

        if finalize
        {
            commands.barrier(Barrier.ofBuffer(misses, .ShaderWrite, .ShaderWrite))
            commands.setPipeline(grid)
            commands.setPushConstants(Shading.ReflectionClearPush{misses: missEntry.index, finalize: 1})
            commands.dispatch(1)
        }

        commands.barrier(Barrier.ofBuffer(misses, .ShaderWrite, .AnyRead))
        commands.setPipeline(visit)
        commands.setPushConstants(MissReplayPush{missEntry.index, visitEntry.index})
        commands.dispatchIndirect(misses)
        commands.barrier(Barrier.ofBuffer(misses, .AnyRead, .CopySource))
        commands.barrier(Barrier.ofBuffer(visits, .ShaderWrite, .CopySource))
        commands.copyBuffer(misses, 0, readback, 0, HeaderSize)
        commands.copyBuffer(visits, 0, readback, HeaderSize, bytes)
        commands.barrier(Barrier.ofBuffer(misses, .CopySource, .AnyRead))
        commands.barrier(Barrier.ofBuffer(visits, .CopySource, .AnyRead))
        commands.barrier(Barrier.ofBuffer(readback, .CopyDest, .HostRead))
        let ticket = expect submitList(gpu, ref commands)
        expect gpu.wait(ticket)

        expect gpu.invalidateBuffer(readback, 0, HeaderSize + bytes)
        let data = expect gpu.mapBuffer(readback)
        let header = cast(*const Shading.ReflectionMissHeader, data.buffer)
        let rows = count > Boundary ? 2_u32 : 1_u32
        Swag.require(header.groupsX == (groups + rows - 1) / rows)
        Swag.require(header.groupsY == rows and header.groupsZ == 1 and header.count == count,
                     Format.toString("for % misses, read grid % by % by % and count %", count, header.groupsX, header.groupsY, header.groupsZ, header.count))

        let words = Swag.makeSlice(cast([*] const u32, data.buffer + HeaderSize), count + 1)
        for previous in 1 until run + 1
        {
            for value in words[Counts[previous - 1] until Counts[previous]]
            {
                Swag.require(value == run - previous + 1)
            }
        }

        Swag.require(words[count] == 0)
    }

    Swag.require(device.stats().stateMismatches == 0)
}
