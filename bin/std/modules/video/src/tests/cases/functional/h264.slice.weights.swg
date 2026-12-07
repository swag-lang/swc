#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Errors

private func assertInvalidChromaOffset(payload: [..] const u8)
{
    var slice: H264.Slice
    slice.header.type        = H264.SliceTypeP
    slice.header.refCount[0] = 1
    slice.bits.init(payload)

    var rejected: Swag.Error
    discard catch slice.parseWeights(hasChroma: true) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
}

// Both weighted chroma offsets use the same signed range as luma offsets.
#test
{
    const CbOffsetTooHigh: [3] u8 = [0x60, 0x10, 0x0C]
    const CrOffsetTooHigh: [3] u8 = [0x78, 0x04, 0x00]
    assertInvalidChromaOffset(CbOffsetTooHigh)
    assertInvalidChromaOffset(CrOffsetTooHigh)
}

// A reused slice clears its aggregate and restores the active reference weights.
#test
{
    // The second L0 entry carries a Cr offset, even if a job never uses that entry.
    const Weighted: [4] u8 = [0xE0, 0x62, 0xA9, 0x60]

    // Ref 0 signals the identity luma weight 64, and both refs default to chroma weight 128.
    const ExplicitDefault: [6] u8 = [0xE0, 0x1C, 0x44, 0x04, 0x04, 0x60]
    const Plain:           [2] u8 = [0xE0, 0x60]
    const Implicit:        [2] u8 = [0xA8, 0x46]

    let decoder = Memory.new!{H264.Decoder}()
    defer Memory.delete(decoder)
    var slice: H264.Slice
    decoder.spsSet.add(H264.Sps{chromaArrayType: 1, pocType: 2, log2MaxFrameNum: 4})
    decoder.ppsSet.add(H264.Pps{valid: true, defaultRefCount: [2_u32, 1], weightedPred: true, initQp: 26})

    decoder.rbsp.add(Swag.makeSlice(ref Weighted[0], Weighted.count))
    let weightedHeader = expect slice.parseHeader(decoder, refIdc: 0, isIdr: false)
    Swag.require(weightedHeader and slice.useWeights and slice.hasNonDefaultUniWeight and not slice.useImplicit)
    Swag.require(slice.refs[0, 0].crOffset == 0 and slice.refs[0, 1].crOffset == 1)

    decoder.rbsp.clear()
    decoder.rbsp.add(Swag.makeSlice(ref ExplicitDefault[0], ExplicitDefault.count))
    let defaultHeader = expect slice.parseHeader(decoder, refIdc: 0, isIdr: false)
    Swag.require(defaultHeader and slice.useWeights and not slice.hasNonDefaultUniWeight)
    Swag.require(slice.refs[0, 0].lumaWeight == 64 and slice.refs[0, 1].crWeight == 128)
    Swag.require(slice.refs[0, 1].crOffset == 0)

    decoder.ppsSet[0].weightedPred = false
    decoder.rbsp.clear()
    decoder.rbsp.add(Swag.makeSlice(ref Plain[0], Plain.count))
    let plainHeader = expect slice.parseHeader(decoder, refIdc: 0, isIdr: false)
    Swag.require(plainHeader and
                 not slice.useWeights and
                 not slice.hasNonDefaultUniWeight and
                 not slice.useImplicit)
    Swag.require(slice.refs[0, 1].crWeight == 1)

    decoder.ppsSet[0].weightedBipredIdc = 2
    decoder.rbsp.clear()
    decoder.rbsp.add(Swag.makeSlice(ref Implicit[0], Implicit.count))
    let implicitHeader = expect slice.parseHeader(decoder, refIdc: 0, isIdr: false)
    Swag.require(implicitHeader and
                 not slice.useWeights and
                 not slice.hasNonDefaultUniWeight and
                 slice.useImplicit)
}
