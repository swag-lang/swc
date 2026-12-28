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
