#global public

using Core

// Bindless table of a device.
//
// Vulkan holds the tables as arrays of one descriptor set with partially bound, update after bind
// arrays, at the bindings of `bindless.glsl`; Direct3D 12 holds textures, buffers, storage
// textures and acceleration structures in its shader-visible resource heap and samplers in its
// sampler heap. Shaders index them with the values of [[Prism.Descriptor.index]].
enum DescriptorKind
{
    Texture                   // Sampled images: textures, and the color and depth images of sampled targets.
    Sampler                   // Sampler states.
    Buffer                    // Storage buffer ranges.
    StorageTexture            // Storage images: one level of a texture that shaders load and store.
    AccelerationStructure     // Top level acceleration structures that ray queries trace.
}

// Number of [[Prism.DescriptorKind]] values: the bindless tables of a device.
const DescriptorTableCount = 5_u32

// One entry of a bindless table, created by [[Prism.IDevice.createTextureDescriptor]] and its
// siblings.
//
// Index zero of every table holds a null entry that reads as zero, so the zero descriptor names
// nothing and a shader that reads it reads defined values.
struct Descriptor
{
    public
    {
        kind:  DescriptorKind     // Table of the entry.
        index: u32     // Index shaders read the entry by.
    }
}

impl Descriptor
{
    // Reports whether the descriptor names an entry.
    mtd const isValid()->bool => .index != 0
}

// Tells a device of the emulated bindless model where a pipeline reads one descriptor index.
//
// The shader reads the `u32` index at byte `offset` of its push constants, and samples or loads
// the indexed entry. Under [[Prism.BindlessModel.Emulated]], before each draw or dispatch the
// device reads that index from the push constants, binds the entry to the slot's position among
// the slots of its kind, and the shader reads that binding by `name`: a sampler uniform for a
// texture, read through the sampler whose index is at `samplerOffset`, or a storage block for a
// buffer. Devices of the native model ignore the slots.
struct DescriptorSlot
{
    public
    {
        name:          string                        // Sampler or storage block the GLSL source declares for the slot.
        kind:          DescriptorKind = .Texture     // Table indexed: `Texture`, `Buffer`, `StorageTexture` or `AccelerationStructure`.
        offset:        u32                           // Byte offset of the index in the push constants.
        samplerOffset: u32 = Swag.U32.Max            // Byte offset of the sampler index of a texture slot.
    }
}

impl DescriptorSlot
{
    // Value of [[Prism.DescriptorSlot.samplerOffset]] that reads a texture with its default sampling.
    const NoSampler = Swag.U32.Max
}
