//! Format: Parameter sets repeated inside a start-code-delimited H.264 or H.265 stream.
//! Supported: Several sets, their repetition, and their redefinition, that of a sequence included.
//! Role: This file gathers the decoder configuration of a stream that carries it between pictures.
//
#global #[Swag.StrictSafety]
#global namespace MpegTs
#global internal

using Core, Core.Errors

enum ParameterSetKind
{
    Video     // H.265 only.
    Sequence
    Picture
}

struct ParameterSet
{
    kind:     ParameterSetKind
    id:       u32
    sequence: u32            // Sequence a picture parameter set refers to.
    bytes:    Array!{u8}     // Latest definition, with its unit header.
    isStale:  bool           // The sequence it refers to was redefined after it.
}

struct ParameterSets
{
    sets:            Array!{ParameterSet}
    opening:         Array!{ParameterSet}        // Those in force at the first picture.
    openingSequence: u32                         // Sequence of that picture.
    history:         Array!{AnnexPictureSet}     // Every definition, in stream order.
    hasChanged:      bool                        // Some came after the first picture.
    isRenewed:       bool                        // The sequence in use was redefined since the last picture.
    isInUse:         bool                        // A picture was indexed.
    sequence:        u32                         // Sequence of the last indexed picture.
    headerSize:      u64                         // Bytes of a unit header.
}

impl ParameterSets
{
    mtd find(kind: ParameterSetKind, id: u32)->maybe *ParameterSet
    {
        for ref entry in .sets where entry.kind == kind and entry.id == id
        {
            return entry
        }

        return null
    }

    // Records a definition and reports whether the decoder has yet to read it.
    mtd define(kind: ParameterSetKind, id, sequence: u32, unit: *const CodedUnit, sample: u32)->bool fail
        where ends .history
        where ends .sets
        where ends me
        where .history apart from unit
        where .sets apart from unit
    {
        // Sequence and picture sets each have at most this many identifiers.
        const KeySpan = 256_u32

        if unit.size > unit.head.count
        {
            fail UnsupportedFormatError{"MPEG transport stream video parameter set exceeds the size limit"}
        }

        let bytes = unit.head
        var known = .find(kind, id)
        if known
        {
            // The unit header can differ in fields that say nothing about the set.
            let isSame = known.bytes.count == bytes.count and
                         Slice.equals(known.bytes.toSlice()[.headerSize until known.bytes.count], bytes[.headerSize until bytes.count])
            if isSame
            {
                let isStale = known.isStale
                known.isStale = false
                return isStale
            }
        }
        else
        {
            .sets.add({kind: kind, id: id})
            known = .sets.backPtr()
        }

        let entry = known
        entry.sequence = sequence
        entry.isStale  = false
        // The unit can be seen as showing the entry, so the copy is made apart from it.
        var stored: Array!{u8}
        stored.add(bytes)
        entry.bytes = #move stored
        if kind == .Video
        {
            return true
        }

        let isSequence = kind == .Sequence
        .hasChanged = .hasChanged or .isInUse
        .history.add({
            offset: unit.payload,
            sample: sample,
            size: cast(u16, unit.size),
            key: cast(u16, 1 + id + (isSequence ? 0 : KeySpan))})
        if isSequence
        {
            .isRenewed = .isRenewed or (.isInUse and id == .sequence)
            for ref other in .sets where other.kind == .Picture and other.sequence == id
            {
                other.isStale = true
            }
        }

        return true
    }

    // Reports whether a picture of `sequence` cannot follow those already indexed.
    mtd const changesSequence(sequence: u32)->bool => .isInUse and (.isRenewed or sequence != .sequence)

    // Records that a picture of `sequence` enters the index.
    mtd accept(sequence: u32)
        where ends .opening
    {
        if not .isInUse
        {
            .isInUse         = true
            .opening         = .sets
            .openingSequence = sequence
        }

        .isRenewed = false
        .sequence  = sequence
    }

    // Returns the definitions a decoder installs along the stream, or nothing when none changes.
    mtd const changes()->[..] const AnnexPictureSet => .hasChanged ? .history.toSlice() : []
}
