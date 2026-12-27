#global #[Swag.StrictSafety]

using Core

impl Image
{
    private mtd const mirrorRows!{PackedBytes: u8}(destination: *Image)
    {
        let source        = .pixels.toSlice()
        let target        = destination.storedRows()
        let sourceStride  = cast(u64, .rowStride)
        let bytesPerPixel = cast(u64, .bytesPerPixel)
        parallel for |source, target, sourceStride, bytesPerPixel| row in target.count()
        {
            let sourceRow = source[row * sourceStride to][until target[row].count]
            let targetRow = target[row]
            #static switch PackedBytes
            {
            case 3:
                PackedPixel.reverseBgr24Row(sourceRow, targetRow)

            case 4:
                PackedPixel.reverseBgra32Row(sourceRow, targetRow)

            default:
                let width = targetRow.count / bytesPerPixel
                for column in width
                {
                    let reversed = width - column - 1
                    Slice.copy(targetRow[column * bytesPerPixel to][until bytesPerPixel], sourceRow[reversed * bytesPerPixel to][until bytesPerPixel])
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
        where ends .workingBuffer
    {
        Swag.assert(.pixels.buffer != null)
        var result = .takeWorkingImage()
        .doMirror(ref result)
        .applyWorkingImage(ref result)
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
