//! Format: MPEG-1 and MPEG-2 Layer II packet decoder component.
//! Supported: The bit allocation, quantizer, and scalefactor tables of ISO/IEC 11172-3 and ISO/IEC 13818-3.
//! Not supported: Layer I and the multichannel extension.
//! Role: This file owns the constant tables of the Layer II decoder.
//
#global #[Swag.StrictSafety]
#global namespace Mp2
#global internal

using Core

// How one coded value stands for the samples of a subband.
struct Quantizer
{
    levels:    u32
    bits:      u32      // Width of one coded value.
    isGrouped: bool     // One value holds three samples.
}

// The quantizers of table B.4. Entry zero is a subband without samples.
const Quantizers: [18] Quantizer = [
    {0,     0,  false},
    {3,     5,  true},
    {5,     7,  true},
    {7,     3,  false},
    {9,     10, true},
    {15,    4,  false},
    {31,    5,  false},
    {63,    6,  false},
    {127,   7,  false},
    {255,   8,  false},
    {511,   9,  false},
    {1023,  10, false},
    {2047,  11, false},
    {4095,  12, false},
    {8191,  13, false},
    {16383, 14, false},
    {32767, 15, false},
    {65535, 16, false}]

// Successive subbands that state their quantizer the same way.
struct Allocation
{
    subbands:   u64
    bits:       u32     // Width of the field that selects a quantizer.
    quantizers: [..] const u8
}

private const FineLow:   [16] u8 = [0, 1, 3, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17]
private const FineHigh:  [16] u8 = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 17]
private const Coarse:    [8] u8  = [0, 1, 2, 3, 4, 5, 6, 17]
private const Coarsest:  [4] u8  = [0, 1, 2, 17]
private const Thirds:    [16] u8 = [0, 1, 2, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16]
private const Continued: [16] u8 = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]

// Tables B.2a and B.2b, which differ in the number of subbands only.
const HighRateAllocation: [4] Allocation = [
    {3,  4, FineLow},
    {8,  4, FineHigh},
    {12, 3, Coarse},
    {7,  2, Coarsest}]

// Tables B.2c and B.2d, for the lowest bit rates.
const LowRateAllocation: [2] Allocation = [
    {2,  4, Thirds},
    {10, 3, Thirds}]

// Table B.1 of ISO/IEC 13818-3, for the low sampling frequencies.
const LowFrequencyAllocation: [3] Allocation = [
    {4,  4, Continued},
    {7,  3, Thirds},
    {19, 2, Thirds}]

private func buildScalefactors()->[64] f32
{
    var values: #returntype
    for index in values.count
    {
        values[index] = cast(f32, Math.pow(2_f64, 1 - cast(f64, index) / 3))
    }

    return values
}

const Scalefactors = #run buildScalefactors()
