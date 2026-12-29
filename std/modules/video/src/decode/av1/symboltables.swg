#global #[Swag.StrictSafety]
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

// The last entry of a table counts the symbols it decoded, which sets how fast it adapts.
// `T` is one table or an array of them, of any depth.
private func resetCounters!{T}(tables: *T)
{
    #static if #typeof((deref tables)[0]) == u16
    {
        (deref tables)[#sizeof(T) / #sizeof(u16) - 1] = 0
    }
    else
    {
        for index in #sizeof(T) / #sizeof((deref tables)[0])
        {
            resetCounters(ref (deref tables)[index])
        }
    }
}

impl MotionSymbols
{
    mtd resetCounters()
    {
        Av1.resetCounters(ref .joint)
        for ref component in .components
        {
            Av1.resetCounters(ref component.sign)
            Av1.resetCounters(ref component.classes)
            Av1.resetCounters(ref component.class0)
            Av1.resetCounters(ref component.bits)
            Av1.resetCounters(ref component.class0Fraction)
            Av1.resetCounters(ref component.fraction)
            Av1.resetCounters(ref component.class0High)
            Av1.resetCounters(ref component.high)
        }
    }
}

impl SymbolTables
{
    // Lets every table adapt again as fast as a new one.
    mtd resetCounters()
    {
        let modes = ref .modes
        Av1.resetCounters(ref modes.intraFrameMode)
        Av1.resetCounters(ref modes.lumaMode)
        Av1.resetCounters(ref modes.chromaMode)
        Av1.resetCounters(ref modes.chromaModeWithLuma)
        Av1.resetCounters(ref modes.angleDelta)
        Av1.resetCounters(ref modes.intraCopy)
        Av1.resetCounters(ref modes.partition8)
        Av1.resetCounters(ref modes.partition16)
        Av1.resetCounters(ref modes.partition32)
        Av1.resetCounters(ref modes.partition64)
        Av1.resetCounters(ref modes.partition128)
        Av1.resetCounters(ref modes.transform8)
        Av1.resetCounters(ref modes.transform16)
        Av1.resetCounters(ref modes.transform32)
        Av1.resetCounters(ref modes.transform64)
        Av1.resetCounters(ref modes.transformSplit)
        Av1.resetCounters(ref modes.filterIntraMode)
        Av1.resetCounters(ref modes.filterIntra)
        Av1.resetCounters(ref modes.segment)
        Av1.resetCounters(ref modes.segmentPredicted)
        Av1.resetCounters(ref modes.newMotion)
        Av1.resetCounters(ref modes.globalMotion)
        Av1.resetCounters(ref modes.referenceMotion)
        Av1.resetCounters(ref modes.motionIndex)
        Av1.resetCounters(ref modes.isInter)
        Av1.resetCounters(ref modes.compound)
        Av1.resetCounters(ref modes.skipMode)
        Av1.resetCounters(ref modes.skip)
        Av1.resetCounters(ref modes.compoundForward)
        Av1.resetCounters(ref modes.compoundBackward)
        Av1.resetCounters(ref modes.singleReference)
        Av1.resetCounters(ref modes.compoundReferenceKind)
        Av1.resetCounters(ref modes.oneSidedReference)
        Av1.resetCounters(ref modes.compoundMode)
        Av1.resetCounters(ref modes.interpolation)
        Av1.resetCounters(ref modes.motionKind)
        Av1.resetCounters(ref modes.overlapped)
        Av1.resetCounters(ref modes.compoundIndex)
        Av1.resetCounters(ref modes.compoundGroup)
        Av1.resetCounters(ref modes.compoundKind)
        Av1.resetCounters(ref modes.interIntra)
        Av1.resetCounters(ref modes.interIntraMode)
        Av1.resetCounters(ref modes.wedgeIndex)
        Av1.resetCounters(ref modes.wedgeInterIntra)
        Av1.resetCounters(ref modes.paletteLuma)
        Av1.resetCounters(ref modes.paletteChroma)
        Av1.resetCounters(ref modes.paletteLumaSize)
        Av1.resetCounters(ref modes.paletteChromaSize)
        Av1.resetCounters(ref modes.deltaQuantizer)
        Av1.resetCounters(ref modes.deltaFilter)
        Av1.resetCounters(ref modes.deltaFilters)
        Av1.resetCounters(ref modes.intraTransformKind7)
        Av1.resetCounters(ref modes.intraTransformKind5)
        Av1.resetCounters(ref modes.interTransformKind16)
        Av1.resetCounters(ref modes.interTransformKind12)
        Av1.resetCounters(ref modes.interTransformKind2)
        Av1.resetCounters(ref modes.lumaScaleSigns)
        Av1.resetCounters(ref modes.lumaScale)
        Av1.resetCounters(ref modes.wiener)
        Av1.resetCounters(ref modes.selfGuided)
        Av1.resetCounters(ref modes.restoration)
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
        Av1.resetCounters(ref coefficients.zeroBlock)
        Av1.resetCounters(ref coefficients.end16)
        Av1.resetCounters(ref coefficients.end32)
        Av1.resetCounters(ref coefficients.end64)
        Av1.resetCounters(ref coefficients.end128)
        Av1.resetCounters(ref coefficients.end256)
        Av1.resetCounters(ref coefficients.end512)
        Av1.resetCounters(ref coefficients.end1024)
        Av1.resetCounters(ref coefficients.endExtra)
        Av1.resetCounters(ref coefficients.dcSign)
        Av1.resetCounters(ref coefficients.baseEnd)
        Av1.resetCounters(ref coefficients.base)
        Av1.resetCounters(ref coefficients.range)
    }
}

// Returns the tables of a frame that does not continue from another one.
func defaultSymbolTables(quantizer: u32)->SymbolTables
{
    let range = quantizer <= 20 ? 0_u32 : (quantizer <= 60 ? 1_u32 : (quantizer <= 120 ? 2_u32 : 3_u32))
    return {coefficients: DefaultCoefficientSymbols[range]}
}
