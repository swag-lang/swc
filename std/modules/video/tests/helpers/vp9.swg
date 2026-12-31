#global #[Swag.StrictSafety]
#global internal

using Core, Core.Errors

// Returns a packet of an IVF file.
func ivfPacket(bytes: [..] const u8, packetIndex: u64)->[..] const u8 fail
{
    var offset = 32_u64
    for _ in packetIndex
    {
        if offset + 12 > bytes.count
        {
            fail InvalidFormatError{"truncated IVF packet header"}
        }

        let length = cast(u64, bytes[offset]) |
                     (cast(u64, bytes[offset + 1]) << 8) |
                     (cast(u64, bytes[offset + 2]) << 16) |
                     (cast(u64, bytes[offset + 3]) << 24)
        if length > bytes.count - offset - 12
        {
            fail InvalidFormatError{"truncated IVF packet"}
        }

        offset += 12 + length
    }

    if offset + 12 > bytes.count
    {
        fail InvalidFormatError{"truncated IVF packet header"}
    }

    let length = cast(u64, bytes[offset]) |
                 (cast(u64, bytes[offset + 1]) << 8) |
                 (cast(u64, bytes[offset + 2]) << 16) |
                 (cast(u64, bytes[offset + 3]) << 24)
    if length > bytes.count - offset - 12
    {
        fail InvalidFormatError{"truncated IVF packet"}
    }

    return bytes[offset + 12 until offset + 12 + length]
}

// Returns the visible samples of a frame as consecutive planes, in the byte order of the reference digests.
func packedVp9Frame(frame: *const Vp9.Surface)->Array!{u8}
{
    let sampleSize = frame.format.bitDepth > 8 ? 2_u64 : 1_u64
    var packed: Array!{u8}

    func pack(packed: *Array!{u8}, plane: [..] const u8, rowSize: u64, width, height: s32, sampleSize: u64)
    {
        for row in cast(u64, height)
        {
            let at = row * rowSize
            packed.add(plane[at until at + cast(u64, width) * sampleSize])
        }
    }

    pack(ref packed, frame.luma.toSlice(), sampleSize * frame.strideLuma, frame.width, frame.height, sampleSize)
    pack(ref packed, frame.chromaB.toSlice(), sampleSize * frame.strideChroma, frame.chromaWidth(), frame.chromaHeight(), sampleSize)
    pack(ref packed, frame.chromaR.toSlice(), sampleSize * frame.strideChroma, frame.chromaWidth(), frame.chromaHeight(), sampleSize)
    return #move packed
}

// Whether a frame exports a complete planar picture.
func isValidVp9Frame(frame: *const Vp9.Surface)->bool
{
    var picture: PlanarFrame
    frame.copyTo(ref picture)
    return picture.isValid() and picture.width == frame.width and picture.height == frame.height
}

func vp9Digest(frame: *const Vp9.Surface)->String
{
    let packed = packedVp9Frame(frame)
    return Hash.Md5.toString(Hash.Md5.compute(packed.toSlice()))
}

// Decodes a picture that depends on no other.
func decodeVp9Picture(packet: [..] const u8)->Vp9.Surface fail
{
    var decoder: Vp9.Decoder
    let picture = try decoder.decodeFrame(packet)
    Swag.require(picture != null)
    return deref picture.frame()
}

// Returns a grid of 8x8 intra blocks which share their transform size and filter level.
func vp9FilterGrid(columns, rows: u32, transform, level: u8)->Vp9.BlockGrid
{
    var result: #returntype
    result.resize(columns, rows)
    for ref block, index in result.infos
    {
        block.size            = Vp9.Size8x8
        block.references      = [Vp9.IntraReference, Vp9.NoReference]
        block.transform       = transform
        block.chromaTransform = transform ? transform - 1 : 0_u8
        block.filterLevel     = level
        result.owners[index]  = cast(u32, index)
    }

    return result
}
