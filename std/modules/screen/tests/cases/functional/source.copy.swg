#global #[Swag.StrictSafety]
#global private

using Swag, Core

// A pitched partial readback lands on the intended bottom-up rows and leaves padding intact.
#test
{
    const Height           = 7_u64
    const SourcePitch      = 48_u64
    const DestinationPitch = 52_u64
    const SourceLeft       = 2_u64
    const DestinationLeft  = 4_u64
    const Top              = 2_u64
    const Bottom           = 5_u64
    const RowBytes         = 12_u64
    var source:      Array!{u8}
    var destination: Array!{u8}
    source.resize(Height * SourcePitch)
    destination.resize(Height * DestinationPitch)
    Slice.fill(source.toSlice(), 0x12_u8)
    Slice.fill(destination.toSlice(), 0x5A_u8)
    for row in Top until Bottom
    {
        let start = row * SourcePitch + SourceLeft * 4
        Slice.fill(source.toSlice()[start until start + RowBytes], cast(u8, row + 1))
    }

    let sourceStart      = Top * SourcePitch + SourceLeft * 4
    let destinationStart = (Height - Bottom) * DestinationPitch + DestinationLeft * 4
    let sourceRows       = source.toSlice()[sourceStart until sourceStart + (Bottom - Top - 1) * SourcePitch + RowBytes]
    let destinationRows  = destination.toSlice()[destinationStart until destinationStart + (Bottom - Top - 1) * DestinationPitch + RowBytes]
    copyMappedBgraRows(destinationRows, sourceRows, MappedRowLayout{DestinationPitch, SourcePitch, RowBytes, Bottom - Top})

    for row in Height
    {
        for byte in DestinationPitch
        {
            let expected = row >= Top and
                           row < Bottom and
                           byte >= DestinationLeft * 4 and
                           byte < DestinationLeft * 4 + RowBytes ?
                           cast(u8, row + 1) : 0x5A_u8
            Swag.require(destination[(Height - 1 - row) * DestinationPitch + byte] == expected)
        }
    }
}
