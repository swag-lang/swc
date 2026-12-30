using Core, Core.Math

// Regular slots keep each cropped view away from adjacent mips. The atlas itself is an
// independent texture resource and the directional geometry can still stream by view.
internal struct ImpostorAtlas
{
    image:   Pixel.Image
    slot:    u32
    columns: u32
    const Guard = 4_u32
}

impl ImpostorAtlas
{
    func create(resolution, views: u32)->ImpostorAtlas
    {
        let columns = cast(u32, Math.ceil(Math.sqrt(cast(f32, views))))
        let rows    = (views + columns - 1) / columns
        let slot    = resolution + Guard * 2
        var image   = Pixel.Image.create(cast(s32, columns * slot), cast(s32, rows * slot), .RGBA8)
        image.pixels.fill(0)
        return {#move image, slot, columns}
    }

    mtd place(view: u32, image: *const Pixel.Image)->[4] Vector2
    {
        let x = cast(s32, (view % .columns) * .slot + Guard)
        let y = cast(s32, (view / .columns) * .slot + Guard)
        for row in 0 until image.height
        {
            let from = cast(u64, row * image.rowStride)
            let dest = cast(u64, (y + row) * .image.rowStride + x * 4)
            Memory.copy(.image.pixels.storage() + dest, image.pixels.storage() + from, cast(u64, image.width * 4))
        }

        let left   = cast(f32, x) / .image.width
        let right  = cast(f32, x + image.width) / .image.width
        let bottom = 1 - cast(f32, y) / .image.height
        let top    = 1 - cast(f32, y + image.height) / .image.height
        return [{left, bottom}, {right, bottom}, {right, top}, {left, top}]
    }

    // Write contiguous mip ranges smallest first so the first drawable data does not require the atlas base.
    mtd const encode()->Array!{u8}
    {
        var levels: Array!{Pixel.Image}
        levels.add(.image)
        var size = Math.max(.image.width, .image.height)
        while size > 1
        {
            let previous = ref levels[levels.count - 1]
            levels.add(previous.resized(Math.max(previous.width / 2, 1), Math.max(previous.height / 2, 1), .Area))
            size /= 2
        }

        let count = cast(u32, levels.count)

        // KTX2 header and basic data-format descriptor for VK_FORMAT_R8G8B8A8_UNORM.
        let header: [20] u32 = [0x58544BAB, 0xBB303220, 0x0A1A0A0D, 37, 1,
                                cast(u32, .image.width), cast(u32, .image.height), 0, 0, 1, count, 0,
                                80 + 24 * count, 92, 0, 0, 0, 0, 0, 0]
        let dfd: [23] u32 = [92, 0, 88 << 16 | 2, 0x00010101, 0, 4, 0,
                             0x00070000, 0, 0, 255, 0x01070008, 0, 0, 255,
                             0x02070010, 0, 0, 255, 0x0F070018, 0, 0, 255]
        var offset = cast(u64, header[12] + header[13])
        var entries: Array!{#type [3] u64}
        entries.resize(count)
        for index in reversed(count)
        {
            let bytes = levels[index].byteCount
            entries[index] = [offset, bytes, bytes]
            offset         += bytes
        }

        var result: Array!{u8}
        result.reserve(offset)
        for word in header
        {
            result.add(Slice.asBytes!{u32}([Math.nativeToLittleEndian(word)]))
        }

        for ref entry in entries
        {
            for word in deref entry
            {
                result.add(Slice.asBytes!{u64}([Math.nativeToLittleEndian(word)]))
            }
        }

        for word in dfd
        {
            result.add(Slice.asBytes!{u32}([Math.nativeToLittleEndian(word)]))
        }

        for index in reversed(count)
        {
            let image = ref levels[index]
            for row in reversed(image.height)
            {
                let start = cast(u64, row * image.rowStride)
                result.add(image.pixels.toSlice()[start until start + cast(u64, image.rowStride)])
            }
        }

        return result
    }
}
