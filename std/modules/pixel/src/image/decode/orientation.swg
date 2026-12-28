#global #[Swag.StrictSafety]

internal impl DecodeOptions
{
    mtd const orientDecodedImage(image: *Image, orientation: u32, keepWorkingBuffer = true) fail
        where lends image
        where ends image.pixels
        where ends image.workingBuffer
        where waits
    {
        if .orientationPlacement == .Gpu and orientation >= 2 and orientation <= 8
        {
            discard try image.orient(orientation, .Gpu, keepWorkingBuffer: keepWorkingBuffer)
        }
        else
        {
            image.orient(orientation, keepWorkingBuffer)
        }
    }
}
