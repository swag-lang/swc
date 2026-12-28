#global internal
#global namespace Viewers.Binary

using Core, Pixel

private const DxfSourceLimit     = 1024 * 1024_u64
private const DxfLineLimit       = 1024_u64
private const DxfGroupLimit      = 16_384_u64
private const DxfLayerLimit      = 64_u64
private const DxfEntityLimit     = 512_u64
private const DxfShapeLimit      = 128_u64
private const DxfSideLimit       = 320.0_f64
private const DxfCoordinateLimit = 1_000_000_000.0_f64

private struct DxfGroup
{
    code:   u16
    value:  string
    offset: u64
    end:    u64
}

private struct DxfScanner
{
    source:  string
    offset:  u64
    clipped: bool
}

private impl DxfScanner
{
    mtd line()->string fail
    {
        if .offset == .source.count
        {
            fail Errors.InvalidFormatError{}
        }

        let end        = Math.min(.source.count, .offset + DxfLineLimit + 2)
        let tail       = .source[.offset until end]
        let newline    = Utf8.indexOf(tail, '\n'_rune)
        let terminated = newline < tail.count
        if not terminated and end < .source.count
        {
            fail Errors.OverflowError{}
        }

        if not terminated and .clipped
        {
            fail Errors.InvalidFormatError{}
        }

        let raw  = tail[until Math.min(newline, tail.count)]
        let text = Utf8.endsWith(raw, "\r") ? raw[until raw.count - 1] : raw
        if text.count > DxfLineLimit
        {
            fail Errors.OverflowError{}
        }

        for byte in text where (byte < 32 and byte != '\t') or byte > 126
        {
            fail Errors.InvalidFormatError{}
        }

        .offset += raw.count + (terminated ? 1 : 0)
        return Latin1.trim(text)
    }

    mtd group()->DxfGroup fail
    {
        let offset = .offset
        let text   = try .line()
        if not text.count or text.count > 4
        {
            fail Errors.InvalidFormatError{}
        }

        for byte in text where not Latin1.isDigit(byte)
        {
            fail Errors.InvalidFormatError{}
        }

        let code  = try StrConv.toU16(text)
        let value = try .line()
        return {code, value, offset, .offset}
    }
}

private struct DxfRecord
{
    groups: [..] const DxfGroup
}

private func isDxfName(value: string, expected: string)->bool =>
    Utf8.compare(value, expected, .Latin1NoCase) == 0

private impl DxfRecord
{
    mtd const find(code: u16)->maybe *const DxfGroup
    {
        for ref group in .groups where group.code == code
        {
            return group
        }

        return null
    }

    mtd const value(code: u16)->string
    {
        return .find(code)?.value orelse ""
    }

    mtd const number(code: u16, otherwise: f64 = Swag.F64.Max)->f64 fail
    {
        let group = .find(code)
        if not group
        {
            if otherwise != Swag.F64.Max
            {
                return otherwise
            }

            fail Errors.InvalidFormatError{}
        }

        let parsed = try StrConv.parseF64Invariant(group.value)
        if not parsed.eat or
           parsed.eat != group.value.count or
           parsed.ovf or
           not Math.isFinite(parsed.value) or
           Math.abs(parsed.value) > DxfCoordinateLimit
        {
            fail Errors.InvalidFormatError{}
        }

        return parsed.value
    }

    mtd const integer(code: u16, otherwise: s32)->s32 fail
    {
        if let group = .find(code)
        {
            return try StrConv.toS32(group.value)
        }

        return otherwise
    }

    mtd const variable(name: string)->DxfRecord
    {
        for ref group, at in .groups where group.code == 9 and group.value == name
        {
            var end = at + 1
            while end < .groups.count and .groups[end].code != 9
            {
                end += 1
            }

            return DxfRecord{.groups[at until end]}
        }

        return DxfRecord{.groups[until 0]}
    }

    mtd const length()->u64 => .groups[.groups.count - 1].end - .groups[0].offset
}

private struct DxfDrawing
{
    header:        DxfRecord
    layers:        Array!{DxfRecord}
    entities:      Array!{DxfRecord}
    complete:      bool
    limited:       bool
    otherSections: bool
}

// Group zero closes the previous record. Keep only closed records from a truncated prefix.
private func dxfDrawing(groups: [..] const DxfGroup)->DxfDrawing
{
    var result:  #returntype = {header: DxfRecord{groups[until 0]}}
    var section: string      = ""
    var table:   string      = ""
    var at = 0_u64
    while at < groups.count and not Swag.isCancelled()
    {
        if groups[at].code != 0
        {
            break
        }

        let kind = groups[at].value
        if kind == "EOF"
        {
            result.complete = not section.count and at + 1 == groups.count
            break
        }

        var end = at + 1
        while end < groups.count and groups[end].code != 0
        {
            end += 1
        }

        if end == groups.count
        {
            break
        }

        let record = DxfRecord{groups[at until end]}
        at = end
        switch kind
        {
        case "SECTION":
            if section.count or record.groups.count < 2 or record.groups[1].code != 2
            {
                return result
            }

            section = record.groups[1].value
            if section == "HEADER"
            {
                result.header = record
            }
            else if section != "TABLES" and section != "ENTITIES"
            {
                result.otherSections = true
            }

        case "ENDSEC":
            if not section.count or table.count
            {
                return result
            }

            section = ""

        default:
            if section == "ENTITIES"
            {
                if result.entities.count == DxfEntityLimit
                {
                    result.limited = true
                }
                else
                {
                    result.entities.add(record)
                }
            }
            else if section == "TABLES"
            {
                switch kind
                {
                case "TABLE":
                    if table.count or
                       record.groups.count < 2 or
                       record.groups[1].code != 2 or
                       not record.groups[1].value.count
                    {
                        return result
                    }

                    table = record.value(2)

                case "ENDTAB":
                    if not table.count
                    {
                        return result
                    }

                    table = ""

                case "LAYER":
                    if table == "LAYER"
                    {
                        if result.layers.count == DxfLayerLimit
                        {
                            result.limited = true
                        }
                        else
                        {
                            result.layers.add(record)
                        }
                    }
                }
            }
        }
    }

    return result
}

private struct DxfPoint
{
    x: f64
    y: f64
}

private struct DxfShape
{
    points: Array!{DxfPoint}
    fill:   bool
    color:  Color
}

// The first nine ACI entries suffice for an R12 subset. ACI 7 is black on a white sheet.
private const DxfAci = [0xFFFF0000_u32, 0xFFFFFF00, 0xFF00FF00, 0xFF00FFFF, 0xFF0000FF, 0xFFFF00FF, 0xFF000000, 0xFF808080, 0xFFC0C0C0]

private func dxfColor(entity: DxfRecord, layers: [..] const DxfRecord)->Color fail
{
    let name       = entity.value(8).count ? entity.value(8) : "0"
    let linetype   = entity.value(6)
    var layerColor = 7_s32
    var foundLayer = name == "0"
    for ref layer in layers where Utf8.compare(layer.value(2), name, .Latin1NoCase) == 0
    {
        foundLayer = true
        layerColor = try layer.integer(62, 7)
        let inherited = layer.value(6)
        if (not linetype.count or isDxfName(linetype, "BYLAYER")) and
           inherited.count and
           not isDxfName(inherited, "CONTINUOUS")
        {
            fail Errors.UnsupportedFormatError{}
        }

        if layerColor < 0 or (try layer.integer(70, 0)) & 1
        {
            fail Errors.UnsupportedFormatError{}
        }

        break
    }

    var color = try entity.integer(62, 256)
    if color == 256
    {
        color = layerColor
    }

    if not foundLayer or color < 1 or color > cast(s32, DxfAci.count)
    {
        fail Errors.UnsupportedFormatError{}
    }

    return Color.fromArgb(DxfAci[cast(u64, color - 1)])
}

private func dxfPoint(record: DxfRecord, index: u16)->DxfPoint fail
{
    return {try record.number(10 + index), try record.number(20 + index)}
}

private func dxfShape(record: DxfRecord, layers: [..] const DxfRecord)->DxfShape fail
{
    // Only planar model-space geometry with the default extrusion can be displayed.
    if (try record.integer(67, 0)) or (try record.integer(60, 0))
    {
        fail Errors.UnsupportedFormatError{}
    }

    for code in [30_u16, 31, 32, 33, 38, 39, 210, 220] where (try record.number(code, 0)) != 0
    {
        fail Errors.UnsupportedFormatError{}
    }

    if (try record.number(230, 1)) != 1
    {
        fail Errors.UnsupportedFormatError{}
    }

    // Authored linetypes outside this preview's solid stroke are left in the report.
    let line = record.value(6)
    if line.count and not isDxfName(line, "BYLAYER") and not isDxfName(line, "CONTINUOUS")
    {
        fail Errors.UnsupportedFormatError{}
    }

    var result: #returntype = {color: try dxfColor(record, layers)}
    let kind = record.groups[0].value
    switch kind
    {
    case "LINE":
        result.points.add(try dxfPoint(record, 0))
        result.points.add(try dxfPoint(record, 1))

    case "SOLID":
        result.fill = true

        // The DXF stores the last two vertices in the reverse order of the drawn contour.
        for index in [0_u16, 1, 3, 2]
        {
            result.points.add(try dxfPoint(record, index))
        }

    case "ARC", "CIRCLE":
        let center        = try dxfPoint(record, 0)
        let radius        = try record.number(40)
        let authoredStart = kind == "ARC" ? try record.number(50) : 0.0
        let authoredEnd   = kind == "ARC" ? try record.number(51) : 360.0
        var start         = authoredStart - Math.floor(authoredStart / 360) * 360
        var end           = authoredEnd - Math.floor(authoredEnd / 360) * 360
        if end == 0 and authoredEnd > 0
        {
            end = 360
        }

        if radius <= 0 or start < 0 or start >= 360 or end < 0 or end > 360 or start == end
        {
            fail Errors.InvalidFormatError{}
        }

        let sweep = end > start ? end - start : 360 + end - start
        let steps = cast(u64, Math.max(1.0, Math.ceil(sweep / 5)))
        for n in steps + 1
        {
            let degrees = start + sweep * cast(f64, n) / cast(f64, steps)
            let radians = degrees * Math.ConstF64.Pi / 180
            result.points.add({center.x + radius * Math.cos(radians), center.y + radius * Math.sin(radians)})
        }

    default:
        fail Errors.UnsupportedFormatError{}
    }

    return result
}

private func dxfPreview(shapes: [..] const DxfShape)->Image fail
{
    var minimum = DxfPoint{Swag.F64.Max, Swag.F64.Max}
    var maximum = DxfPoint{-Swag.F64.Max, -Swag.F64.Max}
    for ref shape in shapes
    {
        for ref point in shape.points
        {
            minimum.x = Math.min(minimum.x, point.x)
            minimum.y = Math.min(minimum.y, point.y)
            maximum.x = Math.max(maximum.x, point.x)
            maximum.y = Math.max(maximum.y, point.y)
        }
    }

    let width  = maximum.x - minimum.x
    let height = maximum.y - minimum.y
    let side   = Math.max(width, height)
    if side <= 0
    {
        return {}
    }

    const margin = 8.0_f64
    let span   = DxfSideLimit - margin * 2
    var canvas = try ImageCanvas.create(cast(s32, Math.round(width / side * span + margin * 2)),
                                        cast(s32, Math.round(height / side * span + margin * 2)))
    canvas.clear(Color.fromArgb(Argb.White))
    for ref shape in shapes
    {
        if Swag.isCancelled()
        {
            return {}
        }

        var contours: LinePathList
        let contour = contours.newPath()
        for ref point, index in shape.points
        {
            let x = cast(f32, margin + (point.x - minimum.x) / side * span)
            let y = cast(f32, margin + (maximum.y - point.y) / side * span)
            if not index
            {
                contour.start(x, y)
            }
            else
            {
                contour.lineTo(x, y)
            }
        }

        if shape.fill
        {
            contour.close()
            canvas.painter.fillPath(ref contours, shape.color, .EvenOdd)
        }
        else
        {
            canvas.painter.drawPath(ref contours, shape.color, 1.5)
        }
    }

    return try canvas.toImage()
}

private func reportDxfBounds(header: DxfRecord, report: *Report)
{
    let lower = header.variable("$EXTMIN")
    let upper = header.variable("$EXTMAX")
    if not lower.groups.count or not upper.groups.count
    {
        return
    }

    let local = texts()
    var minimum, maximum: DxfPoint
    var error: Swag.Error
    catch
    {
        minimum = try dxfPoint(lower, 0)
        maximum = try dxfPoint(upper, 0)
    } into error
    if error.value() != null or minimum.x > maximum.x or minimum.y > maximum.y
    {
        report.note(local.dxf_InvalidExtents)
        return
    }

    report.beginGroup(local.dxf_SavedExtents,
                      Format.toString("%{f2} × %{f2}", maximum.x - minimum.x, maximum.y - minimum.y),
                      open: true)
    report.field(lower.groups[0].offset, lower.length(), "$EXTMIN", Format.toString("%{f2}, %{f2}", minimum.x, minimum.y))
    report.field(upper.groups[0].offset, upper.length(), "$EXTMAX", Format.toString("%{f2}, %{f2}", maximum.x, maximum.y))
    report.endGroup()
}

// Reports the local ASCII group records and draws a thumbnail of a bounded R12 subset.
func reportDxf(fileName: string, image: *const BinaryImage, report: *Report, previews: *Array!{Preview})->bool
    where ends previews
    where ends report.rows
{
    if Path.lowercaseExtension(fileName) != ".dxf" or Swag.isCancelled()
    {
        return false
    }

    let end     = Math.min(image.bytes.count, DxfSourceLimit)
    var scanner = DxfScanner{cast(string, image.bytes[until end]), clipped: end < image.fileSize}
    var groups: Array!{DxfGroup}
    var limited = scanner.clipped
    var invalid = false
    for _ in DxfGroupLimit where scanner.offset < end and not Swag.isCancelled()
    {
        let group = catch scanner.group() as error
        {
            limited = limited or error is Errors.OverflowError
            invalid = not limited
            break
        }

        if group.code != 999
        {
            groups.add(group)
        }
    }

    if Swag.isCancelled()
    {
        return false
    }

    limited = limited or (scanner.offset < end and not invalid)

    // The extension alone does not identify a drawing.
    if groups.count < 2 or
       groups[0].code != 0 or
       groups[0].value != "SECTION" or
       groups[1].code != 2 or
       not groups[1].value.count
    {
        return false
    }

    let local    = texts()
    let drawing  = dxfDrawing(groups.toSlice())
    let version  = drawing.header.variable("$ACADVER").find(1)
    let r12      = (version?.value orelse "") == "AC1009"
    let complete = drawing.complete and not invalid and scanner.offset == end and not scanner.clipped
    report.formatName = "DXF"
    report.summary    = version?.value orelse "DXF"
    if version
    {
        report.field(version.offset, version.end - version.offset, local.dxf_Version, version.value)
    }

    reportDxfBounds(drawing.header, report)
    if drawing.otherSections
    {
        report.note(local.dxf_SectionsOmitted)
    }

    report.beginGroup(local.dxf_Layers, Format.toString("%", drawing.layers.count), open: true)
    for ref layer in drawing.layers
    {
        let name   = layer.value(2)
        let detail = Format.toString("ACI % · %", layer.value(62), layer.value(6))
        report.field(layer.groups[0].offset, layer.length(), local.dxf_Layer, name, detail)
    }

    report.endGroup()
    var shapes: Array!{DxfShape}
    var previewLimited = false
    report.beginGroup(local.dxf_Entities, Format.toString("%", drawing.entities.count), open: true)
    for ref entity in drawing.entities
    {
        if Swag.isCancelled()
        {
            report.endGroup()
            return true
        }

        let type = entity.groups[0].value
        report.beginGroup(type, entity.value(8), offset: entity.groups[0].offset, length: entity.length(), open: true)
        defer report.endGroup()
        if type == "TEXT"
        {
            if let text = entity.find(1)
            {
                report.field(text.offset, text.end - text.offset, local.dxf_Text, text.value)
            }
        }

        if not r12 or not complete
        {
            continue
        }

        if shapes.count == DxfShapeLimit
        {
            previewLimited = true
            continue
        }

        var shape = catch dxfShape(deref entity, drawing.layers.toSlice()) as error
        {
            report.note(error is Errors.UnsupportedFormatError ? local.dxf_EntityOmitted : local.dxf_InvalidEntity)
            continue
        }

        shapes.add(#move shape)
    }

    report.endGroup()
    if not complete
    {
        report.note(local.dxf_Incomplete)
    }

    if not r12
    {
        report.note(local.dxf_UnsupportedVersion)
    }

    if limited or drawing.limited or previewLimited
    {
        report.note(local.dxf_InspectionLimit)
    }

    if not shapes.isEmpty()
    {
        var raster = catch dxfPreview(shapes.toSlice()) orelse Image{}
        if raster.isValid()
        {
            previews.add(Preview{#move raster, local.dxf_Preview})
        }
        else if not Swag.isCancelled()
        {
            report.note(local.dxf_PreviewUnavailable)
        }
    }

    return true
}
