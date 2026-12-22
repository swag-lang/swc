#global internal

using Core, Core.Errors

// Returns a packet of an IVF file.
func ivfPacket(bytes: [..] const u8, packetIndex: u64)->[..] const u8 fail
{
    var offset = 32_u64
    for packetIndex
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

// Returns the visible samples of a frame as consecutive planes.
func packedVp9Frame(frame: *const PlanarFrame)->Array!{u8}
{
    let width  = cast(u64, frame.width)
    let height = cast(u64, frame.height)
    var packed: Array!{u8}
    for row in height
    {
        let at = row * frame.strideLuma
        packed.add(frame.luma.toSlice()[at until at + width])
    }

    for plane in [frame.chromaB.toSlice(), frame.chromaR.toSlice()]
    {
        for row in (height + 1) / 2
        {
            let at = row * frame.strideChroma
            packed.add(plane[at until at + (width + 1) / 2])
        }
    }

    return #move packed
}

func vp9Digest(frame: *const PlanarFrame)->String
{
    let packed = packedVp9Frame(frame)
    return Hash.Md5.toString(Hash.Md5.compute(packed.toSlice()))
}

// Decodes a picture that depends on no other.
func decodeVp9Picture(packet: [..] const u8)->PlanarFrame fail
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
        block.size             = Vp9.Size8x8
        block.references       = [Vp9.IntraReference, Vp9.NoReference]
        block.transform        = transform
        block.chromaTransform  = transform ? transform - 1 : 0_u8
        block.filterLevel      = level
        result.owners[index]   = cast(u32, index)
    }

    return result
}
