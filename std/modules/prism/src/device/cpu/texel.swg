#global internal
#global namespace CpuTexel

using Core, Core.Math

// The texels of the CPU device: their conversion to and from floats, and the filter that builds
// mip levels. Every operation is IEEE 754 binary32 arithmetic in a fixed order, so the bytes are
// the same on every host. Conversions to a format round to nearest even; the sRGB transfer
// functions are tables, never `pow`.

// Linear value of each 8-bit sRGB code, rounded to binary32.
const SrgbToLinear: [256] f32 = [
    0, 0.000303526991, 0.000607053982, 0.000910580973, 0.00121410796, 0.00151763496, 0.00182116195, 0.00212468882,
    0.00242821593, 0.0027317428, 0.00303526991, 0.00334653584, 0.00367650739, 0.00402471703, 0.00439144205, 0.00477695325,
    0.00518151652, 0.00560539169, 0.00604883302, 0.00651209056, 0.00699541019, 0.00749903219, 0.00802319311, 0.00856812578,
    0.00913405884, 0.00972121768, 0.010329823, 0.0109600937, 0.0116122449, 0.012286488, 0.0129830325, 0.0137020834,
    0.0144438436, 0.0152085144, 0.0159962941, 0.0168073755, 0.0176419541, 0.01850022, 0.0193823613, 0.0202885624,
    0.0212190095, 0.0221738853, 0.0231533665, 0.0241576321, 0.0251868591, 0.0262412224, 0.0273208916, 0.02842604,
    0.0295568351, 0.0307134446, 0.0318960324, 0.0331047662, 0.0343398079, 0.0356013142, 0.0368894488, 0.0382043719,
    0.0395462364, 0.0409151986, 0.0423114114, 0.043735031, 0.045186203, 0.0466650873, 0.0481718257, 0.0497065671,
    0.0512694567, 0.0528606474, 0.054480277, 0.0561284907, 0.0578054301, 0.0595112368, 0.0612460524, 0.0630100146,
    0.064803265, 0.0666259378, 0.0684781671, 0.0703600943, 0.0722718537, 0.0742135718, 0.0761853829, 0.078187421,
    0.0802198201, 0.0822827071, 0.0843762085, 0.0865004584, 0.0886555836, 0.0908417106, 0.0930589661, 0.0953074694,
    0.097587347, 0.0998987257, 0.102241732, 0.104616486, 0.107023105, 0.10946171, 0.111932427, 0.114435375,
    0.116970666, 0.119538426, 0.122138776, 0.124771819, 0.127437681, 0.130136475, 0.13286832, 0.135633335,
    0.138431609, 0.141263291, 0.144128472, 0.147027269, 0.149959788, 0.152926147, 0.155926466, 0.158960834,
    0.162029371, 0.165132195, 0.168269396, 0.171441108, 0.174647406, 0.177888423, 0.18116425, 0.18447499,
    0.187820777, 0.191201687, 0.194617838, 0.198069319, 0.20155625, 0.205078736, 0.208636865, 0.212230757,
    0.215860501, 0.219526201, 0.223227963, 0.226965874, 0.230740055, 0.23455058, 0.238397568, 0.242281124,
    0.246201321, 0.25015828, 0.254152089, 0.258182853, 0.262250662, 0.266355604, 0.270497799, 0.274677306,
    0.278894275, 0.283148736, 0.287440836, 0.291770637, 0.296138257, 0.300543785, 0.304987311, 0.309468925,
    0.313988715, 0.318546772, 0.323143214, 0.327778101, 0.332451522, 0.337163627, 0.341914415, 0.346704066,
    0.351532608, 0.356400132, 0.361306787, 0.366252601, 0.371237695, 0.376262128, 0.38132602, 0.386429429,
    0.391572475, 0.396755219, 0.401977777, 0.407240212, 0.412542611, 0.417885065, 0.423267663, 0.428690493,
    0.434153646, 0.439657182, 0.445201188, 0.450785786, 0.456411034, 0.462076992, 0.467783809, 0.473531485,
    0.479320168, 0.48514995, 0.491020858, 0.496932983, 0.502886474, 0.50888133, 0.514917672, 0.520995557,
    0.527115107, 0.533276379, 0.539479494, 0.545724452, 0.55201143, 0.558340371, 0.564711511, 0.571124852,
    0.577580452, 0.584078431, 0.590618849, 0.597201765, 0.603827357, 0.610495567, 0.617206573, 0.623960376,
    0.630757153, 0.637596846, 0.644479692, 0.651405632, 0.658374846, 0.665387273, 0.672443151, 0.679542482,
    0.686685324, 0.693871737, 0.701101899, 0.708375752, 0.715693474, 0.723055124, 0.730460763, 0.73791039,
    0.745404184, 0.752942204, 0.760524511, 0.768151164, 0.775822222, 0.783537805, 0.791297913, 0.799102724,
    0.806952238, 0.814846575, 0.822785735, 0.830769897, 0.838799, 0.846873224, 0.854992628, 0.863157213,
    0.871367097, 0.8796224, 0.887923121, 0.896269381, 0.904661179, 0.913098633, 0.921581864, 0.930110872,
    0.938685715, 0.947306514, 0.955973327, 0.964686275, 0.973445296, 0.982250571, 0.991102099, 1]

// Thresholds between the linear values of consecutive sRGB codes: a linear value above
// threshold `i` encodes to a code above `i`.
const SrgbThresholds: [255] f32 = [
    0.000151763496, 0.000455290487, 0.000758817478, 0.00106234453, 0.0013658714, 0.00166939851, 0.00197292538, 0.00227645226,
    0.00257997937, 0.00288350647, 0.00319090299, 0.0035115215, 0.00385061232, 0.00420807954, 0.00458419789, 0.00497923512,
    0.00539345387, 0.00582711212, 0.00628046179, 0.00675375015, 0.00724722119, 0.00776111241, 0.00829565898, 0.00885109231,
    0.00942763872, 0.0100255199, 0.0106449584, 0.0112861693, 0.011949366, 0.0126347598, 0.0133425575, 0.014072964,
    0.0148261786, 0.0156024043, 0.0164018348, 0.0172246657, 0.0180710871, 0.0189412907, 0.0198354609, 0.020753786,
    0.0216964483, 0.0226636268, 0.0236555003, 0.0246722456, 0.0257140398, 0.0267810561, 0.0278734658, 0.0289914384,
    0.0301351398, 0.0313047394, 0.0325004011, 0.0337222889, 0.0349705592, 0.0362453833, 0.0375469103, 0.0388753042,
    0.0402307175, 0.0416133031, 0.0430232212, 0.044460617, 0.045925647, 0.0474184565, 0.0489391983, 0.05048801,
    0.0520650521, 0.0536704622, 0.0553043857, 0.0569669604, 0.0586583316, 0.0603786446, 0.0621280335, 0.0639066398,
    0.0657145977, 0.0675520524, 0.0694191307, 0.071315974, 0.073242709, 0.0751994774, 0.0771864057, 0.0792036206,
    0.0812512636, 0.0833294541, 0.0854383335, 0.087578021, 0.0897486508, 0.0919503421, 0.0941832215, 0.0964474082,
    0.0987430364, 0.101070225, 0.103429109, 0.105819792, 0.108242407, 0.110697068, 0.113183901, 0.115703017,
    0.118254542, 0.120838597, 0.123455301, 0.126104742, 0.128787071, 0.13150239, 0.13425082, 0.137032479,
    0.139847457, 0.142695874, 0.145577878, 0.148493528, 0.151442975, 0.154426306, 0.157443643, 0.160495102,
    0.163580775, 0.166700795, 0.169855252, 0.173044264, 0.176267922, 0.179526329, 0.18281962, 0.186147884,
    0.18951124, 0.192909762, 0.196343571, 0.199812785, 0.203317493, 0.2068578, 0.210433811, 0.214045629,
    0.217693359, 0.221377075, 0.225096911, 0.228852957, 0.232645318, 0.236474067, 0.240339339, 0.244241223,
    0.248179793, 0.252155185, 0.256167471, 0.260216773, 0.264303148, 0.268426716, 0.272587538, 0.276785791,
    0.281021506, 0.285294771, 0.289605737, 0.293954432, 0.298341036, 0.302765548, 0.307228118, 0.311728835,
    0.316267729, 0.320845008, 0.325460672, 0.330114812, 0.334807575, 0.339539021, 0.344309241, 0.349118352,
    0.353966355, 0.358853459, 0.363779694, 0.368745148, 0.373749912, 0.378794074, 0.383877724, 0.389000952,
    0.394163847, 0.399366498, 0.404608995, 0.409891427, 0.415213823, 0.420576364, 0.425979078, 0.431422055,
    0.436905414, 0.442429185, 0.447993487, 0.45359841, 0.459244013, 0.464930415, 0.470657647, 0.476425827,
    0.482235074, 0.488085389, 0.493976921, 0.499909729, 0.505883932, 0.511899471, 0.517956614, 0.524055362,
    0.530195713, 0.536377907, 0.542601943, 0.548867941, 0.5551759, 0.561525941, 0.567918181, 0.574352622,
    0.580829442, 0.58734864, 0.593910336, 0.600514531, 0.607161462, 0.61385107, 0.620583475, 0.627358794,
    0.63417697, 0.641038299, 0.647942662, 0.654890239, 0.661881089, 0.668915212, 0.675992846, 0.683113933,
    0.69027853, 0.697486818, 0.704738855, 0.712034583, 0.719374299, 0.726757944, 0.734185576, 0.741657257,
    0.749173164, 0.756733358, 0.764337838, 0.771986723, 0.779680014, 0.787417889, 0.795200348, 0.803027511,
    0.810899377, 0.818816185, 0.826777816, 0.834784448, 0.842836142, 0.850932956, 0.85907495, 0.867262125,
    0.875494719, 0.883772731, 0.892096281, 0.90046525, 0.908879876, 0.917340279, 0.925846338, 0.934398293,
    0.942996144, 0.951639891, 0.960329771, 0.969065785, 0.977847934, 0.986676335, 0.99555105]

// Rounds a non-negative float below 2^32 to the nearest integer, ties to even.
func roundEven(value: f32)->u32
{
    var result = cast(u32, value)
    let rest   = value - cast(f32, result)
    if rest > 0.5 or (rest == 0.5 and (result & 1) != 0)
    {
        result += 1
    }

    return result
}

// Converts a float to an unsigned normalized integer of `maxValue`, clamping to the range.
func unorm(value: f32, maxValue: u32)->u32
{
    if not (value > 0)
    {
        return 0
    }

    if value >= 1
    {
        return maxValue
    }

    return roundEven(value * cast(f32, maxValue))
}

// Converts a float to an unsigned integer, clamping to the range.
func uint(value: f32)->u32
{
    if not (value > 0)
    {
        return 0
    }

    if value >= 4294967040.0
    {
        return Swag.U32.Max
    }

    return cast(u32, value)
}

// Returns the 8-bit sRGB code of a linear value, the nearest code in linear terms.
func srgbEncode(value: f32)->u32
{
    if not (value > 0)
    {
        return 0
    }

    if value >= 1
    {
        return 255
    }

    var low  = 0_u32
    var high = 255_u32
    while low < high
    {
        let middle = (low + high) / 2
        if value > SrgbThresholds[middle]
        {
            low = middle + 1
        }
        else
        {
            high = middle
        }
    }

    return low
}

// Returns the bits of a float.
#[Swag.Inline]
func bitsOf(value: f32)->u32
{
    var copy = value
    return deref cast(*u32, ref copy)
}

// Converts a positive float, infinity included, to an unsigned float of five bits of exponent and
// `mantissaBits` of mantissa, rounding to nearest even. A value too large becomes infinity, or the
// largest finite value when `saturate` is set.
func packSmallFloat(value: f32, mantissaBits: u32, saturate: bool)->u32
{
    let bits     = bitsOf(value)
    let exponent = cast(s32, (bits >> 23) & 0xFF)
    let mantissa = bits & 0x7FFFFF
    let infinity = 0x1F_u32 << mantissaBits
    let largest  = (30_u32 << mantissaBits) | ((1_u32 << mantissaBits) - 1)
    if exponent == 0xFF
    {
        return infinity
    }

    let small     = exponent - 127 + 15
    let baseShift = 23 - mantissaBits
    var result    = 0_u32
    var rest      = 0_u32
    var halfway   = 0_u32
    if small >= 31
    {
        return saturate ? largest : infinity
    }
    else if small <= 0
    {
        // A subnormal result: the mantissa with its implicit one, shifted into place.
        let shift = baseShift + 1 + cast(u32, -small)
        if shift > 24
        {
            return 0
        }

        let full = mantissa | 0x800000
        result  = full >> shift
        rest    = full & ((1_u32 << shift) - 1)
        halfway = 1_u32 << (shift - 1)
    }
    else
    {
        result  = (cast(u32, small) << mantissaBits) | (mantissa >> baseShift)
        rest    = mantissa & ((1_u32 << baseShift) - 1)
        halfway = 1_u32 << (baseShift - 1)
    }

    if rest > halfway or (rest == halfway and (result & 1) != 0)
    {
        result += 1
    }

    if result >= infinity
    {
        return saturate ? largest : infinity
    }

    return result
}

// Converts a float to an IEEE 754 half float, rounding to nearest even.
func floatToHalf(value: f32)->u16
{
    let sign = cast(u32, (bitsOf(value) >> 16) & 0x8000)
    if value != value
    {
        return cast(u16, sign | 0x7E00)
    }

    var magnitude = value
    if value < 0
    {
        magnitude = -value
    }

    return cast(u16, sign | packSmallFloat(magnitude, 10, false))
}

// Returns the bytes of one texel of `format` holding `value`, red first, as the device stores it.
//
// Block-compressed formats store nothing: they are never written texel by texel.
func encode(format: TextureFormat, value: [4] f32)->[16] u8
{
    var result: [16] u8
    switch format
    {
    case .Rgba8:
        for channel in 4
        {
            result[channel] = cast(u8, unorm(value[channel], 255))
        }

    case .Rgba8Srgb:
        for channel in 3
        {
            result[channel] = cast(u8, srgbEncode(value[channel]))
        }

        result[3] = cast(u8, unorm(value[3], 255))

    case .R8:
        result[0] = cast(u8, unorm(value[0], 255))

    case .Rgba16Float, .Rg16Float, .R16Float:
        let halves = cast([*] u16, result.buffer)
        let count  = format == .Rgba16Float ? 4 : (format == .Rg16Float ? 2 : 1)
        for channel in count
        {
            halves[channel] = floatToHalf(value[channel])
        }

    case .Rgba32Float, .Rg32Float, .R32Float, .Depth32Float:
        let floats = cast([*] f32, result.buffer)
        let count  = format == .Rgba32Float ? 4 : (format == .Rg32Float ? 2 : 1)
        for channel in count
        {
            floats[channel] = value[channel]
        }

    case .R32Uint, .Rg32Uint:
        let words = cast([*] u32, result.buffer)
        let count = format == .Rg32Uint ? 2 : 1
        for channel in count
        {
            words[channel] = uint(value[channel])
        }

    case .Rg11B10Float:
        let packed = packSmallFloat(positive(value[0]), 6, true) |
                     (packSmallFloat(positive(value[1]), 6, true) << 11) |
                     (packSmallFloat(positive(value[2]), 5, true) << 22)
        deref cast(*u32, result.buffer) = packed

    case .Rgb10A2:
        let packed = unorm(value[0], 1023) |
                     (unorm(value[1], 1023) << 10) |
                     (unorm(value[2], 1023) << 20) |
                     (unorm(value[3], 3) << 30)
        deref cast(*u32, result.buffer) = packed

    default:
        break
    }

    return result
}

// Returns `value` for a positive float, zero for zero, a negative value or NaN, which an unsigned float lacks.
func positive(value: f32)->f32 => value > 0 ? value : 0

// Returns the four channels of texel `texel` of `bytes`, as `readTexel` reads them, except that an
// sRGB color is decoded to linear light.
func decode(format: TextureFormat, bytes: [*] const u8, texel: u64)->[4] f32
{
    var result = readTexel(format, bytes, texel)
    if format == .Rgba8Srgb
    {
        for channel in 3
        {
            result[channel] = SrgbToLinear[bytes[texel * 4 + channel]]
        }
    }

    return result
}

// Fills `texels` texels of `bytes` with `value`.
func fill(format: TextureFormat, value: [4] f32, bytes: [*] u8, texels: u64)
{
    let size  = cast(u64, TextureFormat.bytesPerTexel(format))
    let texel = encode(format, value)
    for index in texels
    {
        Memory.copy(bytes + index * size, texel.buffer, size)
    }
}

// Reports whether mip levels of `format` are filtered: the other formats keep one texel of the
// level above, as integers and depths have no meaningful average.
func isFiltered(format: TextureFormat)->bool => not format.isInteger() and format != .Depth32Float and not format.isCompressed()

// Builds one image of a mip level from the image above it.
//
// `source` holds `sourceDepth` slices of `sourceWidth` by `sourceHeight` texels, `dest` holds
// `destDepth` slices of `destWidth` by `destHeight`, both first row first. A texel of the result
// is a trilinear blend of the eight texels around its center in the source, which is the average
// of a two by two block for sizes that halve. The weights and the sum run in a fixed order.
func downsample(format: TextureFormat, source: [..] const u8, sourceWidth, sourceHeight, sourceDepth: u32, dest: [..] u8, destWidth, destHeight, destDepth: u32)
{
    let size = cast(u64, TextureFormat.bytesPerTexel(format))
    if not isFiltered(format)
    {
        for z in destDepth
        {
            for y in destHeight
            {
                for x in destWidth
                {
                    let from = ((cast(u64, Math.min(z * 2, sourceDepth - 1)) * sourceHeight + Math.min(y * 2, sourceHeight - 1)) * sourceWidth + Math.min(x * 2, sourceWidth - 1)) * size
                    let dst  = ((cast(u64, z) * destHeight + y) * destWidth + x) * size
                    Memory.copy(dest.buffer + dst, source.buffer + from, size)
                }
            }
        }

        return
    }

    // The taps of an axis do not depend on the other two: they are found once.
    var columns: Array!{AxisTaps}
    columns.resize(destWidth)
    for x in destWidth
    {
        columns[x] = axisTaps(x, destWidth, sourceWidth)
    }

    // The unit value of each byte of a normalized texel, as `readTexel` divides it.
    var units: [256] f32
    for code in 256
    {
        units[code] = cast(f32, code) / 255
    }

    let bytes = format == .Rgba8 or format == .Rgba8Srgb
    for z in destDepth
    {
        let zt = axisTaps(z, destDepth, sourceDepth)
        for y in destHeight
        {
            let yt = axisTaps(y, destHeight, sourceHeight)
            for x in destWidth
            {
                let xt = columns[x]
                var sum: [4] f32
                for tz in 2
                {
                    for ty in 2
                    {
                        for tx in 2
                        {
                            let weight = (tx ? xt.weight : xt.rest) * (ty ? yt.weight : yt.rest) * (tz ? zt.weight : zt.rest)
                            if weight == 0
                            {
                                continue
                            }

                            let index = (cast(u64, tz ? zt.second : zt.first) * sourceHeight + (ty ? yt.second : yt.first)) * sourceWidth + (tx ? xt.second : xt.first)
                            var value: [4] f32
                            if bytes
                            {
                                let texel = source.buffer + index * 4
                                value = [units[texel[0]], units[texel[1]], units[texel[2]], units[texel[3]]]
                                if format == .Rgba8Srgb
                                {
                                    value[0] = SrgbToLinear[texel[0]]
                                    value[1] = SrgbToLinear[texel[1]]
                                    value[2] = SrgbToLinear[texel[2]]
                                }
                            }
                            else
                            {
                                value = decode(format, source.buffer, index)
                            }

                            for channel in 4
                            {
                                let product: f32 = value[channel] * weight
                                sum[channel] += product
                            }
                        }
                    }
                }

                let at = ((cast(u64, z) * destHeight + y) * destWidth + x) * size
                if format == .Rgba8
                {
                    dest.buffer[at]     = cast(u8, unorm(sum[0], 255))
                    dest.buffer[at + 1] = cast(u8, unorm(sum[1], 255))
                    dest.buffer[at + 2] = cast(u8, unorm(sum[2], 255))
                    dest.buffer[at + 3] = cast(u8, unorm(sum[3], 255))
                }
                else if format == .Rgba8Srgb
                {
                    dest.buffer[at]     = cast(u8, srgbEncode(sum[0]))
                    dest.buffer[at + 1] = cast(u8, srgbEncode(sum[1]))
                    dest.buffer[at + 2] = cast(u8, srgbEncode(sum[2]))
                    dest.buffer[at + 3] = cast(u8, unorm(sum[3], 255))
                }
                else
                {
                    let texel = encode(format, sum)
                    Memory.copy(dest.buffer + at, texel.buffer, size)
                }
            }
        }
    }
}

// The two source texels and the weights of the second and of the first that blend into one texel
// of an axis that shrinks.
struct AxisTaps
{
    first:  u32
    second: u32
    weight: f32     // Weight of the second texel.
    rest:   f32     // One minus that weight, the weight of the first.
}

// Returns the taps of texel `index` of an axis that shrinks from `sourceSize` to `destSize` texels.
func axisTaps(index, destSize, sourceSize: u32)->AxisTaps
{
    let (first, second, weight) = taps(index, destSize, sourceSize)
    return {first, second, weight, 1 - weight}
}

// Returns the two source texels and the weight of the second that blend into texel `index` of an
// axis that shrinks from `sourceSize` to `destSize` texels.
func taps(index, destSize, sourceSize: u32)->(u32, u32, f32)
{
    var position = (cast(f32, index) + 0.5) * cast(f32, sourceSize) / cast(f32, destSize) - 0.5
    if position < 0
    {
        position = 0
    }

    let first  = cast(u32, position)
    let weight = position - cast(f32, first)
    return (Math.min(first, sourceSize - 1), Math.min(first + 1, sourceSize - 1), weight)
}
