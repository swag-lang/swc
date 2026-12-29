#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private
#global #[Swag.StrictSafety]

#[Swag.TestTag("integration.compute.parallel.hardware")]
#test
{
    if Swag.jit()
    {
        return
    }

    let profile = mapFixtureProfile()
    Swag.setParallelComputeProfile(ref profile)
    defer Swag.setParallelComputeProfile(null)
    let device = expect VulkanDevice.open({requireHardwareCompute: true, validation: true})
    defer VulkanDevice.close(device)

    let exercise = func||() fail
    {
        autoMapFixture(13, 0)
        Swag.require(parallelAutoComputeStats().state == .Cold)
        autoMapFixture(147, 9)
        autoMapFixture(219, 11)
        let actual = parallelAutoComputeStats()
        Swag.require(actual.state == .PipelineReady and actual.compute.pipelinesCreated == 1 and actual.compute.pipelineReuses == 1)
        Swag.require(actual.compute.submissions == 2 and actual.compute.waits == 2)
    }
    expect withParallelAutoCompute(exercise, device)
}
