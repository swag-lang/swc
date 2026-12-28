#global internal
#global namespace Viewers.Binary

using Core

private const DicomMarkerAt          = 128_u64
private const DicomMetaStart         = 144_u64
private const DicomMetaLimit         = 64 * 1024_u64
private const DicomDataLimit         = 256 * 1024_u64
private const DicomFieldLimit        = 256_u64
private const ExplicitVrLittleEndian = "1.2.840.10008.1.2.1"
private const DeflatedExplicitVr     = "1.2.840.10008.1.2.1.99"

// The Part 10 marker is immediately followed by the explicit VR File Meta Information Group Length.
func isDicomPart10(bytes: [..] const u8)->bool
{
    const Header: [12] u8 = ['D'_u8, 'I'_u8, 'C'_u8, 'M'_u8, 2, 0, 0, 0, 'U'_u8, 'L'_u8, 4, 0]
    return bytes.count >= DicomMetaStart and Utf8.startsWith(bytes[DicomMarkerAt to], Header)
}

struct DicomElement
{
    group:  u16
    number: u16
    vr:     string = ""
    value:  u64
    length: u64
}

// Reads only the explicit VR element header. The caller bounds reads of the declared value.
private func readDicomElement(image: *BinaryImage, offset, limit: u64)->DicomElement
{
    if offset > limit or limit - offset < 8 or not image.has(offset, 8)
    {
        return {}
    }

    let vr     = cast(string, image.bytes[offset + 4 until offset + 6])
    var length: u64
    var header = 8_u64
    switch vr
    {
    case "OB", "OD", "OF", "OL", "OV", "OW", "SQ", "SV", "UC", "UN", "UR", "UT", "UV":
        header = 12
        if limit - offset < header or not image.has(offset, header) or image.u16At(offset + 6) != 0
        {
            return {}
        }

        length = image.u32At(offset + 8)

    case "AE", "AS", "AT", "CS", "DA", "DS", "DT", "FD", "FL", "IS",
         "LO", "LT", "PN", "SH", "SL", "SS", "ST", "TM", "UI", "UL", "US":
        length = image.u16At(offset + 6)

    default:
        return {}
    }

    return {image.u16At(offset), image.u16At(offset + 2), vr, offset + header, length}
}

private func reportDicomMeta(image: *BinaryImage, report: *Report, end: u64)->String
{
    let local = texts()
    report.beginGroup(local.dicom_FileMeta, offset: DicomMarkerAt, length: end - DicomMarkerAt, open: true)
    defer report.endGroup()
    report.field(DicomMarkerAt, 4, "DICOM", "DICM")
    report.sizeField(DicomMetaStart - 4, 4, "FileMetaInformationGroupLength", end - DicomMetaStart)

    var syntax: String
    var offset = DicomMetaStart
    for _ in DicomFieldLimit where offset < end
    {
        let field = readDicomElement(image, offset, end)
        if not field.value or
           field.group != 2 or
           field.length > end - field.value or
           (field.length & 1) != 0
        {
            report.note(local.dicom_InvalidMeta)
            return {}
        }

        if field.vr == "UI" and field.length <= 64
        {
            switch field.number
            {
            case 2:
                report.field(field.value, field.length, "MediaStorageSOPClassUID", image.fixedTextAt(field.value, field.length), field.vr)

            case 3:
                report.field(field.value, field.length, "MediaStorageSOPInstanceUID", image.fixedTextAt(field.value, field.length), field.vr)

            case 0x10:
                if not syntax.isEmpty()
                {
                    report.note(local.dicom_InvalidMeta)
                    return {}
                }

                syntax = image.fixedTextAt(field.value, field.length)
                let detail = syntax == ExplicitVrLittleEndian ? "Explicit VR Little Endian" :
                             syntax == DeflatedExplicitVr ? "Deflated Explicit VR Little Endian" : "UI"
                report.field(field.value, field.length, "TransferSyntaxUID", syntax, detail)
            }
        }

        offset = field.value + field.length
    }

    if offset < end
    {
        report.note(local.dicom_InspectionLimit)
        return {}
    }

    if syntax.isEmpty()
    {
        report.note(local.dicom_MissingSyntax)
    }

    return syntax
}

private func reportDicomImageFields(image: *BinaryImage, report: *Report, previews: *Array!{Preview}, start: u64)
{
    let local = texts()
    let limit = Math.min(Math.min(image.bytes.count, image.fileSize), start + DicomDataLimit)
    report.beginGroup(local.dicom_ImageProperties, offset: start, length: image.fileSize - start, open: true)
    defer report.endGroup()

    var offset = start
    var previousTag: u32
    var pixels:      DicomPixels
    for _ in DicomFieldLimit where offset < limit
    {
        let field = readDicomElement(image, offset, limit)
        if not field.value
        {
            report.note(local.dicom_InspectionStopped)
            return
        }

        if field.length == Swag.U32.Max
        {
            report.note(local.dicom_UndefinedLength)
            return
        }

        if field.length > image.fileSize - field.value
        {
            image.truncated = true
            return
        }

        let tag = (cast(u32, field.group) << 16) | field.number
        pixels.supported = pixels.supported and tag > previousTag
        previousTag      = tag

        if field.group == 0x7FE0 and field.number == 0x10
        {
            if (field.vr != "OB" and field.vr != "OW") or (field.length & 1) != 0
            {
                report.note(local.dicom_InspectionStopped)
                return
            }

            report.field(field.value, field.length, "PixelData", Format.toString("% B", field.length), local.dicom_PixelPayload)
            var preview = catch pixels.render(image, ref field) orelse Pixel.Image{}
            if preview.isValid()
            {
                previews.add(Preview{#move preview, local.dicom_FramePreview})
            }
            else if not Swag.isCancelled()
            {
                report.note(local.dicom_OmittedPreview)
            }

            return
        }

        if (field.length & 1) != 0 or field.length > limit - field.value
        {
            report.note(local.dicom_InspectionStopped)
            return
        }

        var value: String
        if field.group == 0x28
        {
            if field.vr == "US" and field.length == 2
            {
                var label = ""
                switch field.number
                {
                case 0x0002: label = "SamplesPerPixel"
                case 0x0010: label = "Rows"
                case 0x0011: label = "Columns"
                case 0x0100: label = "BitsAllocated"
                case 0x0101: label = "BitsStored"
                case 0x0102: label = "HighBit"
                case 0x0103: label = "PixelRepresentation"
                }

                if label.count
                {
                    report.numField(field.value, field.length, label, image.u16At(field.value), field.vr)
                }
            }
            else if field.length <= 64
            {
                var label = ""
                switch
                {
                case field.number == 0x0004 and field.vr == "CS": label = "PhotometricInterpretation"
                case field.number == 0x0008 and field.vr == "IS": label = "NumberOfFrames"
                case field.number == 0x1050 and field.vr == "DS": label = "WindowCenter"
                case field.number == 0x1051 and field.vr == "DS": label = "WindowWidth"
                case field.number == 0x1052 and field.vr == "DS": label = "RescaleIntercept"
                case field.number == 0x1053 and field.vr == "DS": label = "RescaleSlope"
                case field.number == 0x1056 and field.vr == "CS": label = "VOILUTFunction"
                }

                if label.count
                {
                    value = image.fixedTextAt(field.value, field.length)
                    report.field(field.value, field.length, label, value, field.vr)
                }
            }
        }

        pixels.observe(image, ref field, value)
        offset = field.value + field.length
    }

    if offset < image.fileSize
    {
        report.note(local.dicom_InspectionLimit)
    }
}

// Inspects explicit little-endian metadata and previews a supported native monochrome frame.
func reportDicom(image: *BinaryImage, report: *Report, previews: *Array!{Preview})
    where ends previews
    where ends report.rows
{
    let local = texts()
    image.bigEndian   = false
    report.formatName = "DICOM Part 10"
    report.summary    = local.dicom_ImageProperties
    let length = cast(u64, image.u32At(DicomMetaStart - 4))
    if length > DicomMetaLimit
    {
        report.note(local.dicom_InspectionLimit)
        return
    }

    if not image.has(DicomMetaStart, length) or DicomMetaStart + length > image.fileSize
    {
        image.truncated = true
        return
    }

    let start  = DicomMetaStart + length
    let syntax = reportDicomMeta(image, report, start)
    if syntax == ExplicitVrLittleEndian
    {
        reportDicomImageFields(image, report, previews, start)
    }
    else if not syntax.isEmpty()
    {
        report.note(local.dicom_DataSetOutsideScope)
    }
}
