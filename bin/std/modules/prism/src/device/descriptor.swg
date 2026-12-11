#global public

using Core

// Bindless table of a device.
//
// Vulkan holds the three tables as arrays of one descriptor set with partially bound, update
// after bind arrays; Direct3D 12 holds textures and buffers in its shader-visible resource heap
// and samplers in its sampler heap. Shaders index them with the values of
// [[Prism.Descriptor.index]].
enum DescriptorKind
{
    Texture     // Sampled images: textures and the color images of sampled targets.
    Sampler     // Sampler states.
    Buffer      // Storage buffer ranges.
}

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
        index: u32                // Index shaders read the entry by.
    }
}

impl Descriptor
{
    // Reports whether the descriptor names an entry.
    mtd const isValid()->bool => .index != 0
}
