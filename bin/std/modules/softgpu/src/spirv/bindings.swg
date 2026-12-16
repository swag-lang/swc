#global public
#global namespace Spirv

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

    // Returns the sampled or storage image bound to a descriptor.
    mtd texture(set: u32, binding: u32, index: u32)->*Texture

    // Returns the sampler bound to a descriptor.
    mtd sampler(set: u32, binding: u32, index: u32)->*Sampler

    // Returns the bytes of the push constant block of the draw or dispatch being run.
    mtd pushConstants()->[..] const u8
}
