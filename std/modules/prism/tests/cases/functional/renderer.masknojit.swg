#global private

using Core

// Compile-time execution has no worker, so it must refuse rather than cook inline.
#test
{
    if not Swag.jit()
    {
        return
    }

    var device: RecordingDevice
    let gpu: IDevice = ref device
    var scene = texturedSquares(1, {})
    scene.images.add(maskMipChart())
    scene.materials[0].alphaMode = .Mask
    scene.materials[0].alphaCutoff = 0.75
    var renderer = expect Renderer.create(gpu)
    requireError(try renderer.upload(ref scene), Errors.UnsupportedFormatError)
}
