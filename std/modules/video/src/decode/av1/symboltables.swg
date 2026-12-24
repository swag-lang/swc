//! Format: AV1 symbol tables.
//! Role: Prepares the adaptive tables of one frame for the next ones.
//
#global namespace Av1
#global internal

// Every adaptive table of a frame.
struct SymbolTables
{
    modes:        ModeSymbols
    coefficients: CoefficientSymbols
}

private func resetCounters(tables: [*] u16, count, size: u32)
{
    for index in count
    {
        tables[index * size + size - 1] = 0
    }
}

impl MotionSymbols
{
    mtd resetCounters()
    {
        Av1.resetCounters(ref .joint[0], 1, 4)
        for ref component in .components
        {
            Av1.resetCounters(ref component.sign[0], 1, 2)
            Av1.resetCounters(ref component.classes[0], 1, 11)
            Av1.resetCounters(ref component.class0[0], 1, 2)
            Av1.resetCounters(ref component.bits[0, 0], 10, 2)
            Av1.resetCounters(ref component.class0Fraction[0, 0], 2, 4)
            Av1.resetCounters(ref component.fraction[0], 1, 4)
            Av1.resetCounters(ref component.class0High[0], 1, 2)
            Av1.resetCounters(ref component.high[0], 1, 2)
        }
    }
}

impl SymbolTables
{
    // Lets every table adapt again as fast as a new one.
    mtd resetCounters()
    {
        let modes = ref .modes
        Av1.resetCounters(ref modes.intraFrameMode[0, 0, 0], 25, 13)
        Av1.resetCounters(ref modes.lumaMode[0, 0], 4, 13)
        Av1.resetCounters(ref modes.chromaMode[0, 0], 13, 13)
        Av1.resetCounters(ref modes.chromaModeWithLuma[0, 0], 13, 14)
        Av1.resetCounters(ref modes.angleDelta[0, 0], 8, 7)
        Av1.resetCounters(ref modes.intraCopy[0], 1, 2)
        Av1.resetCounters(ref modes.partition8[0, 0], 4, 4)
        Av1.resetCounters(ref modes.partition16[0, 0], 4, 10)
        Av1.resetCounters(ref modes.partition32[0, 0], 4, 10)
        Av1.resetCounters(ref modes.partition64[0, 0], 4, 10)
        Av1.resetCounters(ref modes.partition128[0, 0], 4, 8)
        Av1.resetCounters(ref modes.transform8[0, 0], 3, 2)
        Av1.resetCounters(ref modes.transform16[0, 0], 3, 3)
        Av1.resetCounters(ref modes.transform32[0, 0], 3, 3)
        Av1.resetCounters(ref modes.transform64[0, 0], 3, 3)
        Av1.resetCounters(ref modes.transformSplit[0, 0], 21, 2)
        Av1.resetCounters(ref modes.filterIntraMode[0], 1, 5)
        Av1.resetCounters(ref modes.filterIntra[0, 0], 22, 2)
        Av1.resetCounters(ref modes.segment[0, 0], 3, 8)
        Av1.resetCounters(ref modes.segmentPredicted[0, 0], 3, 2)
        Av1.resetCounters(ref modes.newMotion[0, 0], 6, 2)
        Av1.resetCounters(ref modes.globalMotion[0, 0], 2, 2)
        Av1.resetCounters(ref modes.referenceMotion[0, 0], 6, 2)
        Av1.resetCounters(ref modes.motionIndex[0, 0], 3, 2)
        Av1.resetCounters(ref modes.isInter[0, 0], 4, 2)
        Av1.resetCounters(ref modes.compound[0, 0], 5, 2)
        Av1.resetCounters(ref modes.skipMode[0, 0], 3, 2)
        Av1.resetCounters(ref modes.skip[0, 0], 3, 2)
        Av1.resetCounters(ref modes.compoundForward[0, 0, 0], 9, 2)
        Av1.resetCounters(ref modes.compoundBackward[0, 0, 0], 6, 2)
        Av1.resetCounters(ref modes.singleReference[0, 0, 0], 18, 2)
        Av1.resetCounters(ref modes.compoundReferenceKind[0, 0], 5, 2)
        Av1.resetCounters(ref modes.oneSidedReference[0, 0, 0], 9, 2)
        Av1.resetCounters(ref modes.compoundMode[0, 0], 8, 8)
        Av1.resetCounters(ref modes.interpolation[0, 0], 16, 3)
        Av1.resetCounters(ref modes.motionKind[0, 0], 22, 3)
        Av1.resetCounters(ref modes.overlapped[0, 0], 22, 2)
        Av1.resetCounters(ref modes.compoundIndex[0, 0], 6, 2)
        Av1.resetCounters(ref modes.compoundGroup[0, 0], 6, 2)
        Av1.resetCounters(ref modes.compoundKind[0, 0], 22, 2)
        Av1.resetCounters(ref modes.interIntra[0, 0], 3, 2)
        Av1.resetCounters(ref modes.interIntraMode[0, 0], 3, 4)
        Av1.resetCounters(ref modes.wedgeIndex[0, 0], 22, 16)
        Av1.resetCounters(ref modes.wedgeInterIntra[0, 0], 22, 2)
        Av1.resetCounters(ref modes.paletteLuma[0, 0, 0], 21, 2)
        Av1.resetCounters(ref modes.paletteChroma[0, 0], 2, 2)
        Av1.resetCounters(ref modes.paletteLumaSize[0, 0], 7, 7)
        Av1.resetCounters(ref modes.paletteChromaSize[0, 0], 7, 7)
        Av1.resetCounters(ref modes.deltaQuantizer[0], 1, 4)
        Av1.resetCounters(ref modes.deltaFilter[0], 1, 4)
        Av1.resetCounters(ref modes.deltaFilters[0, 0], 4, 4)
        Av1.resetCounters(ref modes.intraTransformKind7[0, 0, 0], 26, 7)
        Av1.resetCounters(ref modes.intraTransformKind5[0, 0, 0], 39, 5)
        Av1.resetCounters(ref modes.interTransformKind16[0, 0], 2, 16)
        Av1.resetCounters(ref modes.interTransformKind12[0], 1, 12)
        Av1.resetCounters(ref modes.interTransformKind2[0, 0], 4, 2)
        Av1.resetCounters(ref modes.lumaScaleSigns[0], 1, 8)
        Av1.resetCounters(ref modes.lumaScale[0, 0], 6, 16)
        Av1.resetCounters(ref modes.wiener[0], 1, 2)
        Av1.resetCounters(ref modes.selfGuided[0], 1, 2)
        Av1.resetCounters(ref modes.restoration[0], 1, 3)
        for kind in 2_u32
        {
            for size in 7_u32
            {
                for context in 5_u32
                {
                    modes.paletteColor[kind, size, context, size + 1] = 0
                }
            }
        }

        modes.motion.resetCounters()
        modes.copyMotion.resetCounters()

        let coefficients = ref .coefficients
        Av1.resetCounters(ref coefficients.zeroBlock[0, 0, 0], 65, 2)
        Av1.resetCounters(ref coefficients.end16[0, 0, 0], 4, 5)
        Av1.resetCounters(ref coefficients.end32[0, 0, 0], 4, 6)
        Av1.resetCounters(ref coefficients.end64[0, 0, 0], 4, 7)
        Av1.resetCounters(ref coefficients.end128[0, 0, 0], 4, 8)
        Av1.resetCounters(ref coefficients.end256[0, 0, 0], 4, 9)
        Av1.resetCounters(ref coefficients.end512[0, 0], 2, 10)
        Av1.resetCounters(ref coefficients.end1024[0, 0], 2, 11)
        Av1.resetCounters(ref coefficients.endExtra[0, 0, 0, 0], 90, 2)
        Av1.resetCounters(ref coefficients.dcSign[0, 0, 0], 6, 2)
        Av1.resetCounters(ref coefficients.baseEnd[0, 0, 0, 0], 40, 3)
        Av1.resetCounters(ref coefficients.base[0, 0, 0, 0], 420, 4)
        Av1.resetCounters(ref coefficients.range[0, 0, 0, 0], 168, 4)
    }
}

// Returns the tables of a frame that does not continue from another one.
func defaultSymbolTables(quantizer: u32)->SymbolTables
{
    let range = quantizer <= 20 ? 0_u32 : (quantizer <= 60 ? 1_u32 : (quantizer <= 120 ? 2_u32 : 3_u32))
    return {coefficients: DefaultCoefficientSymbols[range]}
}
