#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Midi

using Core

// Which tracks of a score are heard: the ones that are not muted and, once any is soloed, the
// soloed ones alone. The choice belongs to the reading and never changes the file.
struct TrackMix
{
    muted:  Array!{bool}     // One element per track of the score.
    soloed: Array!{bool}
}

impl TrackMix
{
    mtd resize(trackCount: u64)
        where ends .muted
        where ends .soloed
    {
        .muted.resize(trackCount)
        .soloed.resize(trackCount)
    }

    mtd const isMuted(track: u32)->bool   => track < .muted.count and .muted[track]
    mtd const isSoloed(track: u32)->bool  => track < .soloed.count and .soloed[track]
    mtd const hasSolo()->bool             => .soloed.contains(true)
    mtd const isChanged()->bool           => .hasSolo() or .muted.contains(true)
    mtd const isAudible(track: u32)->bool => not .isMuted(track) and (.isSoloed(track) or not .hasSolo())

    mtd reset()
        where ends .muted
        where ends .soloed
    {
        let trackCount = .muted.count
        .muted.clear()
        .soloed.clear()
        .resize(trackCount)
    }

    // Returns whether each track is heard, in the order of the file.
    mtd const audibleTracks()->Array!{bool}
    {
        var result: #returntype
        let hasSolo = .hasSolo()
        result.reserve(.muted.count)
        for isMuted, track in .muted
        {
            result.add(not isMuted and (.soloed[track] or not hasSolo))
        }

        return result
    }
}
