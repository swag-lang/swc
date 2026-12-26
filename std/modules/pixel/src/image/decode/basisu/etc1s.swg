#global #[Swag.StrictSafety]

//! Format: ETC1S, the BasisLZ codec of Basis Universal textures.
//! Supported: Global endpoint and selector codebooks, Huffman-coded RGB and alpha slices, and
//!            their reconstruction to RGBA8.
//! Not supported: Video P-frames and the retired global selector codebook.
//! Role: This file decodes the ETC1S codebooks and turns each slice into codebook indices.
//
// @LICENCE: Apache-2.0
// @ORIGIN: Basis Universal transcoder, https://github.com/BinomialLLC/basis_universal
// @MODIFIED: Ported the codebook and slice decoders, with every read bound-checked.
// @NOTICE: /THIRDPARTY.md#basis-universal

#global namespace Basisu

using Core, Core.Errors, Core.Math

// Base color plus one of eight ETC1 intensity tables, shared by every block that names it.
struct Etc1sEndpoint
{
    color5:    [3] u8
    intensity: u8
}

// ETC1 intensity modifiers, applied to every channel of the base color.
const IntensityTables: [8, 4] s32 = [
    [-8, -2, 2, 8],
    [-17, -5, 5, 17],
    [-29, -9, 9, 29],
    [-42, -13, 13, 42],
    [-60, -18, 18, 60],
    [-80, -24, 24, 80],
    [-106, -33, 33, 106],
    [-183, -47, 47, 183]]

// Endpoint prediction: a repeat symbol follows the 4^4 combinations of four 2-bit predictors.
const EndpointPredRepeatSymbol = 256_u32
const EndpointPredMinRepeat    = 3_u32
const EndpointPredCountBits    = 4_u32
const SelectorRleThreshold     = 3_u32
const SelectorRleTotal         = 64_u32

// The two components of a block: its endpoint and its selector codebook entries.
struct Etc1sBlock
{
    endpoint: u16
    selector: u16
}

impl Etc1sEndpoint
{
    // Returns the four opaque colors a selector picks from, as consecutive RGBA bytes.
    mtd const palette()->Simd.U8x16
    {
        var bytes: [16] u8
        let table = IntensityTables[.intensity]
        for entry in 4
        {
            for channel in 3
            {
                bytes[entry * 4 + channel] = clamp255(expand5(.color5[channel]) + table[entry])
            }

            bytes[entry * 4 + 3] = 255
        }

        return cast(Simd.U8x16, bytes)
    }
}

#[Swag.Inline]
func expand5(value: u8)->s32 => cast(s32, (value << 3) | (value >> 2))

#[Swag.Inline]
func clamp255(value: s32)->u8 => cast(u8, Math.clamp(value, 0, 255))

// The global data of a BasisLZ texture: codebooks shared by every slice and the slice models.
struct Etc1sCodebook
{
    endpoints:           Array!{Etc1sEndpoint}
    palettes:            Array!{Simd.U8x16}     // The four RGBA colors of each endpoint.
    selectors:           Array!{u32}            // Four row bytes, two bits per texel from the left.
    endpointPredModel:   HuffmanTable
    deltaEndpointModel:  HuffmanTable
    selectorModel:       HuffmanTable
    selectorRleModel:    HuffmanTable
    selectorHistorySize: u32
}

impl Etc1sCodebook
{
    func decode(endpointCount, selectorCount: u32, endpointData, selectorData, tableData: [..] const u8)->Etc1sCodebook fail
    {
        if not endpointCount or not selectorCount
        {
            fail InvalidFormatError{"BasisLZ codebooks are empty"}
        }

        var result: #returntype
        try result.decodeTables(tableData)
        try result.decodeEndpoints(endpointCount, endpointData)
        try result.decodeSelectors(selectorCount, selectorData)
        return result
    }

    mtd decodeTables(data: [..] const u8) fail
        where ends .deltaEndpointModel
        where ends .endpointPredModel
        where ends .selectorModel
        where ends .selectorRleModel
    {
        var reader = BitReader{source: data}
        .endpointPredModel   = try reader.readTable()
        .deltaEndpointModel  = try reader.readTable()
        .selectorModel       = try reader.readTable()
        .selectorRleModel    = try reader.readTable()
        .selectorHistorySize = reader.read(13)
        if .endpointPredModel.isEmpty() or
           .deltaEndpointModel.isEmpty() or
           .selectorModel.isEmpty() or
           .selectorRleModel.isEmpty() or
           not .selectorHistorySize or
           reader.overran()
        {
            fail InvalidFormatError{"BasisLZ slice tables are invalid"}
        }
    }

    mtd decodeEndpoints(count: u32, data: [..] const u8) fail
        where ends .endpoints
        where ends .palettes
    {
        var reader = BitReader{source: data}
        var colorModels: [3] HuffmanTable
        for i in 3
        {
            colorModels[i] = try reader.readTable()
        }

        let intensityModel = try reader.readTable()
        if colorModels[0].isEmpty() or
           colorModels[1].isEmpty() or
           colorModels[2].isEmpty() or
           intensityModel.isEmpty()
        {
            fail InvalidFormatError{"BasisLZ endpoint models are empty"}
        }

        // Each component is a delta from the previous endpoint; the model depends on that value.
        let grayscale = reader.read(1) != 0
        let channels  = grayscale ? 1 : 3
        var previous:  [3] u32 = [16, 16, 16]
        var intensity: u32
        .endpoints.resize(count)
        for ref endpoint in .endpoints
        {
            intensity = (intensity + try reader.decode(intensityModel)) & 7
            endpoint.intensity = cast(u8, intensity)
            for c in channels
            {
                let model = previous[c] <= 9 ? 0 : (previous[c] <= 21 ? 1 : 2)
                previous[c]        = (previous[c] + try reader.decode(colorModels[model])) & 31
                endpoint.color5[c] = cast(u8, previous[c])
            }

            if grayscale
            {
                endpoint.color5[1] = endpoint.color5[0]
                endpoint.color5[2] = endpoint.color5[0]
            }
        }

        if reader.overran()
        {
            fail InvalidFormatError{"BasisLZ endpoint codebook is truncated"}
        }

        .palettes.resize(count)
        for endpoint, index in .endpoints
        {
            .palettes[index] = endpoint.palette()
        }
    }

    mtd decodeSelectors(count: u32, data: [..] const u8) fail
        where ends .selectors
    {
        var reader = BitReader{source: data}
        if reader.read(1) or reader.read(1)
        {
            fail UnsupportedFormatError{"BasisLZ global selector codebooks are not supported"}
        }

        .selectors.resize(count)
        if reader.read(1)
        {
            for ref selector in .selectors
            {
                deref selector = reader.read(32)
            }
        }
        else
        {
            // Every entry after the first stores each row byte XOR the previous entry's row byte.
            let deltaModel = try reader.readTable()
            if count > 1 and deltaModel.isEmpty()
            {
                fail InvalidFormatError{"BasisLZ selector model is empty"}
            }

            var previous = reader.read(32)
            .selectors[0] = previous
            for i in 1 until count
            {
                var bytes: u32
                for row in 4
                {
                    bytes |= (try reader.decode(deltaModel) & 0xFF) << (row * 8)
                }

                previous      ^= bytes
                .selectors[i] = previous
            }
        }

        if reader.overran()
        {
            fail InvalidFormatError{"BasisLZ selector codebook is truncated"}
        }
    }

    // Decodes the codebook entries of every block of one slice, row by row.
    mtd decodeSlice(data: [..] const u8, blocksX, blocksY: u32)->Array!{Etc1sBlock} fail
    {
        struct Prediction
        {
            bits:     u8
            endpoint: u16
        }

        var result: #returntype
        let totalBlocks = cast(u64, blocksX) * blocksY
        result.resize(totalBlocks)

        // Two rows of predictions: even rows decode the predictor symbols of the row below.
        var predictions: Array!{Prediction}
        predictions.resize(cast(u64, blocksX) * 2)

        var history: Array!{u32}
        history.resize(.selectorHistorySize)
        var historyRover = .selectorHistorySize / 2

        let endpointCount = cast(u32, .endpoints.count)
        let selectorCount = cast(u32, .selectors.count)
        let rleSymbol     = selectorCount + .selectorHistorySize

        var reader = BitReader{source: data}
        var predBits, previousPredSymbol, predRepeat, previousEndpoint, selectorRle: u32
        for blockY in blocksY
        {
            let current = cast(u64, blockY & 1) * blocksX
            let other   = cast(u64, (blockY & 1) ^ 1) * blocksX
            for blockX in blocksX
            {
                if not (blockX & 1)
                {
                    if not (blockY & 1)
                    {
                        if predRepeat
                        {
                            predRepeat -= 1
                            predBits   = previousPredSymbol
                        }
                        else
                        {
                            predBits = try reader.decode(.endpointPredModel)
                            if predBits == EndpointPredRepeatSymbol
                            {
                                predRepeat = try reader.readVlc(EndpointPredCountBits) + EndpointPredMinRepeat - 1
                                predBits   = previousPredSymbol
                            }
                            else
                            {
                                previousPredSymbol = predBits
                            }
                        }

                        predictions[other + blockX].bits = cast(u8, predBits >> 4)
                    }
                    else
                    {
                        predBits = predictions[current + blockX].bits
                    }
                }

                // Predict the endpoint from the left, upper or upper-left block, or decode a delta.
                var endpoint: u32
                switch predBits & 3
                {
                case 0:
                    if not blockX
                    {
                        fail InvalidFormatError{"BasisLZ slice predicts from outside the image"}
                    }

                    endpoint = previousEndpoint

                case 1:
                    if not blockY
                    {
                        fail InvalidFormatError{"BasisLZ slice predicts from outside the image"}
                    }

                    endpoint = predictions[other + blockX].endpoint

                case 2:
                    if not blockX or not blockY
                    {
                        fail InvalidFormatError{"BasisLZ slice predicts from outside the image"}
                    }

                    endpoint = predictions[other + blockX - 1].endpoint

                default:
                    endpoint = previousEndpoint + try reader.decode(.deltaEndpointModel)
                    if endpoint >= endpointCount
                    {
                        endpoint -= endpointCount
                    }
                }

                predBits         >>= 2
                predictions[current + blockX].endpoint = cast(u16, endpoint)
                previousEndpoint = endpoint

                // Selectors come directly, from a move-to-front history, or from a run of the last one.
                var symbol: u32
                if selectorRle
                {
                    selectorRle -= 1
                    symbol      = selectorCount
                }
                else
                {
                    symbol = try reader.decode(.selectorModel)
                    if symbol == rleSymbol
                    {
                        let run = try reader.decode(.selectorRleModel)
                        selectorRle = run == SelectorRleTotal - 1 ? try reader.readVlc(7) + SelectorRleThreshold : run + SelectorRleThreshold
                        if cast(u64, selectorRle) > totalBlocks
                        {
                            fail InvalidFormatError{"BasisLZ selector run exceeds the slice"}
                        }

                        selectorRle -= 1
                        symbol      = selectorCount
                    }
                }

                var selector: u32
                if symbol >= selectorCount
                {
                    let slot = symbol - selectorCount
                    if slot >= .selectorHistorySize
                    {
                        fail InvalidFormatError{"BasisLZ selector history index is invalid"}
                    }

                    selector = history[slot]
                    if slot
                    {
                        history[slot]     = history[slot / 2]
                        history[slot / 2] = selector
                    }
                }
                else
                {
                    selector     = symbol
                    history[historyRover] = selector
                    historyRover += 1
                    if historyRover == .selectorHistorySize
                    {
                        historyRover = .selectorHistorySize / 2
                    }
                }

                if endpoint >= endpointCount or selector >= selectorCount
                {
                    fail InvalidFormatError{"BasisLZ slice names a codebook entry that does not exist"}
                }

                result[cast(u64, blockY) * blocksX + blockX] = {cast(u16, endpoint), cast(u16, selector)}
            }

            if reader.overran()
            {
                fail InvalidFormatError{"BasisLZ slice is truncated"}
            }
        }

        return result
    }

    // Writes the RGB of every block, opaque, into an RGBA8 image.
    mtd writeColor(image: *Image, blocks: [..] const Etc1sBlock, blocksX: u32, sourceTopDown: bool)
    {
        .writeBlocks(image, blocks, blocksX, sourceTopDown, alpha: false)
    }

    // Writes the green of an alpha slice's blocks into the alpha channel of an RGBA8 image.
    mtd writeAlpha(image: *Image, blocks: [..] const Etc1sBlock, blocksX: u32, sourceTopDown: bool)
    {
        .writeBlocks(image, blocks, blocksX, sourceTopDown, alpha: true)
    }

    private mtd writeBlocks(image: *Image, blocks: [..] const Etc1sBlock, blocksX: u32, sourceTopDown: bool, alpha: bool)
    {
        let width   = cast(u32, image.width)
        let height  = cast(u32, image.height)
        let stride  = cast(u64, image.rowStride)
        let pixels  = image.pixels.toSlice()
        let blocksY = cast(u32, blocks.count / blocksX)
        for blockY in blocksY
        {
            // The image rows of this block row, flipped when the source is stored top-down.
            let rowCount = Math.min(4_u32, height - blockY * 4)
            var rowOffsets: [4] u64
            for y in rowCount
            {
                let sourceY = blockY * 4 + y
                let targetY = sourceTopDown ? height - 1 - sourceY : sourceY
                rowOffsets[y] = cast(u64, targetY) * stride
            }

            let blockRow = blocks[cast(u64, blockY) * blocksX until cast(u64, blockY + 1) * blocksX]
            for block, blockX in blockRow
            {
                let palette     = .palettes[block.endpoint]
                let selector    = .selectors[block.selector]
                let columnCount = Math.min(4_u32, width - cast(u32, blockX) * 4)
                for y in rowCount
                {
                    // Each selector row byte picks four palette words.
                    let shuffle = TextureBlocks.ColorRowShuffles[(selector >> (y * 8)) & 0xFF]
                    var colors  = cast #bit(Simd.U32x4, Simd.shuffle(palette, shuffle))
                    let target  = rowOffsets[y] + blockX * 16
                    if alpha
                    {
                        // The green of the alpha slice moves to the alpha byte of each word.
                        colors = (colors << 16) & 0xFF000000_u32
                    }

                    if columnCount == 4
                    {
                        if alpha
                        {
                            colors |= Slice.loadAt!{Simd.U32x4}(pixels, target) & 0x00FFFFFF_u32
                        }

                        Slice.storeAt(pixels, target, colors)
                        continue
                    }

                    let words = cast([4] u32, colors)
                    for x in columnCount
                    {
                        let kept = alpha ? Slice.loadAt!{u32}(pixels, target + x * 4) & 0x00FFFFFF : 0_u32
                        Slice.storeAt(pixels, target + x * 4, kept | words[x])
                    }
                }
            }
        }
    }
}
