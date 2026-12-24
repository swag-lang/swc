#global internal
#global namespace Viewers.Binary

using Core, Pixel

private const DicomPreviewSide = 320_u64

struct DicomPixels
{
    rows, columns, samples, allocated, stored: u16
    highBit:        u16  = Swag.U16.Max
    representation: u16  = Swag.U16.Max
    photometric:    String
    windowCenter, windowWidth, rescaleSlope, rescaleIntercept: String
    firstFrameOnly: bool = true
    supported:      bool = true
}

private func dicomDecimal(value: string)->f64 fail
{
    let end    = Math.min(Utf8.indexOf(value, '\\'), value.count)
    let first  = Latin1.trim(value[until end])
    let number = try StrConv.parseF64Invariant(first)
    if number.eat != first.count or number.ovf or not (number.value >= -1e12 and number.value <= 1e12)
    {
        fail Errors.InvalidFormatError{}
    }

    return number.value
}

private func isDicomSingleFrame(value: string)->bool
{
    let frames = Latin1.trim(value)
    return frames == "1" or frames == "+1"
}

impl DicomPixels
{
    mtd observe(image: *BinaryImage, field: *const DicomElement, value: string = "")
    {
        if field.group == 0x2050 or field.group == 0x5200
        {
            .supported = false
        }

        if field.group != 0x28
        {
            return
        }

        let number = field.vr == "US" and field.length == 2 ? image.u16At(field.value) : 0_u16
        switch field.number
        {
        case 0x0002:         .samples = number
        case 0x0004:         .photometric = field.vr == "CS" ? value : ""
        case 0x0008:         .firstFrameOnly = field.vr == "IS" and isDicomSingleFrame(value)
        case 0x0010:         .rows = number
        case 0x0011:         .columns = number
        case 0x0100:         .allocated = number
        case 0x0101:         .stored = number
        case 0x0102:         .highBit = field.vr == "US" and field.length == 2 ? number : Swag.U16.Max
        case 0x0103:         .representation = field.vr == "US" and field.length == 2 ? number : Swag.U16.Max
        case 0x1050:         .windowCenter = value
        case 0x1051:         .windowWidth = value
        case 0x1052:         .rescaleIntercept = value
        case 0x1053:         .rescaleSlope = value
        case 0x1056:         .supported = .supported and field.vr == "CS" and value == "LINEAR"
        case 0x3000, 0x3010: .supported = false
        }

        if field.number >= 0x1050 and field.number <= 0x1053 and (field.vr != "DS" or not value.count)
        {
            .supported = false
        }
    }

    mtd render(image: *BinaryImage, field: *const DicomElement)->Image fail
    {
        if not .supported or
           not .firstFrameOnly or
           .samples != 1 or
           not .rows or
           not .columns or
           (.photometric != "MONOCHROME1" and .photometric != "MONOCHROME2") or
           (.allocated != 8 and .allocated != 16) or
           not .stored or
           .stored > .allocated or
           .highBit != .stored - 1 or
           .representation > 1 or
           (.allocated == 16 and field.vr != "OW")
        {
            return {}
        }

        let sourceWidth  = cast(u64, .columns)
        let sourceHeight = cast(u64, .rows)
        let sampleBytes  = cast(u64, .allocated / 8)
        let dataBytes    = sourceWidth * sourceHeight * sampleBytes
        if field.length != dataBytes + (dataBytes & 1) or not image.has(field.value, field.length)
        {
            return {}
        }

        let range     = 1_u32 << .stored
        let signed    = .representation == 1
        let origin    = signed ? -cast(s32, range / 2) : 0
        let inverted  = .photometric == "MONOCHROME1"
        let hasWindow = not .windowCenter.isEmpty() or not .windowWidth.isEmpty()
        var slope     = 1.0_f64
        var intercept = 0.0_f64
        if not .rescaleSlope.isEmpty() or not .rescaleIntercept.isEmpty()
        {
            slope     = try dicomDecimal(.rescaleSlope)
            intercept = try dicomDecimal(.rescaleIntercept)
            if slope == 0
            {
                return {}
            }
        }

        let first = cast(f64, origin) * slope + intercept
        let last  = cast(f64, origin + cast(s32, range - 1)) * slope + intercept
        var lower = Math.min(first, last)
        var upper = Math.max(first, last)
        if hasWindow
        {
            let center = try dicomDecimal(.windowCenter)
            let width  = try dicomDecimal(.windowWidth)
            if width < 1
            {
                return {}
            }

            lower = center - 0.5 - (width - 1) / 2
            upper = center - 0.5 + (width - 1) / 2
        }

        let side   = Math.max(DicomPreviewSide, Math.max(sourceWidth, sourceHeight))
        let width  = Math.max(1, (sourceWidth * DicomPreviewSide + side / 2) / side)
        let height = Math.max(1, (sourceHeight * DicomPreviewSide + side / 2) / side)
        var result = Image.create(cast(s32, width), cast(s32, height), .Gray8)
        for row in height
        {
            if Swag.isCancelled()
            {
                return {}
            }

            let sourceRow = ((2 * (height - 1 - row) + 1) * sourceHeight) / (2 * height)
            for x in width
            {
                let column = ((2 * x + 1) * sourceWidth) / (2 * width)
                let offset = field.value + (sourceRow * sourceWidth + column) * sampleBytes
                let bits   = sampleBytes == 1 ? cast(u32, image.bytes[offset]) : cast(u32, image.u16At(offset))
                var sample = cast(s32, bits & (range - 1))
                if signed and sample >= cast(s32, range / 2)
                {
                    sample -= cast(s32, range)
                }

                let value = cast(f64, sample) * slope + intercept
                var gray  = 0_u8
                if value > upper
                {
                    gray = 255
                }
                else if value > lower
                {
                    gray = cast(u8, Math.round(255 * (value - lower) / (upper - lower)))
                }

                result.pixels[row * width + x] = inverted ? 255_u8 - gray : gray
            }
        }

        return result
    }
}
