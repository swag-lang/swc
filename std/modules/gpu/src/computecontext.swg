#global public

using Core

private struct ComputePipelineEntry
{
    shader:   *const Swag.ShaderCode
    pipeline: PipelineHandle
}

// Prepares and records compute dispatches on a borrowed [[Gpu.IDevice]] without a render target.
//
// Open once and use from one thread. Use [[Gpu.CommandList]] to order resources before and after the
// dispatch. Binding the descriptors, managing the submitted command lists and waiting for their
// tickets remain the caller's responsibility.
#[Swag.Opaque, Swag.NoCopy]
struct ComputeContext
{
    device:    maybe IDevice
    pipelines: Array!{ComputePipelineEntry}
}

impl ComputeContext
{
    // Borrows a device until [[Gpu.ComputeContext.close]].
    mtd open(device: IDevice) fail
        where .device keeps device
    {
        if .device
        {
            fail Errors.BadParameterError{"The compute context is already open"}
        }

        if not device.features().compute
        {
            fail Errors.BadParameterError{"The device does not support compute pipelines"}
        }

        .device = device
    }

    // Releases the prepared pipelines. Retire command lists using them before closing the context.
    mtd close()
    {
        if let device = .device
        {
            for entry in .pipelines
            {
                device.destroyPipeline(entry.pipeline)
            }
        }

        deref me = {}
    }

    // Records a shader to run over the given number of invocations in each dimension.
    //
    // The shader must be a compute stage, with a workgroup size for each dimension and a
    // push constant block of the size of `push`. Pass the same type as in the shader declaration.
    // The shader must skip trailing invocations when a workgroup crosses the extent.
    // Dimension zero leaves the list unchanged. On failure the list is unchanged.
    // The list copies the push constants. Keep the shader code alive and immutable until close.
    mtd dispatch!{T}(commands: *CommandList, shader: *const Swag.ShaderCode, push: T, width: u32, height: u32 = 1, depth: u32 = 1) fail
        where ends commands.commands
        where .pipelines keeps shader
    {
        if width == 0 or height == 0 or depth == 0
        {
            return
        }

        try checkComputeDispatch(shader, #sizeof(T))
        let pipeline = try .pipelineOf(shader)
        recordComputeDispatch(commands, pipeline, shader, push, width, height, depth)
    }
}

private impl ComputeContext
{
    mtd pipelineOf(shader: *const Swag.ShaderCode)->PipelineHandle fail
        where .pipelines keeps shader
    {
        let device = .device
        if not device
        {
            fail Errors.BadParameterError{"The compute context must be open before dispatch"}
        }

        for entry in .pipelines where entry.shader.constantSize == shader.constantSize and entry.shader.name == shader.name
        {
            if Slice.equals(entry.shader.words, shader.words)
            {
                return entry.pipeline
            }
        }

        let pipeline = try device.createComputePipeline({shaders: {compute: shader}})
        .pipelines.add({shader, pipeline})
        return pipeline
    }
}

// Checks the dynamic path before a dispatch changes its list.
internal func checkComputeDispatch(shader: *const Swag.ShaderCode, pushSize: u64) fail
{
    if shader.stage != .Compute or shader.words.count == 0
    {
        fail Errors.BadParameterError{"Dispatch requires compiled compute shader code"}
    }

    if shader.workgroup[0] == 0 or shader.workgroup[1] == 0 or shader.workgroup[2] == 0
    {
        fail Errors.BadParameterError{"A compute workgroup must have nonzero dimensions"}
    }

    if shader.constantSize != pushSize
    {
        fail Errors.BadParameterError{"The push constant size differs from the compute shader declaration"}
    }
}

// Records the validated pipeline, block and grid after the caller has ordered its resources.
internal func recordComputeDispatch!{T}(commands: *CommandList, pipeline: PipelineHandle, shader: *const Swag.ShaderCode,
                                         push: T, width, height, depth: u32)
    where ends commands.commands
{
    commands.setPipeline(pipeline)
    #static if #sizeof(T)
    {
        commands.setPushConstants(push)
    }

    commands.dispatchInvocations(shader, width, height, depth)
}
