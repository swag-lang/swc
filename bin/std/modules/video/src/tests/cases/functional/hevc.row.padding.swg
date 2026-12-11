#global if #command == Swag.CompilerCommand.Test
#global private

using Core

// A lane can finish a picture after another lane has already read its top padding.
#test
{
    const Padding = cast(s32, Hevc.FramePadding)
    const Top     = 17_u16
    const Bottom  = 883_u16
    const Guard   = 397_u16

    for monochrome in [false, true]
    {
        for subsampling in [1_u32, 2]
        {
            var sps: Hevc.Sps
            sps.width           = 30
            sps.height          = 73
            sps.bitDepthLuma    = 10
            sps.bitDepthChroma  = 10
            sps.subWidthC       = subsampling
            sps.subHeightC      = subsampling
            sps.heightInCtbs    = 2
            sps.chromaArrayType = monochrome ? 0_u32 : 1_u32

            var frame:   Hevc.Frame
            var decoder: Hevc.Decoder
            for published in [false, true]
            {
                frame.prepare(ref sps, monochrome: monochrome)
                let bottom       = cast(s32, (frame.height - 1))
                let chromaBottom = cast(s32, frame.chromaHeight) - 1
                frame.lumaAtMutable(0, 0)[0]          = Top
                frame.lumaAtMutable(0, bottom)[0]     = Bottom
                frame.lumaAtMutable(0, -Padding)[0]   = Guard
                frame.lumaAtMutable(0, bottom + 1)[0] = Guard
                if not monochrome
                {
                    for component in 2_u32
                    {
                        frame.chromaAtMutable(component, 0, 0)[0]                = Top
                        frame.chromaAtMutable(component, 0, chromaBottom)[0]     = Bottom
                        frame.chromaAtMutable(component, 0, -Padding)[0]         = Guard
                        frame.chromaAtMutable(component, 0, chromaBottom + 1)[0] = Guard
                    }
                }

                decoder.current        = ref frame
                decoder.activeSps      = ref sps
                decoder.rowFiltering   = true
                decoder.extendedLines  = published ? 64_u32 : 0_u32
                decoder.filteredRows   = sps.heightInCtbs
                decoder.offsetRows     = sps.heightInCtbs
                decoder.collocatedRows = frame.colHeight

                if published
                {
                    frame.publishProgress(Hevc.Frame.progressOfLines(decoder.extendedLines))
                }

                let complete = expect decoder.finishPicture()
                Swag.require(complete == ref frame)
                Swag.require(frame.waitProgress(frame.progressComplete()) == frame.progressComplete())
                Swag.require(frame.lumaAtMutable(-Padding, bottom + Padding)[0] == Bottom)
                Swag.require(frame.lumaAtMutable(0, -Padding)[0] == (published ? Guard : Top))
                if not monochrome
                {
                    for component in 2_u32
                    {
                        Swag.require(frame.chromaAtMutable(component, -Padding, chromaBottom + Padding)[0] == Bottom)
                        Swag.require(frame.chromaAtMutable(component, 0, -Padding)[0] == (published ? Guard : Top))
                    }
                }
            }

            // A picture can fail after it published its first rows. It releases waiters with
            // failure and never publishes bottom padding as complete.
            frame.prepare(ref sps, monochrome: monochrome)
            let lowest = cast(s32, (frame.height - 1)) + Padding
            frame.lumaAtMutable(0, lowest)[0] = Guard
            frame.publishProgress(Hevc.Frame.progressOfLines(64))
            decoder.current = ref frame
            decoder.failPreparedPicture()
            Swag.require(not decoder.current)
            Swag.require(frame.waitProgress(frame.progressComplete()) == Hevc.FrameProgressFailed)
            Swag.require(frame.lumaAtMutable(0, lowest)[0] == Guard)
        }
    }
}
