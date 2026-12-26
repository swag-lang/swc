using Core

impl Image
{
    private mtd const mirrorRows!{PackedBytes: u8}(destination: *Image)
    {
        let source        = .pixels.storage()
        let target        = destination.storedRows()
        let sourceStride  = cast(u64, .rowStride)
        let width         = cast(u64, .width)
        let bytesPerPixel = cast(u64, .bytesPerPixel)
        parallel for |source, target, sourceStride, width, bytesPerPixel| row in target.count()
        {
            let sourceRow = source + row * sourceStride
            let targetRow = target[row].buffer
            #static switch PackedBytes
            {
            case 3:
                PackedPixel.reverseBgr24Row(Swag.makeSlice(sourceRow, width * 3), Swag.makeSlice(targetRow, width * 3))

            case 4:
                PackedPixel.reverseBgra32Row(Swag.makeSlice(sourceRow, width * 4), Swag.makeSlice(targetRow, width * 4))

            default:
                for column in width
                {
                    let reversed = width - column - 1
                    Memory.copy(targetRow + column * bytesPerPixel, sourceRow + reversed * bytesPerPixel, bytesPerPixel)
                }
            }
        }
    }

    private mtd const doMirror(destination: *Image)
    {
        switch .bytesPerPixel
        {
        case 3:  .mirrorRows!{3}(destination)
        case 4:  .mirrorRows!{4}(destination)
        default: .mirrorRows!{0}(destination)
        }
    }

    // Mirrors the image left to right, in place.
    public mtd mirror()
        where ends .pixels
    {
        Swag.assert(.pixels.buffer != null)
        .allocWorkingBuffer()
        .doMirror(.safeWorkingBuffer())
        .applyWorkingBuffer()
    }

    // Returns a left-to-right mirrored copy of the image.
    public mtd const mirrored()->Image
    {
        Swag.assert(.pixels.buffer != null)
        var result: #returntype = .createSimilar(.width, .height)
        .doMirror(ref result)
        result.metadata = .metadata
        return result
    }
}
