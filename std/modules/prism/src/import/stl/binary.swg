#global namespace Stl

using Core, Core.Math

private const HeaderBytes       = 80_u64
private const PreambleBytes     = HeaderBytes + 4     // The header and the facet count.
private const FacetBytes        = 50_u64
private const AttributeOffset   = 48_u64     // The 16-bit attribute in a facet.
private const CancellationFacet = 65536_u64

// Facet words: the flag bit, and three channels of 5 bits.
private const ColorFlag = 0x8000_u16
private const FlagWhite = 0xFFFF_u16

// The vectors at the start of a stored facet, little-endian and unaligned.
private struct StoredFacet
{
    normal, a, b, c: Vector3
}

private func declaredFacets(bytes: [..] const u8)->u64
    => cast(u64, Math.make32(bytes[HeaderBytes + 3], bytes[HeaderBytes + 2], bytes[HeaderBytes + 1], bytes[HeaderBytes]))

// Reports whether `bytes` has exactly the size its facet count gives.
func isBinaryOfDeclaredSize(bytes: [..] const u8)->bool
    => bytes.count >= PreambleBytes and bytes.count == PreambleBytes + declaredFacets(bytes) * FacetBytes

// Meaning of the 16-bit attribute that ends each facet.
private enum FacetColors
{
    None       // Not a color, or none worth a color stream.
    VisCam     // VisCAM and SolidView: the flag marks a color, with blue in the low bits.
    Magics     // Materialise Magics: the flag marks the default color, red is in the low bits.
}

// Colors of a binary file, all linear.
private struct ColorScheme
{
    facets:   FacetColors
    base:     Vector4 = {1, 1, 1, 1}     // Color and opacity of the facets that have none of their own.
    specular: Vector3 = {1, 1, 1}        // Color of the highlights.
    isMagics: bool     // Whether the header gives `base`.

    private levels: [32] f32     // Linear value of each 5-bit channel.
}

private impl ColorScheme
{
    // Decides what the attributes of the `count` facets in `bytes` mean.
    //
    // The format gives them no meaning, and many exporters leave junk there. They are colors in two
    // cases only. A header with a Magics color or material makes them Magics colors, unless they
    // are all zero: a writer that knows only the header leaves them so. Otherwise they are VisCAM
    // colors when at least one flagged facet is not white and every facet without the flag is
    // zero, since a non-zero word without the flag belongs to something else than colors.
    func read(bytes: [..] const u8, count: u64)->ColorScheme
    {
        var result: #returntype
        result.readHeader(bytes[until HeaderBytes])

        var flagged = 0_u64
        var zeros   = 0_u64
        var tinted  = false
        for index in count
        {
            let word = attribute(bytes, index)
            if word >= ColorFlag
            {
                flagged += 1
                tinted  = tinted or word != FlagWhite
            }
            else if word == 0
            {
                zeros += 1
            }
        }

        if result.isMagics
        {
            if flagged < count and zeros < count
            {
                result.facets = .Magics
            }
        }
        else if tinted and flagged + zeros == count
        {
            result.facets = .VisCam
        }

        if result.facets != .None
        {
            for level in 32
            {
                result.levels[level] = Shading.decodeSrgb(cast(f32, level) / 31)
            }
        }

        return result
    }

    // Reads the `COLOR=` and `MATERIAL=` fields that Magics writes in the header. A material holds
    // the diffuse, specular and ambient colors; its diffuse color is preferred to the plain one,
    // and its ambient color has no counterpart in a [[Prism.Material]].
    mtd readHeader(header: [..] const u8)
    {
        let color    = headerField(header, "COLOR=", 4)
        let material = headerField(header, "MATERIAL=", 12)
        let base     = material.count ? material[until 4] : color
        .isMagics = base.count != 0
        if not .isMagics
        {
            return
        }

        // Nobody publishes an invisible part: a zero opacity comes from a writer that left it out.
        let opacity = base[3] == 0 ? 1_f32 : cast(f32, base[3]) / 255
        let rgb     = linearColor(base)
        .base = {rgb.x, rgb.y, rgb.z, opacity}
        if material.count
        {
            .specular = linearColor(material[4 until 8])
        }
    }

    mtd const facetColor(word: u16)->Vector4
    {
        let isFlagged = word >= ColorFlag
        let low       = .levels[word & 31]
        let middle    = .levels[(word >> 5) & 31]
        let high      = .levels[(word >> 10) & 31]
        if .facets == .Magics
        {
            return isFlagged ? {.base.x, .base.y, .base.z, 1} : {low, middle, high, 1}
        }

        return isFlagged ? {high, middle, low, 1} : {1, 1, 1, 1}
    }
}

private func attribute(bytes: [..] const u8, facet: u64)->u16
{
    let offset = PreambleBytes + facet * FacetBytes + AttributeOffset
    return Math.make16(bytes[offset + 1], bytes[offset])
}

// Returns the `size` bytes that follow `name` in the header, empty when it does not hold them.
private func headerField(header: [..] const u8, name: string, size: u64)->[..] const u8
{
    let found = Slice.findSubslice(header, name)
    if found == Swag.U64.Max or found + name.count + size > header.count
    {
        return []
    }

    let start = found + name.count
    return header[start until start + size]
}

private func linearColor(rgb: [..] const u8)->Vector3
{
    return {Shading.decodeSrgb(cast(f32, rgb[0]) / 255),
            Shading.decodeSrgb(cast(f32, rgb[1]) / 255),
            Shading.decodeSrgb(cast(f32, rgb[2]) / 255)}
}

// Adds the material of a file with colors: a painted surface, not the bare metal of the default
// material. Colored facets multiply a white base, which keeps the opacity of the part.
private func addMaterial(builder: *Builder, scheme: ColorScheme)
{
    with var material: Material
    {
        .metallic       = 0
        .baseColor      = scheme.facets == .None ? scheme.base : {1, 1, 1, scheme.base.w}
        .specular.color = scheme.specular
        if scheme.base.w < 1
        {
            .alphaMode = .Blend
        }
    }

    builder.primitive.material = cast(u32, builder.scene.materials.count)
    builder.scene.materials.add(#move material)
}

// Returns the number of facets to read: the declared count, which the file must hold. Bytes after
// them are ignored. A count of zero before facets comes from a writer that never went back to fill
// it in, so the size gives the count.
private func storedFacets(bytes: [..] const u8)->u64 fail
{
    if bytes.count < PreambleBytes
    {
        fail invalidError("STL file of % is shorter than a binary STL header", Format.byteSize(bytes.count))
    }

    let declared = declaredFacets(bytes)
    let payload  = bytes.count - PreambleBytes
    if declared == 0 and payload > 0
    {
        if payload % FacetBytes != 0
        {
            fail invalidError("STL file declares no facets but holds % after its header", Format.byteSize(payload))
        }

        return payload / FacetBytes
    }

    if declared > payload / FacetBytes
    {
        fail invalidError("STL file is truncated: it declares % facets and holds %", declared, payload / FacetBytes)
    }

    return declared
}

func parseBinary(bytes: [..] const u8, options: ImportOptions)->Scene fail
{
    let count = try storedFacets(bytes)

    var builder: Builder
    builder.options = options
    try builder.checkFacets(count)
    try checkImportCancellation("STL")

    let scheme    = ColorScheme.read(bytes, count)
    let hasColors = scheme.facets != .None
    if hasColors or scheme.isMagics
    {
        addMaterial(ref builder, scheme)
    }

    with builder.primitive
    {
        .positions.reserve(count * 3)
        .normals.reserve(count * 3)
        .indices.reserve(count * 3)
        if hasColors
        {
            .colors.reserve(count * 3)
        }
    }

    for index in count
    {
        let facet = cast(*const StoredFacet, ref bytes[PreambleBytes + index * FacetBytes])
        if not facet.a.isFinite() or not facet.b.isFinite() or not facet.c.isFinite()
        {
            fail invalidError("STL facet % has a vertex that is not finite", index)
        }

        if builder.addFacet(facet.normal, facet.a, facet.b, facet.c) and hasColors
        {
            let color  = scheme.facetColor(attribute(bytes, index))
            let colors = builder.primitive.colors.emplaceAddress(3)
            colors[0] = color
            colors[1] = color
            colors[2] = color
        }

        if index % CancellationFacet == CancellationFacet - 1
        {
            try checkImportCancellation("STL")
        }
    }

    return try builder.finish()
}
