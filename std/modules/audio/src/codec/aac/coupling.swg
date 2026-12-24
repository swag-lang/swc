//! Format: Coupling channel elements of MPEG-4 AAC, ISO/IEC 14496-3 clauses 4.4.2.1 and 4.6.8.3.
//! Supported: Dependent coupling before and after temporal noise shaping, and independent coupling of the samples.
//! Not supported: Independent coupling in HE-AAC sound.
//! Role: This file reads what a coupling channel adds to the other channels, and adds it.
//
#global namespace Aac
#global internal

using Core, Core.Errors

private const MaxTargets   = 8
private const MaxGainLists = 2 * MaxTargets
private const NoList       = -1_s32

// Where a coupling channel is added to the others.
enum CouplingStage: u8
{
    BeforeShaping
    AfterShaping
    Samples
}

private struct CouplingTarget
{
    kind:  u32
    tag:   u32
    left:  s32     // List of gains for the first channel of the element.
    right: s32
}

// A channel that is not played, and is added to others.
struct Coupling
{
    tag:           u32
    isUsed:        bool     // The last access unit has it.
    stage:         CouplingStage
    targets:       [MaxTargets] CouplingTarget
    targetCount:   u32
    listCount:     u32
    hasSigns:      bool
    scale:         u32
    ics:           Ics
    gains:         [MaxGainLists, MaxBands] f32
    lines:         [FrameSamples] f32     // Spectrum, in the order of the windows.
    samples:       [FrameSamples] f32     // What independent coupling adds.
    overlap:       [FrameSamples] f32
    previousShape: s32
}

impl Coupling
{
    // Reads what comes before the channel, table 4.8.
    mtd readTargets(reader: *BitReader)
    {
        let isIndependent = reader.get1() != 0
        .targetCount = reader.get(3) + 1
        .listCount   = 0
        for ref target in .targets[until .targetCount]
        {
            let isPair = reader.get1() != 0
            target.kind  = isPair ? PairElement : SingleElement
            target.tag   = reader.get(4)
            target.left  = cast(s32, .listCount)
            target.right = NoList
            if isPair
            {
                // Neither channel named means that both have the same gains.
                let hasLeft  = reader.get1() != 0
                let hasRight = reader.get1() != 0
                if hasLeft and hasRight
                {
                    .listCount   += 1
                    target.right = cast(s32, .listCount)
                }
                else if hasLeft == hasRight
                {
                    target.right = target.left
                }
                else if hasRight
                {
                    target.right = target.left
                    target.left  = NoList
                }
            }

            .listCount += 1
        }

        let isAfter = reader.get1() != 0
        .stage    = isIndependent ? .Samples : isAfter ? .AfterShaping : .BeforeShaping
        .hasSigns = reader.get1() != 0
        .scale    = reader.get(2)
    }

    // Reads the gains that come after the channel. `books` are the codebooks of its bands, `bandCount` of them.
    mtd readGains(reader: *BitReader, books: [*] const s32, bandCount: s32) fail
    {
        // A step of the gains is an eighth, a fourth, a half, or the whole of a factor of two.
        let step = -0.125 * cast(f64, 1_u32 << .scale)
        for list in .listCount
        {
            let isCommon = not list or .stage == .Samples or reader.get1() != 0
            var gain     = 0_s32
            var factor   = 1_f32
            if isCommon and list
            {
                gain   = try readGainStep(reader)
                factor = cast(f32, Math.pow(2.0, step * cast(f64, gain)))
            }

            for band in bandCount
            {
                if not books[band]
                {
                    .gains[list, band] = 0
                    continue
                }

                if not isCommon
                {
                    gain += try readGainStep(reader)

                    // The lowest bit of a gain can be the sign of what it scales.
                    let exponent = .hasSigns ? gain >> 1 : gain
                    factor = cast(f32, Math.pow(2.0, step * cast(f64, exponent)))
                    if .hasSigns and gain & 1
                    {
                        factor = -factor
                    }
                }

                .gains[list, band] = factor
            }

            // The samples have one gain, whatever the bands.
            if .stage == .Samples
            {
                .gains[list, 0] = factor
            }
        }
    }

    private func readGainStep(reader: *BitReader)->s32 fail
    {
        let index = g_ScaleTree.decode(reader)
        if index < 0
        {
            fail InvalidFormatError{"AAC coupling gain code is invalid"}
        }

        return index - 60
    }

    // Adds this channel to one channel of `element`. `target` has the lines or the samples of that channel.
    mtd const add(element: ChannelElement, isRight: bool, offsets: [..] const u16, shortLines: s32, target: [*] f32)
    {
        for item in .targets[until .targetCount] where item.kind == element.kind and item.tag == element.tag
        {
            let list = isRight ? item.right : item.left
            if list == NoList
            {
                continue
            }

            if .stage == .Samples
            {
                let gain = .gains[list, 0]
                for index in FrameSamples
                {
                    target[index] += gain * .samples[index]
                }

                continue
            }

            var band   = 0_s32
            var window = 0_s32
            for group in .ics.numWindowGroups
            {
                for scaleBand in .ics.maxSfb
                {
                    let gain = .gains[list, band]
                    for item in window until window + .ics.groupLength[group]
                    {
                        for line in item * shortLines + offsets[scaleBand] until item * shortLines + offsets[scaleBand + 1]
                        {
                            target[line] += gain * .lines[line]
                        }
                    }

                    band += 1
                }

                window += .ics.groupLength[group]
            }
        }
    }
}
