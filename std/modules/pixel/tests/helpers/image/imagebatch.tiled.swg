using Core

func verifyTiledImageBatch(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null)
{
    var batch: ImageBatch
    batch.gamma(0.35)
    batch.invert()
    batch.contrast(0.36)
    batch.gamma(2.2)
    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        var input = colorTableInput(format)
        var record: ImageMetadata
        record.signature = 7
        record.value.add(48)
        input.metadata.add(#move record)
        let before = input
        let reference = expect batch.run(ref input, .Cpu)
        var trace: ImageBatchTrace
        // Sixteen pixels per tile, shorter than a row, with a final single pixel.
        let result = hardware ? expect batch.runTiled(ref input, 449, .Gpu, hardware, trace: ref trace) :
                                expect batch.evaluateTiled(ref input, 449, .Gpu, device, trace: ref trace)
        Swag.require(result.placement == .Gpu)
        assertRearrangedImage(ref result.image, ref reference.image)
        assertRearrangedImage(ref input, ref before)
        Swag.require(result.image.pixels.storage() != input.pixels.storage())
        Swag.require(trace.tileCount == 19 and trace.imageUploads == 19 and trace.peakTileBufferBytes == 448)
        Swag.require(trace.uploadBytes == 256 + input.byteCount and trace.readbackBytes == input.byteCount)
        Swag.require(trace.pipelinesCreated == 1 and trace.pipelineReuses == 18)
        Swag.require(trace.submissions == 19 and trace.waits == 19 and trace.dispatches == 19)
        Swag.require(trace.barriers > 0 and trace.copies == 38)
    }
}

func verifyTiledConvolution(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
{
    const Kernels = [Image.Kernel.Laplacian4, .GaussianBlur5x5]
    const Budgets = [884_u64, 952]
    const Tiles = [6_u32, 9]
    const UploadedRows = [27_u32, 48]
    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        let source = byteKernelTestImage(format, 17, 17)
        let original = source
        for kernel, i in Kernels
        {
            var batch: ImageBatch
            batch.applyKernel(kernel)
            let reference = try batch.run(ref source, .Cpu)
            var trace: ImageBatchTrace
            let result = hardware ? try batch.runTiled(ref source, Budgets[i], .Gpu, hardware, trace: ref trace) :
                                    try batch.evaluateTiled(ref source, Budgets[i], .Gpu, device, trace: ref trace)
            Swag.require(result.placement == .Gpu and result.image.metadata[0].signature == 7)
            assertByteKernelParity(ref result.image, ref reference.image, ref source, kernel)
            assertRearrangedImage(ref source, ref original)
            Swag.require(trace.tileCount == Tiles[i] and trace.imageUploads == Tiles[i])
            Swag.require(trace.uploadBytes == UploadedRows[i] * 68 and trace.readbackBytes == source.byteCount)
            Swag.require(trace.peakTileBufferBytes == Budgets[i] and trace.copies == Tiles[i])
            Swag.require(trace.dispatches == Tiles[i] and trace.submissions == Tiles[i] and trace.waits == Tiles[i])
        }
    }
}
