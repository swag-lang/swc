//! Format: Format-neutral display order of codecs that store reference pictures ahead of time.
//! Supported: Ranking the samples of a track by presentation time, and holding decoded pictures until their turn.
//! Not supported: This file does not decode a concrete picture format.
//! Role: This file owns the display order that MPEG-1, MPEG-2, MPEG-4 Part 2 and RealVideo tracks share.
//
#global #[Swag.StrictSafety]
#global internal

using Core, Pixel

// Ranks the samples of `frames` that `sampleAtRank` does not hold yet by presentation time. Equal
// times keep the order the container stated.
func rankByTime(sampleAtRank: *Array!{u32}, frames: [..] const SampleEntry)
    where ends sampleAtRank
{
    sampleAtRank.reserve(frames.count)
    for index in sampleAtRank.count until frames.count
    {
        var at = sampleAtRank.count
        while at and frames[sampleAtRank[at - 1]].presentationTime > frames[index].presentationTime
        {
            at -= 1
        }

        sampleAtRank.insertAt(at, cast(u32, index))
    }
}

// Holds decoded pictures while the ones to show before them are decoded.
struct PictureQueue!{Capacity: u64}
{
    pictures:  [Capacity] PlanarFrame
    times:     [Capacity] s64     // What orders the pictures. Any clock that grows with the display order.
    count:     u64
    firstRank: u64     // Display rank of the next picture the queue gives up.
}

impl PictureQueue
{
    // Empties the queue, which goes on with the picture of display rank `rank`.
    mtd restart(rank: u64)
    {
        .count     = 0
        .firstRank = rank
    }

    // Returns the picture that the next [[PictureQueue.push]] adds, for a decoder to fill.
    mtd free()->*PlanarFrame => ref .pictures[.count]

    mtd push(time: s64)
    {
        .times[.count] = time
        .count         += 1
    }

    // Returns the held picture that is shown first.
    mtd const earliest()->u64
    {
        var at = 0_u64
        for index in .count where .times[index] < .times[at]
        {
            at = index
        }

        return at
    }

    // Gives up the held picture `at`. `target` receives it and leaves its storage to the queue.
    mtd remove(at: u64, target: maybe *PlanarFrame = null)
        where .pictures apart from target
        where ends me
        where ends target.alpha
        where ends target.chromaB
        where ends target.chromaR
        where ends target.luma
    {
        if target
        {
            Core.swap(target, ref .pictures[at])
        }

        .count -= 1
        if at != .count
        {
            // Through a third picture, since both places are in the same array.
            var given: PlanarFrame
            Core.swap(ref given, ref .pictures[at])
            Core.swap(ref given, ref .pictures[.count])
            Core.swap(ref given, ref .pictures[at])
            .times[at] = .times[.count]
        }

        .firstRank += 1
    }
}
