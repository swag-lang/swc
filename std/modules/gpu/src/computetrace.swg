#global #[Swag.StrictSafety]
#global public

using Core

private const ComputeKernelTraceLimit = 128_u64
private const ComputeBarrierTraceLimit = 256_u64
private const ComputeCopyTraceLimit = 128_u64

// Compute capabilities of the adapter that recorded a trace.
struct ComputeTraceCapabilities
{
    public readonly
    {
        maxDispatchGroups:                [3] u32
        maxPushConstantBytes:             u32
        maxStorageBufferBytes:            u64
        float32Rte:                       bool
        float32DenormPreserve:            bool
        float32SignedZeroInfNanPreserve:  bool
        shaderInt64:                      bool
        bufferInt64Atomics:               bool
        sharedInt64Atomics:               bool
        timestamps:                       bool
        calibratedTimestamps:             bool
    }
}

// One shader that was recorded, with the provenance of the code used by the pipeline.
struct ComputeKernelTrace
{
    public readonly
    {
        commandIndex:     u64
        shader:           String
        sourceFile:       String
        sourceLine:       u32
        sourceColumn:     u32
        extent:           [3] u32
        groups:           [3] u32
        workgroup:        [3] u32
        parameterBuffer:  bool
        hasResourceInfo:  bool
    }
}

// One whole-resource or subresource barrier actually present in a recorded command list.
struct ComputeBarrierTrace
{
    public readonly
    {
        commandIndex: u64      // Several consecutive barriers can share the same command index.
        change:       Barrier
    }
}

// One buffer copy actually present in a recorded command list.
struct ComputeBufferCopyTrace
{
    public readonly
    {
        commandIndex:       u64
        source:             BufferHandle
        sourceOffset:       u64
        destination:        BufferHandle
        destinationOffset:  u64
        bytes:              u64
    }
}

// An owned snapshot of compute commands and their progress through submission and observation.
//
// Retains the first 128 kernels, first 256 resource barriers and first 128 buffer copies.
// Counts include omitted details and describe recorded commands, including rejected submissions.
// Command indices refer to the recorded list and may start above zero for a context writing to
// a caller's list. Resource handles identify commands without retaining resources.
// Timestamp commands are recorded only when the submission's owner opts into device timing.
struct ComputeCommandTrace
{
    public readonly
    {
        device:          String
        deviceIdentity:  String
        capabilities:    ComputeTraceCapabilities
        stage:           ComputeDispatchStage
        timing:          ComputeTiming
        kernels:         Array!{ComputeKernelTrace}
        transitions:     Array!{ComputeBarrierTrace}
        bufferCopies:    Array!{ComputeBufferCopyTrace}
        dispatches:      u64
        barriers:        u64
        copies:          u64
        omittedKernels:  u64
        omittedBarriers: u64
        omittedCopies:   u64
        submissions:     u64    // Successful submissions made by the owner of the list.
        waits:           u64    // Wait attempts made by the owner of the list.
    }
}

internal impl ComputeCommandTrace
{
    mtd setup(features: DeviceFeatures, measureGpu = false)
        where ends me
    {
        deref me = {device: String.from(features.name), deviceIdentity: String.from(features.identity),
                       timing: ComputeTiming.snapshot(measureGpu ? .Unsubmitted : .Disabled),
                       capabilities: {maxDispatchGroups: features.maxDispatchGroups, maxPushConstantBytes: features.maxPushConstantBytes,
                                      maxStorageBufferBytes: features.maxStorageBufferBytes, float32Rte: features.float32Rte,
                                      float32DenormPreserve: features.float32DenormPreserve,
                                      float32SignedZeroInfNanPreserve: features.float32SignedZeroInfNanPreserve,
                                      shaderInt64: features.shaderInt64, bufferInt64Atomics: features.bufferInt64Atomics,
                                      sharedInt64Atomics: features.sharedInt64Atomics, timestamps: features.timestamps,
                                      calibratedTimestamps: features.calibratedTimestamps}}
    }

    mtd setTiming(state: ComputeTimingState, elapsedNs: u64 = 0, timestampWrites: u32 = 0)
    {
        .timing = ComputeTiming.snapshot(state, elapsedNs, .timing.timestampWrites + timestampWrites)
    }

    mtd addKernel(shader: *const Swag.ShaderCode, extent, groups: [3] u32,
                  commandIndex: u64, parameterBuffer: bool = false)
        where ends .kernels
    {
        if .kernels.count >= ComputeKernelTraceLimit
        {
            .omittedKernels += 1
            return
        }

        .kernels.add({commandIndex: commandIndex, shader: String.from(shader.name), sourceFile: String.from(shader.sourceFile),
                           sourceLine: shader.sourceLine, sourceColumn: shader.sourceColumn, extent: extent, groups: groups,
                           workgroup: shader.workgroup, parameterBuffer: parameterBuffer, hasResourceInfo: shader.hasResourceInfo})
    }

    mtd capture(list: *const CommandList, first: u64 = 0)
        where ends .transitions
        where ends .bufferCopies
    {
        .transitions.clear()
        .bufferCopies.clear()
        .dispatches = 0
        .barriers   = 0
        .copies     = 0
        for ordinal in first until list.commands.count
        {
            let command = list.commands[ordinal]
            switch command.kind
            {
            case .Dispatch:    .dispatches += 1
            case .CopyBuffer:
                .copies += 1
                if .bufferCopies.count < ComputeCopyTraceLimit
                {
                    .bufferCopies.add({commandIndex: ordinal, source: command.buffer, sourceOffset: command.offset,
                                       destination: command.destination, destinationOffset: command.dataOffset, bytes: command.size})
                }
            case .Barrier:
                .barriers += command.count
                let count = Math.min(cast(u64, command.count), ComputeBarrierTraceLimit - .transitions.count)
                if count != 0
                {
                    let start = cast(u64, command.first)
                    let barriers = list.barrierData.toSlice()[start until start + count]
                    for change in barriers
                    {
                        .transitions.add({commandIndex: ordinal, change: deref change})
                    }
                }
            default: break
            }
        }
        .omittedBarriers = .barriers - .transitions.count
        .omittedCopies   = .copies - .bufferCopies.count
    }

    mtd advance(stage: ComputeDispatchStage, submissions: u64 = 0, waits: u64 = 0)
    {
        .stage = stage
        .submissions += submissions
        .waits += waits
    }
}
