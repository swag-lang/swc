#global #[Swag.StrictSafety]
#global public

using Core

// Optional device support for physically restricted storage image views.
interface IStorageTextureLayers
{
    // Creates the view described by [[Gpu.createStorageTextureLayers]].
    mtd createStorageTextureLayers(texture: TextureHandle, level, firstLayer, layerCount: u32)->Descriptor fail
}

// Binds exactly one mip and a nonempty contiguous layer range of a storage 2D array.
//
// A one-layer range is a 2D storage image. Larger ranges are 2D array storage images
// whose shader layer zero is `firstLayer`. Barriers still take the underlying texture's
// mip and layer indices. Keep the texture and descriptor alive through their last submission.
// The shader must use the view's dimension and texture format. Fails without restricted
// storage texture support, for another texture dimension, or for an invalid range.
func createStorageTextureLayers(device: IDevice, texture: TextureHandle, level, firstLayer, layerCount: u32)->Descriptor fail
{
    if device is IStorageTextureLayers as storage
    {
        return try storage.createStorageTextureLayers(texture, level, firstLayer, layerCount)
    }
    fail Errors.BadParameterError{"The device does not support storage texture layer views"}
}

internal func checkStorageTextureLayers(dimension: TextureDimension, storage: bool, levels, layers, level, first, count: u32) fail
{
    if dimension != .Array2D or not storage or level >= levels or not count or first >= layers or count > layers - first
    {
        fail Errors.BadParameterError{"a restricted storage descriptor needs one mip and a valid layer range of a storage 2D array"}
    }
}
