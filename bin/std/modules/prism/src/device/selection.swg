#global public

using Core

// Opens the preferred device of the platform, which today is always OpenGL.
//
// The device belongs to the calling thread; release it there with [[Prism.closeDevice]].
func openDevice()->IDevice fail
{
    let device: IDevice = try OglDevice.open()
    return device
}

// Releases a device opened by [[Prism.openDevice]] and every resource it owns.
func closeDevice(device: IDevice)
{
    switch device
    {
    case OglDevice as ogl:
        OglDevice.close(ogl)
    }
}
