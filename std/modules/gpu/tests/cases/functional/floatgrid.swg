#global private

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    Swag.require(verifyFloatGridDevice(device))
}
