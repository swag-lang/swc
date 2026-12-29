#global namespace Stl

using Core, Core.Math

// Statements read between two checks for cancellation.
private const CancellationStatements = 65536_u64

// Reads the statements of a text STL.
//
// Lines the format does not define, such as comments and the color extensions of some exporters,
// are skipped. Words of the format out of their place fail.
private struct TextParser
{
    reader:     Reader
    builder:    Builder
    corners:    Array!{Vector3}     // Vertices of the current facet.
    cutter:     PolygonCutter
    statements: u64     // Statements read, to pace the checks for cancellation.
    facets:     u64     // Facets of the current solid.
}

private impl TextParser
{
    mtd readSolids() fail
    {
        while .reader.token.count
        {
            try .countStatement()
            switch .reader.keyword()
            {
            case .Solid:
                .facets = 0

                // The previous solid ends here when its `endsolid` is missing.
                try .builder.endSolid()
                .builder.name = solidName(.reader.takeName())
                .reader.advance()

            case .EndSolid:
                try .builder.endSolid()
                discard .reader.takeName()
                .reader.advance()

            case .Facet:
                try .readFacet()

            case .None:
                .skipUnknownLine()

            default:
                fail invalidError("STL line % has \"%\" outside a facet", .reader.line, .reader.token)
            }
        }
    }

    // Skips a line the format does not define. The colors some exporters write this way are not
    // read, so the scene says so.
    mtd skipUnknownLine()
    {
        if Latin1.compare(.reader.token, "color", ignoreCase: true) == 0 or
           Latin1.compare(.reader.token, "colour", ignoreCase: true) == 0
        {
            .builder.scene.noteIgnored("STL color statements of a text file")
        }

        .reader.skipLine()
        .reader.advance()
    }

    // Reads one facet, from the current `facet` to its `endfacet`.
    mtd readFacet() fail
    {
        .reader.advance()
        let normal = .readNormal()
        .corners.clear()
        while .reader.token.count
        {
            switch .reader.keyword()
            {
            case .Vertex:
                try .countStatement()
                .corners.add(try .readVertex())

            case .Outer:
                if not .corners.isEmpty()
                {
                    fail invalidError("STL line % starts a second loop in a facet", .reader.line)
                }

                .reader.advance()

            case .Loop, .EndLoop:
                .reader.advance()

            case .EndFacet:
                if .corners.count < 3
                {
                    fail invalidError("STL line % ends a facet that has fewer than three vertices", .reader.line)
                }

                try .addPolygon(normal)
                .reader.advance()
                return

            case .Normal:
                .reader.skipLine()
                .reader.advance()

            case .None:
                .skipUnknownLine()

            case .Facet, .Solid, .EndSolid:
                fail invalidError("STL line % has \"%\" before the end of a facet", .reader.line, .reader.token)
            }
        }

        fail invalidError("STL document ends inside a facet")
    }

    // Reads the optional normal of a facet. A normal that is cut short or holds words such as
    // `-nan(ind)`, which some exporters write for thin facets, reads as missing: the winding
    // replaces it.
    mtd readNormal()->Vector3
    {
        if .reader.keyword() != .Normal
        {
            return {}
        }

        .reader.advance()
        var values: [3] f32
        var isValid = true
        for ref value in values
        {
            if .reader.token.count == 0 or .reader.keyword() != .None
            {
                return {}
            }

            let parsed = parseFinite(.reader.token)
            deref value = parsed.value
            isValid     = isValid and parsed.ok
            .reader.advance()
        }

        return isValid ? {values[0], values[1], values[2]} : {}
    }

    mtd readVertex()->Vector3 fail
    {
        let line = .reader.line
        var values: [3] f32
        for ref value in values
        {
            .reader.advance()
            if .reader.token.count == 0 or .reader.keyword() != .None
            {
                fail invalidError("STL line % has a vertex with a missing coordinate", line)
            }

            let parsed = parseFinite(.reader.token)
            if not parsed.ok
            {
                fail invalidError("STL line % has an invalid coordinate \"%\"", .reader.line, .reader.token)
            }

            deref value = parsed.value
        }

        .reader.advance()
        return {values[0], values[1], values[2]}
    }

    // Adds the current corners, cut into triangles when there are more than three.
    mtd addPolygon(normal: Vector3) fail
    {
        try .builder.checkFacets(.corners.count - 2)
        let facet = .facets
        .facets += 1
        if .corners.count == 3
        {
            discard .builder.addFacet(normal, .corners[0], .corners[1], .corners[2])
            return
        }

        .cutter.cut(.corners.toSlice())
        var issue: PolygonIssue
        issue.add(facet, .cutter.fallback)
        try issue.report(ref .builder.scene, .builder.options, "STL", .builder.name)
        for triangle in .cutter.triangles.count / 3
        {
            let a = .corners[.cutter.triangles[triangle * 3]]
            let b = .corners[.cutter.triangles[triangle * 3 + 1]]
            let c = .corners[.cutter.triangles[triangle * 3 + 2]]
            discard .builder.addFacet(normal, a, b, c)
        }
    }

    mtd countStatement() fail
    {
        .statements += 1
        if .statements % CancellationStatements == 0
        {
            try checkImportCancellation("STL")
        }
    }
}

// Parses a whole word as a finite number.
private func parseFinite(token: string)->struct { value: f32, ok: bool }
{
    let plain = plainF32(token, 0)
    if plain.end and plain.end == token.count
    {
        return {plain.value, true}
    }

    let parsed = catch StrConv.parseF32Invariant(token) orelse {0, 0, false}
    if parsed.eat != token.count or parsed.ovf or not Math.isFinite(parsed.value)
    {
        return {0, false}
    }

    return {parsed.value, true}
}

// Returns the text of a solid name. One that is not UTF-8 is read as Latin-1, which accepts any
// byte and is right for most old exporters.
private func solidName(name: string)->String
{
    if Utf8.isValid(name)
    {
        return String.from(name)
    }

    var runes: Array!{rune}
    runes.reserve(name.count)
    for c in name
    {
        runes.add(cast(rune, c))
    }

    return Utf8.fromUnicode(runes.toSlice())
}

func parseText(bytes: [..] const u8, options: ImportOptions)->Scene fail
{
    try checkImportCancellation("STL")

    var parser: TextParser
    parser.reader = Reader.open(bytes)
    parser.builder.options = options
    try parser.readSolids()
    return try parser.builder.finish()
}
