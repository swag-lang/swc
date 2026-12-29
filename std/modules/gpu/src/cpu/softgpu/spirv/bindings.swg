#global #[Swag.StrictSafety]
#global public
#global namespace SoftGpu.Spirv

using Swag, Core

// Resolves the descriptors that a shader names by set, binding and array index.
//
// The device implements this interface over its own resources. The interpreter calls it once per
// run for every buffer variable that is not an array and on demand for each element of a
// descriptor array, then keeps the result for the rest of that run, so an implementation may
// return borrowed views that stay valid until the run ends.
interface IBindings
{
    // Returns the bytes of the uniform or storage buffer bound to a descriptor.
    //
    // The slice is read and written in place. A shader access outside it reads zero and writes
    // nothing. An empty slice stands for an unbound descriptor.
    mtd bufferBytes(set: u32, binding: u32, index: u32)->[..] u8

    // Returns the sampled or storage image bound to a descriptor, or null when none is bound.
    //
    // A shader that reads a null image gets zeros, ignores writes to it and queries zero sizes.
    mtd texture(set: u32, binding: u32, index: u32)->maybe *Image.Texture

    // Returns the mip level that a storage image descriptor names.
    //
    // Image loads, stores and size queries of a storage image use this level of the texture; return
    // zero for a descriptor that has no level of its own. Sampled images name their level in the
    // instruction and ignore it.
    mtd level(set: u32, binding: u32, index: u32)->u32

    // Returns the sampler bound to a descriptor, or null when none is bound.
    //
    // A shader that samples through a null sampler gets zeros.
    mtd sampler(set: u32, binding: u32, index: u32)->maybe *Image.Sampler

    // Returns the scene bound to an acceleration structure descriptor, or null when none is bound or
    // when it was never built.
    //
    // A ray traced in a null scene hits nothing.
    mtd accelerationStructure(set: u32, binding: u32, index: u32)->maybe *const Ray.TopLevel

    // Returns the scene at a device address, which a shader turned into an acceleration structure, or
    // null when the address names none that was built.
    mtd accelerationStructureAt(address: u64)->maybe *const Ray.TopLevel

    // Returns the bytes of the buffer that holds the device address `address`, and writes the address of its first byte
    // to `first`.
    //
    // A shader asks for the buffers that it reaches by address (`GL_EXT_buffer_reference`) and not by descriptor.
    // An empty slice stands for an address that no buffer holds: a shader reads zero there and writes nothing.
    mtd memory(address: u64, first: *u64)->[..] u8

    // Returns the bytes of the push constant block of the draw or dispatch being run.
    mtd pushConstants()->[..] const u8
}

internal struct StorageImageView
{
    #[Swag.View]
    texture:    maybe *Image.Texture
    level:      u32
    firstLayer: u32
    layerCount: u32      // Zero means every layer.
}

internal impl StorageImageView
{
    // An out-of-view layer stays out of the texture after remapping.
    mtd const arrayLayer(layer: u32)->u32
    {
        if not .layerCount
        {
            return layer
        }
        return layer < .layerCount ? .firstLayer + layer : U32.Max
    }
}

// Older stand-alone interpreter bindings continue to expose whole mip levels.
internal interface IStorageImageBindings
{
    mtd storageImage(set, binding, index: u32)->StorageImageView
}

internal func resolveStorageImage(bindings: IBindings, set, binding, index: u32)->StorageImageView
{
    if bindings is IStorageImageBindings as scoped
    {
        return scoped.storageImage(set, binding, index)
    }
    return {bindings.texture(set, binding, index), bindings.level(set, binding, index)}
}
