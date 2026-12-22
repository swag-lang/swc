using Core

impl Image
{
    private mtd const mirrorRows!{PackedBytes: u8}(destination: *Image)
    {
        let source        = .pixels.storage()
        let target        = destination.pixels.storage()
        let sourceStride  = cast(u64, .rowStride)
        let targetStride  = cast(u64, destination.rowStride)
        let width         = cast(u64, .width)
        let bytesPerPixel = cast(u64, .bytesPerPixel)
        parallel for |source, target, sourceStride, targetStride, width, bytesPerPixel| row in cast(u64, .height)
        {
            let sourceRow = source + row * sourceStride
            let targetRow = target + row * targetStride
            #static switch PackedBytes
            {
            case 3:
                PackedPixel.reverseBgr24Row(sourceRow, targetRow, width)

            case 4:
                PackedPixel.reverseBgra32Row(sourceRow, targetRow, width)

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
        var result: #returntype = create(.width, .height, .pixelFormat, alphaMode: me.alphaMode)
        .doMirror(ref result)
        result.metadata = .metadata
        return result
    }
}
