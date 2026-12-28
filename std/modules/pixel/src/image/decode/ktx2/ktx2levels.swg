#global public
#global #[Swag.StrictSafety]

using Core, Core.Errors

// The level index of a 2D KTX2 texture, read from the start of its file, so that its levels can
// be read and decoded one at a time, as byte ranges.
//
// A KTX2 file holds a header, a level index, a data format descriptor, key/value data and the
// global data of its supercompression, then its levels, smallest first. A streaming loader reads
// the first [[Pixel.Ktx2Levels.HeaderSize]] bytes, then the [[Pixel.Ktx2Levels.indexSize]] bytes
// the index needs, parses them, reads the `metadataSize` bytes of metadata every level decode
// needs, and then each level by its [[Pixel.Ktx2Levels.range]]: the tail of small levels first,
// level zero last. Only textures of one image per level are supported: no array layers, cube
// faces or depth slices.
struct Ktx2Levels
{
    public readonly
    {
        width:        u32     // Width of level zero, in texels.
        height:       u32     // Height of level zero, in texels.
        levelCount:   u32     // Levels in the file.
        vkFormat:     u32     // Vulkan format of the stored texels; zero for Basis Universal data.
        metadataSize: u64     // Bytes from the start of the file that every level decode reads.
    }

    ranges: Array!{Ktx2LevelRange}
}

// Where one level of a KTX2 file is stored.
struct Ktx2LevelRange
{
    public
    {
        offset: u64     // First byte of the level in the file.
        size:   u64     // Stored bytes of the level, supercompressed or not.
    }
}

impl Ktx2Levels
{
    // Bytes at the start of a KTX2 file that hold its header and the count of its levels.
    const HeaderSize = 80_u64

    // Returns how many bytes from the start of the file hold the level index, given at least its
    // first [[Pixel.Ktx2Levels.HeaderSize]] bytes.
    //
    // Fails when `prefix` is shorter or is not a KTX2 header.
    func indexSize(prefix: [..] const u8)->u64 fail
    {
        try checkHeader(prefix)
        return HeaderSize + cast(u64, Math.max(Math.readLittleEndian!{u32}(prefix, 40), 1_u32)) * 24
    }

    // Parses the level index from a prefix of a KTX2 file holding at least
    // [[Pixel.Ktx2Levels.indexSize]] bytes.
    //
    // Fails when the header is malformed, when the texture has array layers, cube faces or depth
    // slices, when a level lies before the end of the metadata, or when a stored range does not fit
    // a file offset.
    func parse(prefix: [..] const u8)->Ktx2Levels fail
    {
        let needed = try indexSize(prefix)
        if prefix.count < needed
        {
            fail InvalidFormatError{"KTX2 level index is truncated"}
        }

        if Math.readLittleEndian!{u32}(prefix, 28) > 1 or
           Math.readLittleEndian!{u32}(prefix, 32) > 1 or
           Math.readLittleEndian!{u32}(prefix, 36) != 1
        {
            fail UnsupportedFormatError{"only KTX2 textures of one 2D image per level stream by level"}
        }

        var result: #returntype
        result.width      = Math.readLittleEndian!{u32}(prefix, 20)
        result.height     = Math.max(Math.readLittleEndian!{u32}(prefix, 24), 1_u32)
        result.levelCount = Math.max(Math.readLittleEndian!{u32}(prefix, 40), 1_u32)
        result.vkFormat   = Math.readLittleEndian!{u32}(prefix, 12)
        if not result.width or result.levelCount > 32
        {
            fail InvalidFormatError{"KTX2 dimensions or level count are invalid"}
        }

        // The metadata ends where the last of its sections ends.
        var metadata    = needed
        let formatEnd   = cast(u64, Math.readLittleEndian!{u32}(prefix, 48)) + Math.readLittleEndian!{u32}(prefix, 52)
        let keyValueEnd = cast(u64, Math.readLittleEndian!{u32}(prefix, 56)) + Math.readLittleEndian!{u32}(prefix, 60)
        metadata = Math.max(metadata, formatEnd, keyValueEnd)
        let globalOffset = Math.readLittleEndian!{u64}(prefix, 64)
        let globalLength = Math.readLittleEndian!{u64}(prefix, 72)
        if globalLength
        {
            try checkRange(globalOffset, globalLength)
            metadata = Math.max(metadata, globalOffset + globalLength)
        }

        result.metadataSize = metadata
        for level in result.levelCount
        {
            let entry = HeaderSize + cast(u64, level) * 24
            let range = Ktx2LevelRange{Math.readLittleEndian!{u64}(prefix, entry), Math.readLittleEndian!{u64}(prefix, entry + 8)}
            if range.offset < metadata or not range.size
            {
                fail InvalidFormatError{"a KTX2 level overlaps the metadata or is empty"}
            }

            try checkRange(range.offset, range.size)
            result.ranges.add(range)
        }

        return result
    }

    // Returns where `level` is stored.
    mtd const range(level: u32)->Ktx2LevelRange => .ranges[level]

    // Returns the width of `level`, in texels.
    mtd const levelWidth(level: u32)->u32 => Math.max(.width >> level, 1)

    // Returns the height of `level`, in texels.
    mtd const levelHeight(level: u32)->u32 => Math.max(.height >> level, 1)

    // Decodes `level` from the metadata of the file and the stored bytes of the level.
    //
    // `metadata` holds the first `metadataSize` bytes of the file, `bytes` the range of the level.
    // The image is decoded as [[Pixel.Image.decode]] decodes the level of a whole file.
    mtd const decodeLevel(metadata: [..] const u8, level: u32, bytes: [..] const u8, options: DecodeOptions = {})->Image fail
    {
        try .checkLevel(metadata, level, bytes)
        var decoder: Ktx2.Decoder
        return try decoder.decodeImage(metadata, options, level, levelData: bytes)
    }

    // Reports the block format when every level can be delivered with rows starting at the top.
    //
    // `metadata` holds this file's first `metadataSize` bytes. `target` selects the block format
    // for Basis Universal sources. `available` is false for texels or a chain whose block rows
    // cannot be oriented throughout. Fails when the required metadata is incomplete or invalid.
    mtd const topDownBlockFormat(metadata: [..] const u8, target = CompressedTextureTarget.BC7)->struct {available: bool, format: CompressedTextureFormat} fail
    {
        if not .levelCount or metadata.count < .metadataSize
        {
            fail BadParameterError{"KTX2 metadata does not match the level index"}
        }

        let height      = Math.readLittleEndian!{u32}(metadata, 24)
        let depth       = Math.readLittleEndian!{u32}(metadata, 28)
        let dimensions  = height ? (depth ? 3_u64 : 2_u64) : 1_u64
        let topDown     = try Ktx2.topDown(metadata, dimensions)
        let compression = Math.readLittleEndian!{u32}(metadata, 44)
        let dfdOffset   = Math.readLittleEndian!{u32}(metadata, 48)
        let dfdLength   = Math.readLittleEndian!{u32}(metadata, 52)
        if compression > 3 or dfdLength < 28 or cast(u64, dfdOffset) + dfdLength > metadata.count or
           Math.readLittleEndian!{u32}(metadata, dfdOffset) != dfdLength
        {
            fail InvalidFormatError{"KTX2 block metadata is invalid"}
        }

        var format: CompressedTextureFormat
        if .vkFormat == 0
        {
            let model = compression == 1 ? Ktx2.ColorModelEtc1s : Ktx2.ColorModelUastc
            if metadata[cast(u64, dfdOffset) + 12] != model
            {
                fail InvalidFormatError{"KTX2 color model disagrees with its supercompression"}
            }

            let hasAlpha = compression == 1 ? try Basisu.hasAlphaSample(metadata, dfdOffset, dfdLength) :
                                              try Ktx2.uastcHasAlpha(metadata, dfdOffset, dfdLength)
            format = transcodedBlockFormat(target, hasAlpha)
        }
        else
        {
            var pixels: PixelFormat
            var blocks: TextureBlocks.Format
            var packed: PackedTexels.Layout
            if compression == 1 or
               not Ktx2.vkPixelFormat(.vkFormat, ref pixels, ref blocks, ref packed) or
               not TextureFile.compressedFormat(blocks, ref format)
            {
                return {false, .BC1}
            }
        }

        if not topDown
        {
            for level in .levelCount where not format.canFlipRows(.levelHeight(level))
            {
                return {false, .BC1}
            }
        }

        return {true, format}
    }

    // Reads `level` as GPU blocks, transcoding Basis Universal data to
    // [[Pixel.DecodeOptions.transcodeTarget]], from the metadata of the file and the stored bytes
    // of the level.
    //
    // Fails when the level holds texels rather than blocks or Basis Universal data.
    mtd const readCompressedLevel(metadata: [..] const u8, level: u32, bytes: [..] const u8, options: DecodeOptions = {})->CompressedTextureSource fail
    {
        try .checkLevel(metadata, level, bytes)
        var result:  #returntype
        var ready = false
        let frame = ImageFrameInfo{kind: .Texture, width: cast(s32, .levelWidth(level)), height: cast(s32, .levelHeight(level)), level: level}
        var decoder: Ktx2.Decoder
        discard try decoder.decodeImage(metadata, options, level, 0, ref result, ref ready, ref frame, bytes)
        if not ready
        {
            fail UnsupportedFormatError{"the KTX2 level holds no GPU blocks"}
        }

        return result
    }

    private mtd const checkLevel(metadata: [..] const u8, level: u32, bytes: [..] const u8) fail
    {
        if level >= .levelCount or metadata.count < .metadataSize or bytes.count != .ranges[level].size
        {
            fail BadParameterError{"the KTX2 level or its bytes do not match the index"}
        }
    }

    // Refuses a stored range whose end does not fit a file offset.
    private func checkRange(offset, size: u64) fail
    {
        if size > Swag.U64.Max - offset
        {
            fail InvalidFormatError{"a KTX2 data range is too large"}
        }
    }

    private func checkHeader(prefix: [..] const u8) fail
    {
        if prefix.count < HeaderSize
        {
            fail InvalidFormatError{"KTX2 header is truncated"}
        }

        for i in Ktx2.Identifier.count where prefix[i] != Ktx2.Identifier[i]
        {
            fail InvalidFormatError{"KTX2 identifier is invalid"}
        }
    }
}
