#global #[Swag.Proven(.BoundCheck)]
using Core

impl Image
{
    mtd const doMirror(dstImage: *Image)
    {
        if .bitsPerPixel == 32
        {
            var context = {src: me, dst: dstImage}
            parallel for |ref context| parIndex in cast(u64, .height)
            {
                let row    = cast(u32, parIndex)
                let params = ref context
                let src    = cast(*const Image, params.src)
                let dst    = cast(*Image, params.dst)
                let srcRow = src.pixels.storage() + cast(u64, row) * cast(u64, src.rowStride)
                let dstRow = dst.pixels.storage() + cast(u64, row) * cast(u64, dst.rowStride)
                PackedPixel.reverseBgra32Row(srcRow, dstRow, src.width)
            }

            return
        }

        if .bitsPerPixel == 24
        {
            var context = {src: me, dst: dstImage}
            parallel for |ref context| parIndex in cast(u64, .height)
            {
                let row    = cast(u32, parIndex)
                let params = ref context
                let src    = cast(*const Image, params.src)
                let dst    = cast(*Image, params.dst)
                let srcRow = src.pixels.storage() + cast(u64, row) * cast(u64, src.rowStride)
                let dstRow = dst.pixels.storage() + cast(u64, row) * cast(u64, dst.rowStride)
                PackedPixel.reverseBgr24Row(srcRow, dstRow, src.width)
            }

            return
        }

        var context = {src: me, dst: dstImage}
        parallel for |ref context| parIndex in cast(u64, .height)
        {
            let row    = cast(u32, parIndex)
            let params = ref context
            let src    = cast(*const Image, params.src)
            let dst    = cast(*Image, params.dst)
            let srcRow = src.pixels.storage() + cast(u64, row) * cast(u64, src.rowStride)
            let dstRow = dst.pixels.storage() + cast(u64, row) * cast(u64, dst.rowStride)
            for x in src.width
            {
                let source = srcRow + cast(u64, (src.width - x - 1)) * src.bytesPerPixel
                Memory.copy(dstRow + cast(u64, x) * dst.bytesPerPixel, source, src.bytesPerPixel)
            }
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
