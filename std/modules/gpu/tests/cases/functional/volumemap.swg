#global private

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    verifyVolumeMapDevice(device)
}
