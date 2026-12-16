#global internal

// Opens a CPU device for a functional test, with a private shader cache directory.
func openCpuTestDevice()->*CpuDevice fail
{
    return try CpuDevice.openTest()
}

func closeCpuTestDevice(device: *CpuDevice)
{
    CpuDevice.close(device)
}
