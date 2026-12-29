#global #[Swag.StrictSafety]
#global public

using Core

// Bindless table of a device.
//
// Vulkan holds the tables as partially bound, update after bind arrays of one descriptor set,
// one binding per kind in the order of this enum, which the device program of Swag declares; Direct3D 12
// holds textures, buffers, storage textures and acceleration structures in its shader-visible
// resource heap and samplers in its sampler heap. Shaders index them with the values of
// [[Gpu.Descriptor.index]]. A device without storage textures or ray queries has no such table.
enum DescriptorKind
{
    Texture                   // Sampled images: textures, and the color and depth images of sampled targets.
    Sampler                   // Sampler states.
    Buffer                    // Storage buffer ranges.
    StorageTexture            // Storage images: one level of a texture that shaders load and store.
    AccelerationStructure     // Top level acceleration structures that ray queries trace.
}

// Number of [[Gpu.DescriptorKind]] values: the bindless tables of a device.
const DescriptorTableCount = 5_u32

// One entry of a bindless table, created by [[Gpu.IDevice.createTextureDescriptor]] and its
// siblings.
//
// Index zero of the texture, sampler and buffer tables holds a null entry that reads as zero, so
// the zero descriptor names nothing and a shader that reads it reads defined values. Index zero of
// the storage texture and acceleration structure tables is left empty: a shader must not read it.
// Keep the descriptor returned by creation to release that allocation through
// [[Gpu.IDevice.destroyDescriptor]]. The shader index can be reused by later allocations.
struct Descriptor
{
    public
    {
        kind:  DescriptorKind     // Table of the entry.
        index: u32     // Index shaders read the entry by.
    }

    internal identity: u64
}

impl Descriptor
{
    // Reports whether the descriptor names an entry.
    mtd const isValid()->bool => .index != 0
}

// Reports a batch that cannot fit in a bindless table with its current readers.
struct DescriptorCapacityError
{
    public
    {
        using base: Swag.BaseError
        kind:       DescriptorKind
        requested:  u64
        available:  u32
        retiring:   u32
    }
}

// Optional preflight for a batch of descriptor allocations on the device owner.
interface IDescriptorAdmission
{
    // Checks the requested count and can reclaim entries whose GPU readers have completed.
    mtd requireFreeDescriptors(kind: DescriptorKind, count: u64) fail
        where waits
}

// Call immediately before allocating a batch on the device owner. Implementations with
// admission support check the batch as a whole. Other devices check individual allocations.
func requireFreeDescriptors(device: IDevice, kind: DescriptorKind, count: u64) fail
    where waits
{
    if device is IDescriptorAdmission as admission
    {
        try admission.requireFreeDescriptors(kind, count)
    }
}
