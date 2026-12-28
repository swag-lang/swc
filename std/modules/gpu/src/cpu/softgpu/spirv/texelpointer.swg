#global namespace SoftGpu.Spirv

using Swag, Core

// Texels of storage images as shaders address them, and the atomic operations on them.
//
// `OpImageTexelPointer` gives a pointer whose first word names a resolved image, as a buffer pointer names a
// resolved buffer, and whose second word is the byte offset of the texel in its mip level. The atomic
// instructions then need to know nothing about images.

// Offset of a pointer to a texel that the image does not have. An atomic there writes nothing, and what it
// returns is undefined.
const TexelOutside = 0xFFFF_FFFC_u32

// Offset of a pointer to a texel of a descriptor that names no image, or one whose texels are not a single
// 32-bit word. An atomic there writes nothing and returns zero.
const TexelUnbound = 0xFFFF_FFF8_u32

// Where the integer coordinate of a fetch, a read, a write or an atomic points in a texture.
struct TexelPosition
{
    x, y, z: s32
    layer:   u32
}

// Returns the texel that the integer coordinate at `coord` names in an image of type `image`.
//
// The last component is the layer of an array, the face of a cube, and six times the cube plus the face in an
// array of cubes. An image of one dimension is a texture of height one.
#[Swag.Safety(.All, false)]
func texelPosition(image: *const TypeInfo, mem: [*] u32, coord: u32)->TexelPosition
{
    let s = asS32(mem)
    switch image.imageDim
    {
    case 0, 5: return {s[coord], 0, 0, image.imageArrayed != 0 ? mem[coord + 1] : 0}
    case 2:    return {s[coord], s[coord + 1], s[coord + 2], 0}
    case 3:    return {s[coord], s[coord + 1], 0, mem[coord + 2]}
    default:   return {s[coord], s[coord + 1], 0, image.imageArrayed != 0 ? mem[coord + 2] : 0}
    }
}

impl Decoder
{
    // Emits `OpImageTexelPointer`.
    mtd emitTexelPointer(at: u32) fail
        where ends any Module.code
        where ends any Module.sites
    {
        let image = .typeOf(.ids[.word(at, 3)].type).elem
        let texel = .typeOf(.typeOf(.ids[.word(at, 2)].type).elem)
        if .typeOf(image).kind != .Image or texel.kind != .Int
        {
            fail reject("unsupported OpImageTexelPointer to a texel that is not a 32-bit integer")
        }

        .emitIns(.TexelPtr, [.operand(at, 2), .operand(at, 3), .operand(at, 4), .operandWords(at, 4), .operand(at, 5),
                             image])
    }
}

impl Machine
{
    // Executes `Ins.TexelPtr`, `[op, d, image, coord, coordWords, sample, type]`.
    #[Swag.Safety(.All, false)]
    mtd texelPointer(mod: *const Module, bindings: IBindings, lane: *Lane, rec: [*] u32)
        where ends .bufs
    {
        let mem      = lane.mem.storage()
        let d        = rec[1]
        let variable = mem[rec[2]] >> 4
        let element  = mem[rec[2] + 1]
        let resource = ref mod.resources[variable]
        mem[d]     = SpaceImage
        mem[d + 1] = TexelUnbound
        let view = resolveStorageImage(bindings, resource.set, resource.binding, element)
        let texture = view.texture
        if texture == null or texture.format.bytesPerTexel() != 4
        {
            return
        }

        let at    = texelPosition(ref mod.types[rec[6]], mem, rec[3])
        let slot  = texture.slotOf(view.level, view.arrayLayer(at.layer))
        if not texture.contains(slot, at.x, at.y, at.z, mem[rec[5]])
        {
            mem[d + 1] = TexelOutside
            return
        }

        let first  = unwrap texture.slotOf(view.level, view.firstLayer)
        let image  = unwrap slot
        let index  = ((cast(u64, at.z) * image.height + cast(u64, at.y)) * image.width + cast(u64, at.x)) * texture.samples + mem[rec[5]]
        let offset = image.offset - first.offset + index * 4
        if offset >= TexelUnbound
        {
            return
        }

        mem[d]     = SpaceImage | (.resolveImage(texture, view, variable, element) << 4)
        mem[d + 1] = cast(u32, offset)
    }

    // Returns the slot that holds the bytes of a mip level of the image bound to a descriptor.
    private mtd resolveImage(texture: *Image.Texture, view: StorageImageView, variable, index: u32)->u32
    {
        let key  = (cast(u64, variable) << 32) | index | (.cacheGen << 48)
        let hash = cast(u32, ((cast(u64, variable) * 0x9E3779B1) ^ (cast(u64, index) * 0x85EBCA77)) & 255)
        if .cacheKey[hash] == key + 1
        {
            return .cacheSlot[hash]
        }

        let first = unwrap texture.slotOf(view.level, view.firstLayer)
        let layers = view.layerCount ? view.layerCount : texture.layers
        let bytes = texture.format.byteCount(first.width, first.height) * first.depth * texture.samples * layers
        let slot  = cast(u32, .bufs.count)
        .bufs.add({unwrap texture.data.buffer + first.offset, bytes})
        .cacheKey[hash]  = key + 1
        .cacheSlot[hash] = slot
        return slot
    }

    // Checks an atomic operation on a texel, and returns the mask of the value that it reads.
    mtd checkTexelAtomic(mod: *const Module, lane: *Lane, offset, operand: u32)->u32
        where ends .faults
    {
        if offset == TexelOutside
        {
            return NoValue
        }

        if operand != 0 and offset != TexelUnbound
        {
            .reportUnset(mod, lane, "writes a value that was never set to an image")
        }

        return 0
    }
}
