#global #[Swag.StrictSafety]

using Core

impl Image
{
    private mtd const doFlip(destination: *Image)
    {
        if not .isValid()
        {
            Swag.panic("cannot flip an invalid image", #curlocation)
        }

        let source   = .pixels.toSlice()
        let target   = destination.storedRows()
        let height   = cast(u64, .height)
        let rowBytes = cast(u64, .rowStride)
        parallel for |source, target, height, rowBytes| row in target.count()
        {
            let reversed = height - row - 1
            Slice.copy(target[row], source[reversed * rowBytes to][until rowBytes])
        }
    }

    // Flips the image upside down, in place.
    public mtd flip()
        where ends .pixels
        where ends .workingBuffer
    {
        Swag.assert(.pixels.buffer != null)
        var result = .takeWorkingImage()
        .doFlip(ref result)
        .applyWorkingImage(ref result)
    }

    // Returns an upside-down copy of the image.
    public mtd const flipped()->Image
    {
        Swag.assert(.pixels.buffer != null)
        var result: #returntype = .createSimilar(.width, .height)
        .doFlip(ref result)
        result.metadata = .metadata
        return result
    }
}
