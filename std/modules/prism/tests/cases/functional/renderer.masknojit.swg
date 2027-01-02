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
    requireError(try renderer.upload(ref scene), Errors.UnsupportedFormatError,
                 message: "asynchronous image preparation is unavailable during compile-time execution")
}

// An owned ordinary image also needs a worker for its mip chain.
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
    var renderer = expect Renderer.create(gpu)
    requireError(try renderer.uploadOwned(#move scene), Errors.UnsupportedFormatError)
}

// Borrowed ordinary images cannot cook on the caller either.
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
    var renderer = expect Renderer.create(gpu)
    requireError(try renderer.upload(ref scene), Errors.UnsupportedFormatError)
}

// File-backed textures use a different worker entry point and must also refuse
// to cook when compile-time execution has no worker.
#test
{
    if not Swag.jit()
    {
        return
    }

    var context: Streaming.DecodeContext
    var cache: Cook.Cache
    let cook = TextureCook.create(true, .Rgba8, linearLight: true)
    requireError(try decodeCooked(ref context, cook, ref cache, null), Errors.UnsupportedFormatError)
}
