#global #[Swag.StrictSafety]
#global namespace SoftGpu.Image
#global export

using Core

// Shape of a texture.
//
// An image of one dimension is a [[Gpu.SoftGpu.Image.Dimension.Texture2D]] of height one, and an array of them an
// [[Gpu.SoftGpu.Image.Dimension.Array2D]] of height one.
enum Dimension
{
    Texture2D     // One image per mip level, addressed with two coordinates.
    Cube          // Six square faces per mip level, addressed with a direction.
    Texture3D     // A volume of `depth` slices per mip level, addressed with three coordinates.
    Array2D       // `layers` images per mip level, addressed with two coordinates and a layer.
    CubeArray     // `layers` cubes per mip level, addressed with a direction and a cube.
}

// Describes a texture created by [[Gpu.SoftGpu.Image.Texture.create]].
//
// Level `i` is `width >> i` by `height >> i` texels, and `depth >> i` slices for a 3D texture,
// never less than one. A cube has six square faces, so `layers` does not apply to it, and counts the
// cubes of a cube array.
struct TextureDesc
{
    public
    {
        format:    Format    = .Rgba8         // Storage of each texel.
        dimension: Dimension = .Texture2D     // Plain image, cube, volume or array.
        width:     u32       = 1              // Width in texels, at least one.
        height:    u32       = 1              // Height in texels, at least one.
        depth:     u32       = 1              // Slices of a 3D texture, and one for any other dimension.
        layers:    u32       = 1              // Images of a 2D array, cubes of a cube array, and one for any other dimension.
        levels:    u32       = 1              // Mip levels; zero means the full chain down to one texel.
        samples:   u32       = 1              // Samples per texel: 1, 2, 4 or 8.
    }
}

// Where one image of a texture lives in its storage.
internal struct ImageSlot
{
    offset:        u64     // Byte offset of the texel or block bytes in the texture data.
    decodedOffset: u64     // Index of the first decoded texel of a compressed image.
    width:         u32     // Width of the image in texels.
    height:        u32     // Height of the image in texels.
    depth:         u32     // Slices of the image.
}

// A texture: every mip level and layer of an image of one format, owned by the value.
//
// Texels of a format stored texel by texel are kept in the byte layout of [[Gpu.SoftGpu.Image.Format]],
// so [[Gpu.SoftGpu.Image.Texture.readBytes]] returns exactly what was uploaded or drawn. A
// block-compressed format keeps the uploaded blocks and decodes them when they are uploaded, so
// reads never decode again. All storage starts zero-filled; a compressed image then reads as
// the decoding of all-zero blocks.
//
// A multisampled texture stores `samples` consecutive samples per texel and has one level.
// Coordinates outside the image, and a level, layer or sample beyond the texture, read as
// transparent black and ignore writes.
struct Texture
{
    public readonly
    {
        format:    Format        // Storage of each texel.
        dimension: Dimension     // Plain image, cube, volume or array.
        width:     u32           // Width of level zero in texels.
        height:    u32           // Height of level zero in texels.
        depth:     u32           // Slices of level zero of a 3D texture, and one otherwise.
        layers:    u32           // Images of a 2D array, six for each cube, and one otherwise.
        levels:    u32           // Number of mip levels, at least one.
        samples:   u32           // Samples per texel.
    }

    slots:      Array!{ImageSlot}        // One per level and layer, level by level.
    data:       Array!{u8}               // Texel or block bytes of every image.
    decoded:    Array!{Math.Vector4}     // Decoded texels of the compressed images.
    texelBytes: u32                      // Bytes of a texel, or zero for a compressed format.
}

impl Texture
{
    // Returns the number of levels of a full mip chain for an image of the given size.
    func fullChainLevels(width, height, depth: u32)->u32
    {
        var largest = Math.max(width, Math.max(height, depth))
        var result  = 1_u32
        while largest > 1
        {
            largest >>= 1
            result  += 1
        }

        return result
    }

    // Creates a zero-filled texture.
    //
    // Fails with a bad-parameter error when a size is zero, a cube is not square, a level count
    // exceeds the full chain, `samples` is not 1, 2, 4 or 8, a multisampled texture is not a
    // single-level 2D image or 2D array of an uncompressed format, or a compressed texture is 3D.
    func create(desc: TextureDesc)->Texture fail
    {
        let format = desc.format
        if desc.width == 0 or desc.height == 0 or desc.depth == 0 or desc.layers == 0
        {
            fail Errors.BadParameterError{"a texture needs at least one texel and one layer"}
        }

        if desc.dimension != .Texture3D and desc.depth != 1
        {
            fail Errors.BadParameterError{"only a 3D texture has depth"}
        }

        if desc.dimension != .Array2D and desc.dimension != .CubeArray and desc.layers != 1
        {
            fail Errors.BadParameterError{"only an array has layers"}
        }

        let cube = desc.dimension == .Cube or desc.dimension == .CubeArray
        if cube and desc.width != desc.height
        {
            fail Errors.BadParameterError{"the faces of a cube are square"}
        }

        if format.isCompressed() and desc.dimension == .Texture3D
        {
            fail Errors.BadParameterError{"a block-compressed texture cannot be 3D"}
        }

        let samples = desc.samples
        if samples != 1 and samples != 2 and samples != 4 and samples != 8
        {
            fail Errors.BadParameterError{"a texture has 1, 2, 4 or 8 samples"}
        }

        if samples != 1 and
           (format.isCompressed() or
            desc.levels > 1 or
            cube or
            desc.dimension == .Texture3D)
        {
            fail Errors.BadParameterError{"a multisampled texture is a single-level 2D image of an uncompressed format"}
        }

        let chain  = fullChainLevels(desc.width, desc.height, desc.depth)
        let levels = desc.levels == 0 ? chain : desc.levels
        if levels > chain
        {
            fail Errors.BadParameterError{"a texture has fewer levels than its full chain"}
        }

        with var result: #returntype
        {
            .format     = format
            .dimension  = desc.dimension
            .width      = desc.width
            .height     = desc.height
            .depth      = desc.depth
            .layers     = cube ? desc.layers * 6 : desc.layers
            .levels     = levels
            .samples    = samples
            .texelBytes = format.bytesPerTexel()
        }

        // Lay out the images level by level, layer by layer.
        var dataBytes    = 0_u64
        var decodedCount = 0_u64
        for level in levels
        {
            let width  = Math.max(desc.width >> level, 1)
            let height = Math.max(desc.height >> level, 1)
            let depth  = Math.max(desc.depth >> level, 1)
            for _ in result.layers
            {
                var slot: ImageSlot = {offset: dataBytes, decodedOffset: decodedCount, width: width, height: height, depth: depth}
                result.slots.add(slot)
                dataBytes += format.byteCount(width, height) * depth * samples
                if format.isCompressed()
                {
                    decodedCount += cast(u64, width) * height
                }
            }
        }

        result.data.resize(dataBytes)
        result.decoded.resize(decodedCount)
        if format.isCompressed()
        {
            for index in result.slots.count
            {
                result.decodeBlocks(ref result.slots[index], 0, 0, UpperBound, UpperBound)
            }
        }

        return result
    }

    // Returns the width of a level in texels, or zero beyond the last level.
    mtd const levelWidth(level: u32)->u32 => level < .levels ? Math.max(.width >> level, 1) : 0

    // Returns the height of a level in texels, or zero beyond the last level.
    mtd const levelHeight(level: u32)->u32 => level < .levels ? Math.max(.height >> level, 1) : 0

    // Returns the number of slices of a level, or zero beyond the last level.
    mtd const levelDepth(level: u32)->u32 => level < .levels ? Math.max(.depth >> level, 1) : 0

    // Returns the slot of an image, or null when the level or layer does not exist.
    internal mtd const slotOf(level, layer: u32)->maybe *const ImageSlot
    {
        if level >= .levels or layer >= .layers
        {
            return null
        }

        return ref .slots[cast(u64, level) * .layers + layer]
    }

    #[Swag.Inline]
    private mtd const texelOffset(slot: *const ImageSlot, x, y, z, sample: u32)->u64
    {
        let index = ((cast(u64, z) * slot.height + y) * slot.width + x) * .samples + sample
        return slot.offset + index * .texelBytes
    }

    #[Swag.Inline]
    private mtd const texelData(slot: *const ImageSlot, x, y, z, sample: u32)->[..] const u8
        where result from .data
    {
        let first = .texelOffset(slot, x, y, z, sample)
        return .data.toSlice()[first until first + .texelBytes]
    }

    #[Swag.Inline]
    private mtd texelData(slot: *const ImageSlot, x, y, z, sample: u32)->[..] u8
        where result from .data
    {
        let first = .texelOffset(slot, x, y, z, sample)
        return .data.toSlice()[first until first + .texelBytes]
    }

    // Reports whether a texel coordinate, level, layer and sample are inside the texture.
    internal mtd const contains(slot: maybe *const ImageSlot, x, y, z: s32, sample: u32)->bool
    {
        if not slot
        {
            return false
        }

        let image = slot
        return x >= 0 and
               y >= 0 and
               z >= 0 and
               cast(u32, x) < image.width and
               cast(u32, y) < image.height and
               cast(u32, z) < image.depth and
               sample < .samples
    }

    // Reads a texel as four floats.
    //
    // sRGB color is returned as linear light, integers as floats, a compressed format as its decoded
    // value, and a missing alpha as one. Out-of-range coordinates, levels, layers and samples read
    // as transparent black.
    mtd const fetchFloat(x, y, z: s32, level, layer, sample: u32)->Math.Vector4
    {
        let slot = .slotOf(level, layer)
        if not .contains(slot, x, y, z, sample)
        {
            return {0, 0, 0, 0}
        }

        return .texelOf(unwrap slot, cast(u32, x), cast(u32, y), cast(u32, z), sample)
    }

    // Reads a texel of an image as four floats, for coordinates already known to be inside it.
    internal mtd const texelOf(image: *const ImageSlot, x, y, z, sample: u32)->Math.Vector4
    {
        if .texelBytes == 0
        {
            return .decoded[image.decodedOffset + cast(u64, y) * image.width + x]
        }

        return .format.decodeTexel(.texelData(image, x, y, z, sample))
    }

    // Reads a texel as four unsigned integers.
    //
    // An integer format returns its channels, with zero for a missing channel and one for alpha.
    // Another format returns the bit patterns of [[Gpu.SoftGpu.Image.Texture.fetchFloat]]. Out-of-range
    // reads return zeros.
    mtd const fetchUint(x, y, z: s32, level, layer, sample: u32)->[4] u32
    {
        let slot = .slotOf(level, layer)
        if not .contains(slot, x, y, z, sample)
        {
            return [0, 0, 0, 0]
        }

        if .format.isCompressed()
        {
            let value = .fetchFloat(x, y, z, level, layer, sample)
            return [cast #bit (u32, value.x), cast #bit (u32, value.y), cast #bit (u32, value.z), cast #bit (u32, value.w)]
        }

        let image = unwrap slot
        return .format.decodeTexelUint(.texelData(image, cast(u32, x), cast(u32, y), cast(u32, z), sample))
    }

    // Writes a texel from four floats, converting to the format as [[Gpu.SoftGpu.Image.Format.encode]] does.
    //
    // A write outside the texture, or to a compressed format, is ignored.
    mtd storeFloat(x, y, z: s32, level, layer, sample: u32, value: Math.Vector4)
    {
        let slot = .slotOf(level, layer)
        if .format.isCompressed() or not .contains(slot, x, y, z, sample)
        {
            return
        }

        .format.encodeTexel(.texelData(unwrap slot, cast(u32, x), cast(u32, y), cast(u32, z), sample), value)
    }

    // Writes a texel from four unsigned integers, converting as [[Gpu.SoftGpu.Image.Format.encodeUint]] does.
    //
    // A write outside the texture, or to a compressed format, is ignored.
    mtd storeUint(x, y, z: s32, level, layer, sample: u32, value: [4] u32)
    {
        let slot = .slotOf(level, layer)
        if .format.isCompressed() or not .contains(slot, x, y, z, sample)
        {
            return
        }

        .format.encodeTexelUint(.texelData(unwrap slot, cast(u32, x), cast(u32, y), cast(u32, z), sample), value)
    }

    // Sets every texel and sample of one image to a value, converted to the format.
    mtd clear(level, layer: u32, value: Math.Vector4)
    {
        let slot = .slotOf(level, layer)
        if .format.isCompressed() or not slot
        {
            return
        }

        var texel: [16] u8
        .format.encodeTexel(texel, value)
        .fillImage(slot, texel[0 until texel.count])
    }

    // Sets every texel and sample of one image to four unsigned integers, converted to the format.
    mtd clearUint(level, layer: u32, value: [4] u32)
    {
        let slot = .slotOf(level, layer)
        if .format.isCompressed() or not slot
        {
            return
        }

        var texel: [16] u8
        .format.encodeTexelUint(texel, value)
        .fillImage(slot, texel[0 until texel.count])
    }

    private mtd fillImage(slot: *const ImageSlot, texel: [..] const u8)
    {
        let size  = cast(u64, .format.bytesPerTexel())
        let count = cast(u64, slot.width) * slot.height * slot.depth * .samples
        let base  = .data.toSlice()[slot.offset until slot.offset + count * size]
        for index in count
        {
            Slice.copy(base[index * size until (index + 1) * size], texel[0 until size])
        }
    }

    // Returns the bytes of one image: its texels in the layout of the format, row by row and
    // slice by slice with the samples of a texel together, or its blocks for a compressed format.
    //
    // The slice borrows the texture and stays valid until the texture is next written. A level
    // or layer that does not exist gives an empty slice.
    mtd const readBytes(level, layer: u32)->[..] const u8
    {
        let slot = .slotOf(level, layer)
        if not slot
        {
            return EmptyBytes[0 until 0]
        }

        let image = slot
        let count = .format.byteCount(image.width, image.height) * image.depth * .samples
        return .data.toSlice()[image.offset until image.offset + count]
    }

    // Replaces one whole image with bytes in the layout described for [[Gpu.SoftGpu.Image.Texture.readBytes]].
    //
    // Fails with a bad-parameter error when the level or layer does not exist or the size of
    // `bytes` is not the size of the image. A compressed image is decoded again.
    mtd upload(level, layer: u32, bytes: [..] const u8) fail
    {
        let slot = .slotOf(level, layer)
        if not slot
        {
            fail Errors.BadParameterError{"the level or layer of an upload does not exist"}
        }

        let image = slot
        if bytes.count != .format.byteCount(image.width, image.height) * image.depth * .samples
        {
            fail Errors.BadParameterError{"an upload has the wrong number of bytes for its image"}
        }

        if bytes.count
        {
            Slice.copy(.data.toSlice()[image.offset until image.offset + bytes.count], bytes)
        }

        if .format.isCompressed()
        {
            .decodeBlocks(image, 0, 0, UpperBound, UpperBound)
        }
    }

    // Replaces a box of texels of one image with tightly packed bytes.
    //
    // The box starts at `x`, `y` and `z` texels and is `width` by `height` by `depth` texels. For
    // a compressed format `x` and `y` are multiples of four, `width` and `height` are multiples
    // of four or reach the edge of the image, and `bytes` holds the blocks of the box. Fails with a
    // bad-parameter error when the box leaves the image or `bytes` has the wrong size.
    mtd uploadRegion(level, layer, x, y, z, width, height, depth: u32, bytes: [..] const u8) fail
    {
        let slot = .slotOf(level, layer)
        if not slot
        {
            fail Errors.BadParameterError{"the level or layer of an upload does not exist"}
        }

        let image = slot
        if width == 0 or
           height == 0 or
           depth == 0 or
           cast(u64, x) + width > image.width or
           cast(u64, y) + height > image.height or
           cast(u64, z) + depth > image.depth
        {
            fail Errors.BadParameterError{"the box of an upload leaves its image"}
        }

        if .format.isCompressed()
        {
            try .uploadBlocks(image, x, y, width, height, bytes)
            return
        }

        let texelBytes = cast(u64, .format.bytesPerTexel()) * .samples
        let rowBytes   = texelBytes * width
        if bytes.count != rowBytes * height * depth
        {
            fail Errors.BadParameterError{"an upload has the wrong number of bytes for its box"}
        }

        var source = 0_u64
        for slice in depth
        {
            for row in height
            {
                let index       = (cast(u64, z + slice) * image.height + y + row) * image.width + x
                let destination = image.offset + index * texelBytes
                Slice.copy(.data.toSlice()[destination until destination + rowBytes], bytes[source until source + rowBytes])
                source += rowBytes
            }
        }
    }

    private mtd uploadBlocks(image: *const ImageSlot, x, y, width, height: u32, bytes: [..] const u8) fail
    {
        let blockBytes = cast(u64, .format.bytesPerBlock())
        let aligned    = (x & 3) == 0 and
                         (y & 3) == 0 and
                         ((width & 3) == 0 or x + width == image.width) and
                         ((height & 3) == 0 or y + height == image.height)
        if not aligned
        {
            fail Errors.BadParameterError{"the box of a compressed upload is not block aligned"}
        }

        let blocksX = cast(u64, (width + 3) / 4)
        let blocksY = cast(u64, (height + 3) / 4)
        if bytes.count != blocksX * blocksY * blockBytes
        {
            fail Errors.BadParameterError{"an upload has the wrong number of bytes for its blocks"}
        }

        let imageBlocksX = cast(u64, (image.width + 3) / 4)
        var source       = 0_u64
        for row in blocksY
        {
            let index = (cast(u64, y / 4) + row) * imageBlocksX + x / 4
            let destination = image.offset + index * blockBytes
            let rowBytes    = blocksX * blockBytes
            Slice.copy(.data.toSlice()[destination until destination + rowBytes], bytes[source until source + rowBytes])
            source += blocksX * blockBytes
        }

        .decodeBlocks(image, x / 4, y / 4, x / 4 + cast(u32, blocksX), y / 4 + cast(u32, blocksY))
    }

    // Decodes the blocks of an image from block column `firstX` and row `firstY` up to, and
    // excluding, `endX` and `endY`, which are clipped to the image.
    private mtd decodeBlocks(image: *const ImageSlot, firstX, firstY, endX, endY: u32)
    {
        let blocksX   = (image.width + 3) / 4
        let blocksY   = (image.height + 3) / 4
        let blockSize = cast(u64, .format.bytesPerBlock())
        let source    = .data.toSlice()[image.offset until .data.count]
        var block: [16] Math.Vector4
        for blockY in firstY until Math.min(endY, blocksY)
        {
            for blockX in firstX until Math.min(endX, blocksX)
            {
                let blockIndex = cast(u64, blockY) * blocksX + blockX
                decodeBlock(.format, source[blockIndex * blockSize until (blockIndex + 1) * blockSize], block)
                for ty in 4
                {
                    for tx in 4_u32
                    {
                        let x = blockX * 4 + tx
                        let y = blockY * 4 + ty
                        if x < image.width and y < image.height
                        {
                            .decoded[image.decodedOffset + cast(u64, y) * image.width + x] = block[ty * 4 + tx]
                        }
                    }
                }
            }
        }
    }
}

impl Texture
{
    // Builds levels one and above of every layer from level zero.
    //
    // Each texel of a level is the average of the two texels per axis of the previous level
    // at `2x` and `2x + 1` (clamped to the image), and of two slices of a volume: the values are
    // read as floats, summed in x, then y, then z order, scaled by a power of two and stored with
    // the rounding of the format, so an sRGB format averages linear light. An integer format
    // copies the first texel of each group, and a compressed or multisampled texture is left
    // unchanged.
    mtd generateMip()
    {
        if .format.isCompressed() or .samples != 1
        {
            return
        }

        for level in 1 until .levels
        {
            for layer in .layers
            {
                .downsample(level, layer)
            }
        }
    }

    private mtd downsample(level, layer: u32)
    {
        let source     = unwrap .slotOf(level - 1, layer)
        let width      = .levelWidth(level)
        let height     = .levelHeight(level)
        let depth      = .levelDepth(level)
        let sliceCount = source.depth > 1 ? 2 : 1
        let scale      = 1.0_f32 / cast(f32, 4 * sliceCount)
        for z in depth
        {
            for y in height
            {
                for x in width
                {
                    let x0 = cast(s32, x * 2)
                    let y0 = cast(s32, y * 2)
                    let z0 = cast(s32, z * sliceCount)
                    if .format.isInteger()
                    {
                        .storeUint(cast(s32, x), cast(s32, y), cast(s32, z), level, layer, 0, .fetchUint(x0, y0, z0, level - 1, layer, 0))
                        continue
                    }

                    var sum: Math.Vector4 = {0, 0, 0, 0}
                    for dz in sliceCount
                    {
                        for dy in 2
                        {
                            for dx in 2
                            {
                                let sx    = Math.min(x0 + cast(s32, dx), cast(s32, source.width) - 1)
                                let sy    = Math.min(y0 + cast(s32, dy), cast(s32, source.height) - 1)
                                let texel = .fetchFloat(sx, sy, z0 + cast(s32, dz), level - 1, layer, 0)
                                sum.x += texel.x
                                sum.y += texel.y
                                sum.z += texel.z
                                sum.w += texel.w
                            }
                        }
                    }

                    let average: Math.Vector4 = {sum.x * scale, sum.y * scale, sum.z * scale, sum.w * scale}
                    .storeFloat(cast(s32, x), cast(s32, y), cast(s32, z), level, layer, 0, average)
                }
            }
        }
    }

    // Resolves level zero of every layer of this multisampled texture into a single-sample texture.
    //
    // Color is the average of the samples, summed in sample order and scaled by a power of two, in
    // linear light for an sRGB format. Depth and integer formats take sample zero. Fails with a
    // bad-parameter error when the destination does not have this format, size and layer count, or
    // has more than one sample.
    mtd resolve(destination: *Texture) fail
    {
        if destination.samples != 1 or
           destination.format != .format or
           destination.width != .width or
           destination.height != .height or
           destination.layers != .layers or
           destination.dimension != .dimension
        {
            fail Errors.BadParameterError{"a resolve target has another format, size or layer count"}
        }

        let first = .samples == 1 or .format.isDepth() or .format.isInteger()
        let scale = 1.0_f32 / cast(f32, .samples)
        for layer in .layers
        {
            for y in .height
            {
                for x in .width
                {
                    let sx = cast(s32, x)
                    let sy = cast(s32, y)
                    if .format.isInteger()
                    {
                        destination.storeUint(sx, sy, 0, 0, layer, 0, .fetchUint(sx, sy, 0, 0, layer, 0))
                        continue
                    }

                    if first
                    {
                        destination.storeFloat(sx, sy, 0, 0, layer, 0, .fetchFloat(sx, sy, 0, 0, layer, 0))
                        continue
                    }

                    var sum: Math.Vector4 = {0, 0, 0, 0}
                    for sample in .samples
                    {
                        let texel = .fetchFloat(sx, sy, 0, 0, layer, sample)
                        sum.x += texel.x
                        sum.y += texel.y
                        sum.z += texel.z
                        sum.w += texel.w
                    }

                    destination.storeFloat(sx, sy, 0, 0, layer, 0, {sum.x * scale, sum.y * scale, sum.z * scale, sum.w * scale})
                }
            }
        }
    }
}

const EmptyBytes: [1] u8 = [0]

// Block index meaning "up to the last block" for `Texture.decodeBlocks`.
const UpperBound = Swag.U32.Max
