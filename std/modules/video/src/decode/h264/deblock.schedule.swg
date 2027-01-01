//! Format: H.264/AVC decoder component.
//! Role: This file runs the deblocking filter of a picture over the lanes of the machine.
//
#global namespace H264
#global internal

using Core, Core.Math

private struct DeblockContext
{
    decoder:     *Decoder
    rowProgress: [*] u32
    nextRow:     u32     // The first row no lane has claimed yet.
}

// Filters the whole decoded picture.
func deblockPicture(dec: *Decoder)
{
    let sps       = unwrap dec.sps

    // Each row follows the one above two macroblocks behind, so a row keeps no more lanes busy than half its width.
    let laneCount = Math.min(Swag.workerCount(), cast(u32, sps.mbWidth) / 2, cast(u32, sps.mbHeight))
    if laneCount <= 1
    {
        for mbY in sps.mbHeight
        {
            for mbX in sps.mbWidth
            {
                deblockMb(dec, mbX, mbY)
            }
        }

        return
    }

    // A macroblock touches samples owned by its left and top neighbors. Rows therefore form a
    // wavefront: row Y may filter X once row Y-1 has completed X+1. The extra macroblock of
    // lead matters because the previous row's next vertical boundary overlaps the horizontal
    // edge being filtered here.
    //
    // Lanes claim rows in order rather than owning a fixed share of them. A lane then only ever
    // waits on a row some running lane has already claimed, so the picture completes whether
    // the lanes run together or one after another. `parallel for` promises neither: a cold loop
    // runs one lane alone on the caller before starting the others, so a lane that owned every
    // eighth row waited forever on a row belonging to a lane that had not started.
    var rowProgress: Array!{u32}
    rowProgress.resize(cast(u64, sps.mbHeight))
    var context = DeblockContext{dec, rowProgress.storage(), 0}
    parallel for |ref context| _ in cast(u64, laneCount)
    {
        let state  = ref context
        let width  = state.decoder.sps!.mbWidth
        let height = cast(u32, state.decoder.sps.mbHeight)
        for
        {
            let row = Atomic.add(ref state.nextRow, 1)
            if row >= height
            {
                break
            }

            let mbY = cast(s32, row)
            for mbX in width
            {
                if mbY > 0
                {
                    // The row above is normally one macroblock ahead, so this waits a few
                    // hundred cycles and the spin is what it should be. A wait far longer than
                    // that means the lane holding the answer has no core of its own, and
                    // spinning is what keeps it from getting one, so hand this one over.
                    let required = cast(u32, Math.min(mbX + 2, width))
                    var spins    = 0_u32
                    while Atomic.get(state.rowProgress + cast(u64, mbY) - 1) < required
                    {
                        spins += 1
                        if spins == 4096
                        {
                            Threading.Thread.yield()
                            spins = 0
                        }
                    }
                }

                deblockMb(state.decoder, mbX, mbY)
                Atomic.exchange(state.rowProgress + cast(u64, mbY), cast(u32, mbX) + 1)
            }
        }
    }
}

// Takes the picture parameters of the slice a macroblock came from, whose identity `sliceId` is.
#[Swag.Inline]
func selectDeblockPps(dec: *Decoder, sliceId: u16)
{
    dec.pps = dec.pictureSlices[cast(u64, sliceId) - 1].pps
}
