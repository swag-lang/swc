//! Format: H.265/HEVC display order of the samples of a container.
//! Supported: Length-prefixed samples of any number of slices, with parameter sets in band or beside the stream.
//! Not supported: The pictures of an elementary byte stream, which its own index orders.
//! Role: This file reads the picture order that the slices of a sample state.
//
#global namespace Hevc
#global internal

using Core, Core.Errors

#[Swag.NoCopy]
struct OrderReader
{
    private
    {
        probe:      Decoder         // Follows the parameter sets and the picture order. It decodes nothing.
        order:      SampleOrder     // Of the last sample.
        lengthSize: u32
    }
}

impl OrderReader
{
    private mtd examine(source: *ByteSource, entry: SampleEntry) fail
    {
        const HeaderSize = 2_u64
        var position = 0_u64
        while entry.size - position >= .lengthSize + HeaderSize
        {
            let start = entry.offset + position
            try source.seek(start)
            let head = try source.peek(.lengthSize + HeaderSize)
            var size = 0_u64
            for byte in head[until .lengthSize]
            {
                size = (size << 8) | byte
            }

            let first  = head[.lengthSize]
            let second = head[.lengthSize + 1]
            position += .lengthSize
            if size < HeaderSize or size > entry.size - position
            {
                fail InvalidFormatError{"H.265 sample ends inside a NAL unit"}
            }

            let kind = (cast(u32, first) >> 1) & 63
            try source.seek(start + .lengthSize)
            if kind == NalSps or kind == NalPps
            {
                let bytes = (try source.peek(size))[HeaderSize until size]
                if isBaseLayerNal(first, second)
                {
                    discard try .probe.readParameterSet(kind, bytes)
                }
            }
            else if kind == NalEos or kind == NalEob
            {
                .probe.firstPicture = true
            }
            else if isVideoCodingNal(kind) and isBaseLayerNal(first, second) and second & 7
            {
                // The first slice tells. An end of sequence after it is a sample of its own in a container.
                const MaxPictureFields = 64_u64
                let count = Math.min(size, MaxPictureFields)
                try .placePicture((try source.peek(count))[HeaderSize until count], kind, (second & 7) - 1)
                return
            }

            position += size
        }
    }

    // Takes the picture whose first slice starts with `bytes`, clause 8.3.1.
    private mtd placePicture(bytes: [..] const u8, kind, temporal: u32) fail
    {
        unescapeRbsp(ref .probe.rbsp, bytes)
        var reader: BitReader
        reader.init(.probe.rbsp.toSlice())
        let isFirst = reader.bit() != 0
        if isIrapNal(kind)
        {
            discard reader.bit()
        }

        let setId = reader.ue()
        if not isFirst or reader.overran or setId >= 64 or not .probe.pps[setId].valid
        {
            fail InvalidFormatError{"H.265 sample lacks its first slice or a parameter set"}
        }

        let pps    = ref .probe.pps[setId]
        let sps    = unwrap .probe.sequenceOf(pps)
        let fields = try readSlicePictureFields(ref reader, sps, pps, kind)
        if reader.overran
        {
            fail InvalidFormatError{"H.265 slice header is truncated"}
        }

        .probe.updatePictureOrder(kind, temporal, fields.pocLsb, sps)
        .order = {.probe.pocValue, isIrapNal(kind) and .probe.noRaslOutput}
        .probe.firstPicture = false
    }
}

impl ISampleOrder for OrderReader
{
    mtd impl takeConfiguration(record: [..] const u8) fail { .lengthSize = try readConfigurationArrays(ref .probe, record) }

    mtd const impl canReorder()->bool
    {
        for ref sps in .probe.sps where sps.valid and sps.maxNumReorder
        {
            return .lengthSize != 0
        }

        return false
    }

    mtd impl readOrder(source: *ByteSource, entry: SampleEntry)->SampleOrder
    {
        .order.startsGroup = false
        catch .examine(source, entry)
        return .order
    }
}
