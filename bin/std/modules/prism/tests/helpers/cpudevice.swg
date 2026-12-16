#global internal

// Opens a CPU device for a functional test. The shader cache is private to the run, unless the
// environment variable PRISM_CPU_TEST_CACHE names a directory, which keeps the cooked shaders from
// one run to the next while developing.
func openCpuTestDevice()->*CpuDevice fail
{
    let cache = Env.variable("PRISM_CPU_TEST_CACHE")
    if cache.count
    {
        return try CpuDevice.open({cacheDirectory: cache.toString()})
    }

    return try CpuDevice.openTest()
}

func closeCpuTestDevice(device: *CpuDevice)
{
    CpuDevice.close(device)
}
