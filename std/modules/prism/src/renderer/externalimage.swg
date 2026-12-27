#global internal


// Exports a shared color target for the painter, transferring all three handles to the image.
func exportPainterImage(device: *VulkanDevice, target: *const Gpu.VulkanSharedTarget)->Pixel.ExternalImage fail
{
    let image = try device.exportSharedTarget(target)
    #static if #os == Swag.TargetOs.Windows
    {
        const HandleType = Pixel.ExternalImageHandleType.Win32Opaque
    }
    else
    {
        const HandleType = Pixel.ExternalImageHandleType.OpaqueFileDescriptor
    }

    return {handleType: HandleType,
            memoryHandle: image.memory, readyHandle: image.ready, reusableHandle: image.reusable,
            memorySize: image.memorySize, deviceUuid: image.deviceUuid, driverUuid: image.driverUuid,
            width: cast(s32, image.width), height: cast(s32, image.height)}
}
