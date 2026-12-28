#global private

using Core

#test
{
    var attempts: u32
    let open = func|ref attempts|()->ParallelAutoLease fail
    {
        attempts += 1
        fail VulkanStartupError{"There is no GPU to open in this fixture", reason: .NoLoader}
    }
    let idle = func||(_: *ParallelAutoScope) fail
    {
        Swag.require(parallelAutoFillState() == .Cold)
    }
    expect withParallelAutoScope(open, idle)
    Swag.require(attempts == 0)

    let exercise = func||(_: *ParallelAutoScope) fail
    {
        var values: [3] u32 = [7, 8, 9]
        for _ in 2
        {
            requireError(try parallelAutoFill(values, 0, 10, 3), VulkanStartupError,
                         "There is no GPU to open in this fixture")
            Swag.require(parallelAutoFillState() == .Unavailable)
            Swag.require(values[0] == 7 and values[1] == 8 and values[2] == 9)
        }
    }
    expect withParallelAutoScope(open, exercise)
    Swag.require(attempts == 1 and parallelAutoFillState() == .Cold)
    expect withParallelAutoScope(open, exercise)
    Swag.require(attempts == 2 and parallelAutoFillState() == .Cold)
}

private struct InvalidAutoFill
{
    values: Canvas.Elements!{u32}
}

#[Swag.Shader.Compute]
private func invalidAutoFill(push: InvalidAutoFill)
{
    push.values[0] = 100
    push.values[100] = 200
}

#test
{
    var opens, closes: u32
    let open = func|ref opens, ref closes|()->ParallelAutoLease fail
    {
        opens += 1
        if opens == 1
        {
            fail Errors.BadParameterError{"Transient open failure"}
        }

        let device = try CpuDevice.open({checkShaders: true})
        let release = func|device, ref closes|()
        {
            CpuDevice.close(device)
            closes += 1
        }
        return {device: device, release: release}
    }

    let exercise = func||(session: *ParallelAutoScope) fail
    {
        var values: [5] u32 = [1, 2, 3, 4, 5]
        requireError(try parallelAutoFill(values, 0, 7, 11), Errors.BadParameterError, "Transient open failure")
        Swag.require(values[0] == 1 and parallelAutoFillState() == .Cold)
        expect parallelAutoFill(values, 0, 7, 11)
        Swag.require(parallelAutoFillState() == .PipelineReady)

        let unused = func||()->ParallelAutoLease fail { fail Errors.BadParameterError{"An idle nested scope must not open a device"} }
        let idle = func||(_: *ParallelAutoScope) fail { Swag.require(parallelAutoFillState() == .Cold) }
        expect withParallelAutoScope(unused, idle)
        Swag.require(parallelAutoFillState() == .PipelineReady)

        // A nested failure restores the parent before the child's release
        // hook runs, even though the child already opened its own context.
        var releases: u32
        let child = func|ref releases|()->ParallelAutoLease fail
        {
            let device = try CpuDevice.open({checkShaders: true})
            let release = func|device, ref releases|()
            {
                let parent = parallelAutoComputeStats()
                Swag.require(parent.state == .PipelineReady and parent.compute.readbackBytes == 20)
                CpuDevice.close(device)
                releases += 1
            }
            return {device: device, release: release}
        }
        let abort = func||(_: *ParallelAutoScope) fail
        {
            Swag.require(parallelAutoFillState() == .Cold)
            var one: [1] u32
            try parallelAutoFill(one, 0, 3, 5)
            Swag.require(one[0] == 3)
            fail Errors.BadParameterError{"Nested scope body failure"}
        }
        requireError(try withParallelAutoScope(child, abort), Errors.BadParameterError, "Nested scope body failure")
        Swag.require(releases == 1 and parallelAutoFillState() == .PipelineReady)

        // A newly started thread has no access to the caller's active lease.
        var worker: Threading.Thread
        expect worker.init(func||(_: *const Threading.Thread)
        {
            Swag.require(parallelAutoFillState() == .Cold)
        })
        expect worker.start()
        worker.wait()
        Swag.require(parallelAutoFillState() == .PipelineReady)

        let bind = func||(into: Canvas.Elements!{u32})->InvalidAutoFill => {into}
        requireError(try session.compute.dispatchToBuffer(invalidAutoFill, values, bind), ShaderFaultError)
        Swag.require(values[0] == 7 and values[4] == 51 and parallelAutoFillState() == .PipelineReady)
        expect parallelAutoFill(values, 1, 13, 3)
        for value, i in values
        {
            Swag.require(value == 13 + 3 * (1 + cast(u32, i)))
        }

        let report = parallelAutoComputeStats()
        Swag.require(report.state == .PipelineReady and report.deviceName == "SoftGpu CPU")
        let stats = report.compute
        Swag.require(stats.pipelinesCreated == 2 and stats.pipelineReuses == 1 and stats.submissions == 2)
        Swag.require(stats.uploadBytes == 20 and stats.readbackBytes == 40)
        fail Errors.BadParameterError{"Scope body failure"}
    }

    requireError(try withParallelAutoScope(open, exercise), Errors.BadParameterError, "Scope body failure")
    Swag.require(opens == 2 and closes == 1 and parallelAutoFillState() == .Cold)
}
