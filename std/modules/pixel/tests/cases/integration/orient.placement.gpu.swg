#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let device = expect Gpu.VulkanDevice.open({requireHardwareCompute: true, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)

    for format in PackedRearrangeTestFormats
    {
        let input = rearrangeInput(format, 7, 9)
        for orientation in 9_u32
        {
            var image = input
            let reference = input.oriented(orientation)
            let actual = expect image.orient(orientation, .Gpu, device)
            Swag.require(actual == .Gpu)
            assertRearrangedImage(ref image, ref reference)
        }
    }

    Swag.require(device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let device = expect Gpu.VulkanDevice.open({requireHardwareCompute: true, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    for format in PackedRearrangeTestFormats
    {
        let input = rearrangeInput(format, 9, 7)
        let flipped = input.flipped()
        let mirrored = input.mirrored()
        var image = input
        Swag.require((expect image.flip(.Gpu, device)) == .Gpu)
        assertRearrangedImage(ref image, ref flipped)
        let copy = expect input.flipped(.Gpu, device)
        Swag.require(copy.placement == .Gpu)
        assertRearrangedImage(ref copy.image, ref flipped)
        image = input
        Swag.require((expect image.mirror(.Gpu, device)) == .Gpu)
        assertRearrangedImage(ref image, ref mirrored)
        let mirror = expect input.mirrored(.Gpu, device)
        Swag.require(mirror.placement == .Gpu)
        assertRearrangedImage(ref mirror.image, ref mirrored)
        for angle in [Image.Rotation.Clockwise90, .HalfTurn, .Clockwise270]
        {
            let reference = input.rotated(angle)
            let turned = expect input.rotated(angle, .Gpu, device)
            Swag.require(turned.placement == .Gpu)
            assertRearrangedImage(ref turned.image, ref reference)
            image = input
            Swag.require((expect image.rotate(angle, .Gpu, device)) == .Gpu)
            assertRearrangedImage(ref image, ref reference)
        }
        for orientation in [0_u32, 1, 2, 5, 6, 8, 9]
        {
            let oriented = expect input.oriented(orientation, .Gpu, device)
            let reference = input.oriented(orientation)
            Swag.require(oriented.placement == .Gpu)
            assertRearrangedImage(ref oriented.image, ref reference)
        }
    }
    Swag.require(device.stats().validationMessages == 0)
}
