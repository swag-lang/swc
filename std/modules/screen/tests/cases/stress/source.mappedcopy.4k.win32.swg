#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Windows
#global private

using Swag, Core

// A pitched virtual-desktop copy flips the rows and preserves the destination padding.
#[Swag.TestTag("stress")]
#test
{
    const Width            = 7680_u64
    const Height           = 2168_u64
    const SourcePitch      = Width * 4 + 256
    const DestinationPitch = Width * 4 + 128
    const RowBytes         = Width * 4
    var source:    Array!{u8}
    var output:    Array!{u8}
    var reference: Array!{u8}
    source.resize(SourcePitch * Height)
    output.resize(DestinationPitch * Height)
    reference.resize(DestinationPitch * Height)
    Slice.fill(output.toSlice(), 0x5A_u8)
    Slice.fill(reference.toSlice(), 0x5A_u8)
    for row in Height
    {
        Slice.fill(source.toSlice()[row * SourcePitch until row * SourcePitch + RowBytes], cast(u8, row % 256))
    }

    #[Swag.Trusted("Both arrays hold 'Height' rows of 'RowBytes' bytes at the pitches given, as the sizes above show")]
    {
        let outputBottom = output.storage() + (Height - 1) * DestinationPitch
        copyMappedBgraRows(outputBottom, DestinationPitch, source.storage(), SourcePitch, RowBytes, Height)
    }

    for row in Height
    {
        let target = (Height - 1 - row) * DestinationPitch
        let start  = row * SourcePitch
        Slice.copy(reference.toSlice()[target until target + RowBytes], source.toSlice()[start until start + RowBytes])
    }

    Swag.require(Slice.equals(output.toSlice(), reference.toSlice()))
}
