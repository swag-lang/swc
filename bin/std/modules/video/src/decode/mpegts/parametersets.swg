//! Format: Parameter sets repeated inside a start-code-delimited H.264 or H.265 stream.
//! Supported: Several sets, their repetition, and one picture parameter set redefined at random access points.
//! Not supported: Redefinition of a sequence, or of several picture parameter sets.
//! Role: This file gathers the decoder configuration of a stream that carries it between pictures.
//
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
    opening:  Array!{u8}     // Definition the first picture used, once another one replaced it.
    source:   AnnexPictureSet
}

struct ParameterSets
{
    sets:       Array!{ParameterSet}
    changes:    Array!{AnnexPictureSet}     // Opening definition of the changing set, then the later ones.
    changedId:  u32
    isPending:  bool     // The last definition waits for its random access point.
    isInUse:    bool     // A picture was indexed.
    sequence:   u32      // Sequence of every indexed picture.
    headerSize: u64      // Bytes of a unit header.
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
    {
        if unit.size > unit.head.count
        {
            fail UnsupportedFormatError{"MPEG transport stream video parameter set exceeds the size limit"}
        }

        let bytes  = unit.head
        let source = AnnexPictureSet{unit.payload, sample, cast(u16, unit.size)}
        let known  = .find(kind, id)
        if not known
        {
            var entry: ParameterSet
            entry.kind     = kind
            entry.id       = id
            entry.sequence = sequence
            entry.source   = source
            entry.bytes.add(bytes)
            .sets.add(#move entry)
            return true
        }

        // The unit header can differ in fields that say nothing about the set.
        let isSame = known.bytes.count == bytes.count and
                     Memory.compare(known.bytes.storage() + .headerSize, bytes.buffer + .headerSize, bytes.count - .headerSize) == 0
        if isSame
        {
            return false
        }

        if .isInUse
        {
            let isRenewable = kind == .Picture and
                              sequence == known.sequence and
                              (not .changes.count or .changedId == id)
            if not isRenewable
            {
                fail UnsupportedFormatError{"MPEG transport stream changes its video parameter sets"}
            }

            if not .changes.count
            {
                known.source.sample = 0
                known.opening.add(known.bytes.toSlice())
                .changes.add(known.source)
                .changedId = id
            }

            .changes.add(source)
            .isPending = true
        }

        known.sequence = sequence
        known.source   = source
        known.bytes.clear()
        known.bytes.add(bytes)
        return true
    }

    // Checks that a picture entering the index decodes with the sets in force.
    mtd accept(sequence: u32, isSync: bool) fail
    {
        if .isInUse and (sequence != .sequence or (.isPending and not isSync))
        {
            fail UnsupportedFormatError{"MPEG transport stream changes its video parameter sets"}
        }

        .isInUse   = true
        .isPending = false
        .sequence  = sequence
    }
}

impl ParameterSet
{
    // Returns the definition in force at the first picture.
    mtd const openingBytes()->[..] const u8 => .opening.count ? .opening.toSlice() : .bytes.toSlice()
}
