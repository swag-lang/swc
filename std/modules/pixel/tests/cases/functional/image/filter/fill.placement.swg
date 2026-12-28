#global private

using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    let start = device.stats()
    let color = Color.fromArgb(127_u8, 217_u8, 53_u8, 101_u8)
    for format in PackedRearrangeTestFormats
    {
        let source = rearrangeInput(format, 13, 9)
        for association in [AlphaMode.Straight, .Premultiplied] where association == .Straight or format.hasAlpha()
        {
            var actual = Image.create(source.width, source.height, format, alphaMode: association)
            actual.setColorEncoding(source.colorEncoding)
            actual.metadata = source.metadata
            Slice.copy(actual.pixels.toSlice(), source.pixels.toSlice())
            let address = actual.pixels.storage()
            var expected = actual
            expected.fill(color)
            expect actual.fillGpu(color, device)
            assertRearrangedImage(ref actual, ref expected)
            Swag.require(actual.pixels.storage() == address)
            expected.clear()
            expect actual.clearGpu(device)
            assertRearrangedImage(ref actual, ref expected)
            Swag.require(actual.pixels.storage() == address)
        }
    }
    let after = device.stats()
    Swag.require(after.dispatches > start.dispatches and after.copies - start.copies == after.dispatches - start.dispatches)
}

#test
{
    var image = rearrangeInput(.BGRA8, 7, 9)
    let color = Color.fromArgb(33_u8, 53_u8, 89_u8, 109_u8)
    var expected = image
    expected.fill(color)
    Swag.require((expect image.fill(color, .Auto)) == .Cpu)
    assertRearrangedImage(ref image, ref expected)
    expected.clear()
    Swag.require((expect image.clear(.Cpu)) == .Cpu)
    assertRearrangedImage(ref image, ref expected)
    var failure: Swag.Error
    var invalid: Image
    discard catch invalid.fill(color, .Gpu) into failure
    Swag.require(failure.value() is ImageProcessingError)
    discard catch invalid.clear(.Gpu) into failure
    Swag.require(failure.value() is ImageProcessingError)
}
