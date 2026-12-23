//! Format: Recovery point message of H.264 supplemental enhancement information.
//! Role: This file tells where a decode can start without an IDR picture.
//
#global namespace H264
#global internal

using Core

private const RecoveryPointMessage = 6_u32

// A point that a decode can start from, clause D.2.8.
//
// The pictures shown before the recovery is complete can miss parts of their references.
struct RecoveryPoint
{
    isFound:  bool
    isExact:  bool     // What follows the recovery is what a decode from the start would give.
    isBroken: bool     // The pictures around that point come from different sequences.
    delay:    u32      // How far the frame number of a reference picture advances until every sample is right.
}

impl RecoveryPoint
{
    // Looks for a recovery point in the messages of one unit, whose header byte is left out.
    func find(bytes: [..] const u8)->RecoveryPoint
    {
        var offset = 0_u64
        while offset + 2 < bytes.count
        {
            let kind = readSeiNumber(bytes, ref offset)
            let size = readSeiNumber(bytes, ref offset)
            if size > bytes.count - offset
            {
                break
            }

            if kind == RecoveryPointMessage
            {
                var reader: BitReader
                reader.init(bytes[offset until offset + size])
                var point: RecoveryPoint
                point.delay    = reader.ue()
                point.isExact  = reader.bit() != 0
                point.isBroken = reader.bit() != 0
                point.isFound  = not reader.overran
                return point
            }

            offset += size
        }

        return {}
    }
}

// Reads a type or a size of a supplemental message, which a run of 255 extends.
private func readSeiNumber(bytes: [..] const u8, offset: *u64)->u32
{
    var result = 0_u32
    while deref offset < bytes.count
    {
        let value = bytes[deref offset]
        deref offset += 1
        result       += value
        if value != 255
        {
            break
        }
    }

    return result
}

// A picture that starts a gradual refresh: every picture shown from `ready` on is right when the
// decode starts there, whatever the blocks not refreshed yet predict from.
struct RefreshPoint
{
    sample: u32
    ready:  u32
}

// The fields an access unit codes, as `Frame.structure` states them, or none when the parameter sets
// do not allow any.
struct CodedFields
{
    hasPicture: bool
    fields:     u8
    frameNum:   u32
}

// The frame number of a picture, which counts the reference pictures before it modulo `span`.
struct PictureNumber
{
    isFound:     bool
    isIdr:       bool
    isReference: bool
    value:       u32
    span:        u32
}

// One unit of an access unit, without its header byte.
struct SampleUnit
{
    kind:        u8
    isReference: bool
    bytes:       [..] const u8
}
