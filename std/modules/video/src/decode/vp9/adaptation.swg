//! Format: VP9 backward adaptation.
//! Role: Counts the symbols of a frame and moves its probabilities toward the observed distribution.
//
#global namespace Vp9
#global internal

using Core.Math

// A binary tree of syntax decisions. A positive entry is the next node, a negative one the symbol plus
// one. Each node has its own probability of taking the first branch.
const IntraModeTree:     [9, 2] s8  = [[-1, 1], [-10, 2], [-2, 3], [4, 6], [-3, 5], [-5, -6], [-4, 7], [-9, 8], [-7, -8]]
const InterModeTree:     [3, 2] s8  = [[-3, 1], [-1, 2], [-2, -4]]
const PartitionTree:     [3, 2] s8  = [[-1, 1], [-2, 2], [-3, -4]]
const InterpolationTree: [2, 2] s8  = [[-1, 1], [-2, -3]]
const SegmentTree:       [7, 2] s8  = [[1, 2], [3, 4], [5, 6], [-1, -2], [-3, -4], [-5, -6], [-7, -8]]
const MotionJointTree:   [3, 2] s8  = [[-1, 1], [-2, 2], [-3, -4]]
const MotionClassTree:   [10, 2] s8 = [[-1, 1], [-2, 2], [3, 4], [-3, -4], [5, 6], [-5, -6], [-7, 7], [8, 9], [-8, -9], [-10, -11]]
const FractionTree:      [3, 2] s8  = [[-1, 1], [-2, 2], [-3, -4]]

#[Swag.Inline]
func readTree(reader: *RangeReader, tree: [*] const s8, probabilities: [*] const u8)->u32 fail
{
    var node = 0_u32
    while true
    {
        let entry = tree[2 * node + cast(u32, try reader.read(probabilities[node]))]
        if entry < 0
        {
            return cast(u32, -entry - 1)
        }

        node = cast(u32, entry)
    }
}

// One coefficient context counts its zero, one and larger tokens, the end of block decisions that
// stopped the block, and all the end of block decisions.
alias CoefficientCounts = [6, 6, 5] u32

struct MotionComponentCounts
{
    sign:           [2] u32
    classes:        [11] u32
    class0:         [2] u32
    bits:           [10, 2] u32
    class0Fraction: [2, 4] u32
    fraction:       [4] u32
    class0High:     [2] u32
    high:           [2] u32
}

// Only holds `u32` counters, which [[SymbolCounts.add]] relies on.
struct SymbolCounts
{
    coefficients:      [4, 2, 2, 6, 6, 5] u32
    transform:         [3, 2, 4] u32
    skip:              [3, 2] u32
    interMode:         [7, 4] u32
    interpolation:     [4, 3] u32
    intraInter:        [4, 2] u32
    compound:          [5, 2] u32
    singleReference:   [5, 2, 2] u32
    compoundReference: [5, 2] u32
    lumaMode:          [4, 10] u32
    chromaMode:        [10, 10] u32
    partition:         [16, 4] u32
    motionJoint:       [4] u32
    motionComponents:  [2] MotionComponentCounts
}

impl SymbolCounts
{
    mtd add(other: *const SymbolCounts)
    {
        let into = cast([*] u32, me)
        let from = cast([*] const u32, other)
        for index in #sizeof(SymbolCounts) / #sizeof(u32)
        {
            into[index] += from[index]
        }
    }
}

#[Swag.Inline]
private func observedProbability(first, total: u32)->u32
{
    return cast(u32, clamp((cast(u64, first) * 256 + total / 2) / total, 1, 255))
}

#[Swag.Inline]
private func blendProbability(before, observed, factor: u32)->u8
{
    return cast(u8, (before * (256 - factor) + observed * factor + 128) >> 8)
}

private func adaptCoefficient(before: u8, first, second, maxFactor: u32)->u8
{
    const Saturation = 24_u32
    let total = first + second
    return total ? blendProbability(before, observedProbability(first, total), maxFactor * min(total, Saturation) / Saturation) : before
}

private func adaptSymbol(before: u8, first, second: u32)->u8
{
    // 128 * count / 20 with the rounding of the format.
    const Factors = [0_u32, 6, 12, 19, 25, 32, 38, 44, 51, 57, 64, 70, 76, 83, 89, 96, 102, 108, 115, 121, 128]
    let total = first + second
    return total ? blendProbability(before, observedProbability(first, total), Factors[min(total, 20_u32)]) : before
}

private func adaptDecisions(before: [..] const u8, counts: [*] const u32, after: [*] u8)
{
    for probability, index in before
    {
        after[index] = adaptSymbol(probability, counts[2 * index], counts[2 * index + 1])
    }
}

private func adaptTree(tree: [*] const s8, node: u32, before: [*] const u8, counts: [*] const u32, after: [*] u8)->u32
{
    var branch: [2] u32
    for side in 2_u32
    {
        let entry = tree[2 * node + side]
        branch[side] = entry < 0 ? counts[cast(u32, -entry - 1)] : adaptTree(tree, cast(u32, entry), before, counts, after)
    }

    after[node] = adaptSymbol(before[node], branch[0], branch[1])
    return branch[0] + branch[1]
}

// Adapts `rows` consecutive contexts of `symbols` alternatives each.
private func adaptTrees(tree: [*] const s8, rows, symbols: u32, before: [*] const u8, counts: [*] const u32, after: [*] u8)
{
    for row in rows
    {
        let first = row * (symbols - 1)
        discard adaptTree(tree, 0, before + first, counts + row * symbols, after + first)
    }
}

// `before` is the context the frame started from and `after` receives the result. The changes the
// compressed header made to `after` only served the frame itself.
func adaptCoefficients(after: *ProbabilityContext, before: *const ProbabilityContext, counts: *const SymbolCounts, maxFactor: u32)
{
    const Contexts = 4 * 2 * 2 * 6 * 6
    let output = cast([*] u8, ref after.coefficients)
    let input  = cast([*] const u8, ref before.coefficients)
    let tokens = cast([*] const u32, ref counts.coefficients)
    for context in Contexts
    {
        let count = tokens + context * 5
        if count[4] + count[0] + count[1] + count[2] == 0
        {
            // The three unused contexts of band zero stay zero, and the others keep their value.
            for node in 3_u32
            {
                output[context * 3 + node] = input[context * 3 + node]
            }

            continue
        }

        // The first node decides whether the block has more coefficients, so its first branch counts the
        // stops as the format's own statistics do.
        output[context * 3]     = adaptCoefficient(input[context * 3], count[3], count[4] - count[3], maxFactor)
        output[context * 3 + 1] = adaptCoefficient(input[context * 3 + 1], count[0], count[1] + count[2], maxFactor)
        output[context * 3 + 2] = adaptCoefficient(input[context * 3 + 2], count[1], count[2], maxFactor)
    }
}

func adaptModes(after: *ProbabilityContext, before: *const ProbabilityContext, counts: *const SymbolCounts, layout: *const FrameLayout, transformMode: u32)
{
    adaptDecisions(Swag.makeSlice(ref before.intraInter[0], before.intraInter.count), ref counts.intraInter[0, 0], ref after.intraInter[0])
    adaptDecisions(Swag.makeSlice(ref before.compound[0], before.compound.count), ref counts.compound[0, 0], ref after.compound[0])
    adaptDecisions(Swag.makeSlice(ref before.compoundReference[0], before.compoundReference.count), ref counts.compoundReference[0, 0], ref after.compoundReference[0])
    adaptDecisions(Swag.makeSlice(ref before.singleReference[0, 0], 10), ref counts.singleReference[0, 0, 0], ref after.singleReference[0, 0])
    adaptDecisions(Swag.makeSlice(ref before.skip[0], before.skip.count), ref counts.skip[0, 0], ref after.skip[0])
    adaptTrees(InterModeTree.buffer, 7, 4, ref before.interMode[0, 0], ref counts.interMode[0, 0], ref after.interMode[0, 0])
    adaptTrees(IntraModeTree.buffer, 4, 10, ref before.lumaMode[0, 0], ref counts.lumaMode[0, 0], ref after.lumaMode[0, 0])
    adaptTrees(IntraModeTree.buffer, 10, 10, ref before.chromaMode[0, 0], ref counts.chromaMode[0, 0], ref after.chromaMode[0, 0])
    adaptTrees(PartitionTree.buffer, 16, 4, ref before.partition[0, 0], ref counts.partition[0, 0], ref after.partition[0, 0])
    if layout.interpolation == .Switchable
    {
        adaptTrees(InterpolationTree.buffer, 4, 3, ref before.interpolation[0, 0], ref counts.interpolation[0, 0], ref after.interpolation[0, 0])
    }

    if transformMode == TransformSelect
    {
        for size in 3_u32
        {
            for context in 2_u32
            {
                // Each decision separates one size from all the larger ones.
                var larger = 0_u32
                for node in size + 1
                {
                    larger += counts.transform[size, context, node + 1]
                }

                for node in size + 1
                {
                    after.transform[size, context, node] = adaptSymbol(before.transform[size, context, node], counts.transform[size, context, node], larger)
                    larger -= counts.transform[size, context, node + 1]
                }
            }
        }
    }
}

func adaptMotion(after: *ProbabilityContext, before: *const ProbabilityContext, counts: *const SymbolCounts, highPrecision: bool)
{
    discard adaptTree(MotionJointTree.buffer, 0, ref before.motionJoint[0], ref counts.motionJoint[0], ref after.motionJoint[0])
    for index in 2_u32
    {
        let output = ref after.motionComponents[index]
        let input  = ref before.motionComponents[index]
        let count  = ref counts.motionComponents[index]
        output.sign   = adaptSymbol(input.sign, count.sign[0], count.sign[1])
        output.class0 = adaptSymbol(input.class0, count.class0[0], count.class0[1])
        discard adaptTree(MotionClassTree.buffer, 0, ref input.classes[0], ref count.classes[0], ref output.classes[0])
        adaptDecisions(Swag.makeSlice(ref input.bits[0], input.bits.count), ref count.bits[0, 0], ref output.bits[0])
        adaptTrees(FractionTree.buffer, 2, 4, ref input.class0Fraction[0, 0], ref count.class0Fraction[0, 0], ref output.class0Fraction[0, 0])
        discard adaptTree(FractionTree.buffer, 0, ref input.fraction[0], ref count.fraction[0], ref output.fraction[0])
        if highPrecision
        {
            output.class0High = adaptSymbol(input.class0High, count.class0High[0], count.class0High[1])
            output.high       = adaptSymbol(input.high, count.high[0], count.high[1])
        }
    }
}
