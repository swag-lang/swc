using Core

impl Image
{
    private mtd const doFlip(destination: *Image)
    {
        if not .isValid()
        {
            Swag.panic("cannot flip an invalid image", #curlocation)
        }

        let source   = .pixels.storage()
        let target   = destination.pixels.storage()
        let height   = cast(u64, .height)
        let rowBytes = cast(u64, .rowStride)
        parallel for |source, target, height, rowBytes| row in height
        {
            let reversed = height - row - 1
            Memory.copy(target + reversed * rowBytes, source + row * rowBytes, rowBytes)
        }
    }

    // Flips the image upside down, in place.
    public mtd flip()
    {
        Swag.assert(.pixels.buffer != null)
        .allocWorkingBuffer()
        .doFlip(.safeWorkingBuffer())
        .applyWorkingBuffer()
    }

    // Returns an upside-down copy of the image.
    public mtd const flipped()->Image
    {
        Swag.assert(.pixels.buffer != null)
        var result: #returntype = create(.width, .height, .pixelFormat, alphaMode: me.alphaMode)
        .doFlip(ref result)
        result.metadata = .metadata
        return result
    }
}
