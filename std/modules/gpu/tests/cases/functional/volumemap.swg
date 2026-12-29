#global private
#global #[Swag.StrictSafety]

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    Swag.require(verifyVolumeMapDevice(device))
}
