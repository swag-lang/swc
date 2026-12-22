//! Format: VP9 entropy probabilities and the compressed frame header.
//! Role: Holds the adaptive probabilities of a frame and applies the changes its compressed header codes.
//
#global namespace Vp9
#global internal

using Core.Math

struct MotionComponentProbabilities
{
    sign:           u8
    classes:        [10] u8
    class0:         u8
    bits:           [10] u8
    class0Fraction: [2, 3] u8     // By the integer bit of class zero.
    fraction:       [3] u8
    class0High:     u8
    high:           u8
}

// Every probability that adapts from frame to frame. The defaults are the values after a reset.
struct ProbabilityContext
{
    coefficients: CoefficientProbabilities = DefaultCoefficientProbabilities
    transform:    [3, 2, 3] u8 = [     // Largest size minus one, context, tree node.
                                        [[100, 0, 0], [66, 0, 0]],
                                        [[20, 152, 0], [15, 101, 0]],
                                        [[3, 136, 37], [5, 52, 13]]]
    skip:              [3] u8    = [192, 128, 64]
    interMode:         [7, 3] u8 = [[2, 173, 34], [7, 145, 85], [7, 166, 63], [7, 94, 66], [8, 64, 46], [17, 81, 31], [25, 29, 30]]
    interpolation:     [4, 2] u8 = [[235, 162], [36, 255], [34, 3], [149, 144]]
    intraInter:        [4] u8    = [9, 102, 187, 225]
    compound:          [5] u8    = [239, 183, 119, 96, 41]
    singleReference:   [5, 2] u8 = [[33, 16], [77, 74], [142, 142], [172, 170], [238, 247]]
    compoundReference: [5] u8    = [50, 126, 123, 221, 226]
    lumaMode:          [4, 9] u8 = [
        [65, 32, 18, 144, 162, 194, 41, 51, 98],
        [132, 68, 18, 165, 217, 196, 45, 40, 78],
        [173, 80, 19, 176, 240, 193, 64, 35, 46],
        [221, 135, 38, 194, 248, 121, 96, 85, 29]]
    chromaMode: [10, 9] u8 = [
        [120, 7, 76, 176, 208, 126, 28, 54, 103],
        [48, 12, 154, 155, 139, 90, 34, 117, 119],
        [67, 6, 25, 204, 243, 158, 13, 21, 96],
        [97, 5, 44, 131, 176, 139, 48, 68, 97],
        [83, 5, 42, 156, 111, 152, 26, 49, 152],
        [80, 5, 58, 178, 74, 83, 33, 62, 145],
        [86, 5, 32, 154, 192, 168, 14, 22, 163],
        [85, 5, 32, 156, 216, 148, 19, 29, 73],
        [77, 7, 64, 116, 132, 122, 37, 126, 120],
        [101, 21, 107, 181, 192, 103, 19, 67, 125]]
    partition: [16, 3] u8 = [     // Four contexts for each block size, from 8x8 to 64x64.
                                  [199, 122, 141], [147, 63, 159], [148, 133, 118], [121, 104, 114],
                                  [174, 73, 87], [92, 41, 83], [82, 99, 50], [53, 39, 39],
                                  [177, 58, 59], [68, 26, 63], [52, 79, 25], [17, 14, 12],
                                  [222, 34, 30], [72, 16, 44], [58, 32, 12], [10, 7, 6]]
    motionJoint:      [3] u8 = [32, 64, 96]
    motionComponents: [2] MotionComponentProbabilities = [     // Vertical, then horizontal.
                                                               {
                                                                   sign: 128,
                                                                   classes: [224, 144, 192, 168, 192, 176, 192, 198, 198, 245],
                                                                   class0: 216,
                                                                   bits: [136, 140, 148, 160, 176, 192, 224, 234, 234, 240],
                                                                   class0Fraction: [[128, 128, 64], [96, 112, 64]],
                                                                   fraction: [64, 96, 64],
                                                                   class0High: 160,
                                                                   high: 128},
                                                               {
                                                                   sign: 128,
                                                                   classes: [216, 128, 176, 160, 176, 176, 192, 198, 198, 208],
                                                                   class0: 208,
                                                                   bits: [136, 140, 148, 160, 176, 192, 224, 234, 234, 240],
                                                                   class0Fraction: [[128, 128, 64], [96, 112, 64]],
                                                                   fraction: [64, 96, 64],
                                                                   class0High: 160,
                                                                   high: 128}]
}

enum ReferenceMode: u8
{
    Single
    Compound
    Select     // Each block codes its own choice.
}

const TransformSelect = 4_u32

struct CompressedHeader
{
    transformMode: u32     // 0 through 3 bound the transform size, [[TransformSelect]] codes a size in each block.
    referenceMode: ReferenceMode
}

private func readProbabilityUpdate(reader: *RangeReader)->u8 fail
{
    // Zero retains the current probability. A present update stores the coded delta plus one.
    if not (try reader.read(252))
    {
        return 0
    }

    if not (try reader.read(128))
    {
        return cast(u8, (try reader.literal(4)) + 1)
    }

    if not (try reader.read(128))
    {
        return cast(u8, (try reader.literal(4)) + 17)
    }

    if not (try reader.read(128))
    {
        return cast(u8, (try reader.literal(5)) + 33)
    }

    let literal = try reader.literal(7)
    let delta   = literal < 65 ? literal : (literal * 2 - 65 + cast(u32, try reader.read(128)))
    return cast(u8, delta + 65)
}

private func recenter(value, center: u32)->u32
{
    if value > 2 * center
    {
        return value
    }

    return value & 1 ? center - (value + 1) / 2 : center + value / 2
}

func applyProbabilityUpdate(probability, update: u8)->u8
{
    Swag.assert(probability != 0)
    if not update
    {
        return probability
    }

    // VP9 codes distances with every thirteenth value first, starting at seven.
    let index    = cast(u32, update) - 1
    let ordinary = index < 20 ? 0_u32 : index - 19
    let distance = index < 20 ? 7 + 13 * index : min(253_u32, ordinary + (ordinary + 5) / 12)
    let center   = cast(u32, probability) - 1
    return cast(u8, center <= 127 ? 1 + recenter(distance, center) : 255 - recenter(distance, 254 - center))
}

private func updateProbabilities(reader: *RangeReader, probabilities: [..] u8) fail
{
    for ref probability in probabilities
    {
        deref probability = applyProbabilityUpdate(deref probability, try readProbabilityUpdate(reader))
    }
}

// Motion probabilities are replaced rather than adjusted.
private func replaceMotionProbabilities(reader: *RangeReader, probabilities: [..] u8) fail
{
    for ref probability in probabilities
    {
        if try reader.read(252)
        {
            deref probability = cast(u8, ((try reader.literal(7)) << 1) | 1)
        }
    }
}

private func updateCoefficients(reader: *RangeReader, probabilities: *CoefficientProbabilities, transformMode: u32) fail
{
    for size in min(3_u32, transformMode) + 1
    {
        if not (try reader.read(128))
        {
            continue
        }

        for plane in 2_u32
        {
            for reference in 2_u32
            {
                for band in 6_u32
                {
                    // Band zero holds the first coefficient, whose context only counts two neighbors.
                    for context in band ? 6_u32 : 3_u32
                    {
                        for node in 3_u32
                        {
                            let update = try readProbabilityUpdate(reader)
                            let before = (deref probabilities)[size, plane, reference, band, context, node]
                            (deref probabilities)[size, plane, reference, band, context, node] = applyProbabilityUpdate(before, update)
                        }
                    }
                }
            }
        }
    }
}

private func updateMotionProbabilities(reader: *RangeReader, context: *ProbabilityContext, highPrecision: bool) fail
{
    try replaceMotionProbabilities(reader, Swag.makeSlice(ref context.motionJoint[0], context.motionJoint.count))
    for ref component in context.motionComponents
    {
        try replaceMotionProbabilities(reader, Swag.makeSlice(ref component.sign, 1))
        try replaceMotionProbabilities(reader, Swag.makeSlice(ref component.classes[0], component.classes.count))
        try replaceMotionProbabilities(reader, Swag.makeSlice(ref component.class0, 1))
        try replaceMotionProbabilities(reader, Swag.makeSlice(ref component.bits[0], component.bits.count))
    }

    for ref component in context.motionComponents
    {
        try replaceMotionProbabilities(reader, Swag.makeSlice(ref component.class0Fraction[0, 0], 6))
        try replaceMotionProbabilities(reader, Swag.makeSlice(ref component.fraction[0], component.fraction.count))
    }

    if highPrecision
    {
        for ref component in context.motionComponents
        {
            try replaceMotionProbabilities(reader, Swag.makeSlice(ref component.class0High, 1))
            try replaceMotionProbabilities(reader, Swag.makeSlice(ref component.high, 1))
        }
    }
}

// Reads the compressed header and moves `context` from the saved probabilities to the ones the tiles use.
func readCompressedHeader(bytes: [..] const u8, layout: *const FrameLayout, context: *ProbabilityContext)->CompressedHeader fail
{
    var reader = try startRangeReader(bytes)
    var result: CompressedHeader
    if not layout.quantization.lossless
    {
        result.transformMode = try reader.literal(2)
        if result.transformMode == 3 and try reader.read(128)
        {
            result.transformMode = TransformSelect
        }
    }

    if result.transformMode == TransformSelect
    {
        for size in 3_u32
        {
            for transformContext in 2_u32
            {
                try updateProbabilities(ref reader, Swag.makeSlice(ref context.transform[size, transformContext, 0], size + 1))
            }
        }
    }

    try updateCoefficients(ref reader, ref context.coefficients, result.transformMode)
    try updateProbabilities(ref reader, Swag.makeSlice(ref context.skip[0], context.skip.count))
    let header = ref layout.header
    if header.kind != .Inter
    {
        return result
    }

    try updateProbabilities(ref reader, Swag.makeSlice(ref context.interMode[0, 0], #sizeof(context.interMode)))
    if layout.interpolation == .Switchable
    {
        try updateProbabilities(ref reader, Swag.makeSlice(ref context.interpolation[0, 0], #sizeof(context.interpolation)))
    }

    try updateProbabilities(ref reader, Swag.makeSlice(ref context.intraInter[0], context.intraInter.count))

    // Compound prediction averages references from both temporal directions.
    if (header.goldenSignBias != header.lastSignBias or header.altSignBias != header.lastSignBias) and
       try reader.read(128)
    {
        result.referenceMode = try reader.read(128) ? .Select : .Compound
    }

    if result.referenceMode == .Select
    {
        try updateProbabilities(ref reader, Swag.makeSlice(ref context.compound[0], context.compound.count))
    }

    if result.referenceMode != .Compound
    {
        try updateProbabilities(ref reader, Swag.makeSlice(ref context.singleReference[0, 0], #sizeof(context.singleReference)))
    }

    if result.referenceMode != .Single
    {
        try updateProbabilities(ref reader, Swag.makeSlice(ref context.compoundReference[0], context.compoundReference.count))
    }

    try updateProbabilities(ref reader, Swag.makeSlice(ref context.lumaMode[0, 0], #sizeof(context.lumaMode)))
    try updateProbabilities(ref reader, Swag.makeSlice(ref context.partition[0, 0], #sizeof(context.partition)))
    try updateMotionProbabilities(ref reader, context, layout.highPrecisionMotion)
    return result
}
