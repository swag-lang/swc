//! Role: This file states what a container index asks of a codec to place pictures that it has no display time for.
//
#global #[Swag.StrictSafety]
#global internal

using Core

// Where the picture of a sample is shown among the others of its group.
struct SampleOrder
{
    value:       s64
    startsGroup: bool     // The order of this picture and the next ones starts over.
}

// Reads the display order of samples in decoding order.
interface ISampleOrder
{
    // Reads the decoder configuration of the samples that follow.
    mtd takeConfiguration(record: [..] const u8) fail
        where ends me

    // Whether a sequence of the track can show its pictures in another order than it stores them.
    mtd const canReorder()->bool

    // Reads where the picture of the next sample in decoding order is shown.
    //
    // A damaged sample is shown right after the one before it.
    mtd readOrder(source: *ByteSource, entry: SampleEntry)->SampleOrder
        where ends me
}
