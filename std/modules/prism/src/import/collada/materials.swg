#global namespace Collada

using Core, Core.Math

// How a mesh gives a material its texture coordinates.
struct TexCoordBinding
{
    symbol: string     // Name that the textures of the effect ask for.
    set:    u32        // Number of the set in the file.
}

// A scene material made from a `material` element, for one choice of texture coordinates.
private struct MaterialUse
{
    sets:  [TextureSlotCount] u32
    index: u32     // Index in `Scene.materials`.
}

// A `material` element, read once.
struct MaterialEntry
{
    element:  u32
    effect:   Effect
    material: Material     // Its textures read no coordinates yet.
    symbols:  [TextureSlotCount] String     // Coordinates that each texture asks for.
}

// Converts the materials of a document as its meshes use them.
struct MaterialLibrary
{
    document: *const Document
    scene:    *Scene
    files:    Obj.FileLocator
    folder:   String     // Directory of the document, relative to that of the files.
    images:   Obj.MapImages
    hasFiles: bool     // Whether the document has a directory to find its images in.

    entries: Array!{MaterialEntry}
    lookup:  HashTable!{u32, u32}     // Entry of each element.

    private
    {
        uses:     HashTable!{u32, Array!{MaterialUse}}     // Scene materials of each element.
        embedded: HashTable!{u32, u32}     // Scene image of each `image` element that holds its bytes, or `NoImage`.
    }
}

impl MaterialLibrary
{
    // Returns the scene material for the `material` element on a geometry whose sets have the numbers
    // `sets`.
    mtd resolve(element: u32, bindings: [..] const TexCoordBinding, sets: [..] const u32)->u32 fail
    {
        let entry = ref .entries[try .entryOf(element)]
        if not .uses.contains(element)
        {
            .uses.add(element, {})
        }

        var use = MaterialUse{}
        for reference, slot in entry.material.textures where reference.isPresent()
        {
            use.sets[slot] = setFor(entry.symbols[slot].toString(), bindings, sets)
        }

        for known in .uses[element] where known.sets == use.sets
        {
            return known.index
        }

        var material = entry.material
        for ref reference, slot in material.textures
        {
            reference.texCoord = use.sets[slot]
        }

        // Without coordinates, a texture has nothing to read.
        if sets.count == 0 and material.textureMask() != 0
        {
            material      = entry.effect.toMaterial([], false)
            material.name = entry.material.name
        }

        use.index = cast(u32, .scene.materials.count)
        .scene.materials.add(#move material)
        .uses[element].add(use)
        return use.index
    }

    // Returns the scene materials made from the entries whose effect is `effect`.
    mtd const materialsOf(effect: u32)->Array!{struct {entry, index: u32}}
    {
        var result: #returntype
        for ref entry, number in .entries where entry.effect.element == effect and .uses.contains(entry.element)
        {
            for use in .uses[entry.element]
            {
                result.add({cast(u32, number), use.index})
            }
        }

        return result
    }

    private mtd entryOf(element: u32)->u32 fail
    {
        if let known = .lookup.tryFind(element)
        {
            return known.value
        }

        try checkImportCancellation("COLLADA")
        let document = .document
        var entry    = MaterialEntry{element: element}
        entry.effect = try Effect.read(document, element)
        let effect   = ref entry.effect
        let instance = document.child(element, "instance_effect")
        let profile  = effect.element == NoElement ? NoElement : document.child(effect.element, "profile_COMMON")
        let reader   = EffectReader{document, instance, effect.element, profile, document.child(profile, "technique")}
        if effect.element == NoElement
        {
            .scene.noteIgnored(Format.toString("COLLADA material '%' without an effect that the document defines", document.label(element)))
        }
        else if profile == NoElement
        {
            .scene.noteIgnored(Format.toString("COLLADA effect of material '%' without a common profile", document.label(element)))
        }

        var textures: [TextureSlotCount] TextureRef

        func add(library: *MaterialLibrary, reader: EffectReader, entry: *MaterialEntry, textures: [..] TextureRef, slot: TextureSlot, role: Obj.MapRole, element: u32, channel = Obj.MapChannel.Default) fail
        {
            if element == NoElement
            {
                return
            }

            textures[cast(u32, slot)]      = try library.load(reader, element, role, channel)
            entry.symbols[cast(u32, slot)] = library.document.attribute(element, "texcoord")
        }

        let base = effect.model == .Constant ? effect.emission.texture : effect.diffuse.texture
        try add(me, reader, ref entry, textures, .BaseColor, .BaseColor, base)
        if effect.model != .Constant
        {
            try add(me, reader, ref entry, textures, .Emissive, .Emissive, effect.emission.texture)
            try add(me, reader, ref entry, textures, .SpecularColor, .SpecularColor, effect.specular.texture)
            try add(me, reader, ref entry, textures, .Normal, effect.isNormalMap ? .Normal : .Bump, effect.bump)
        }

        // The alpha of the base color covers the surface when both read the same image.
        let cover = effect.transparent.texture
        if cover != NoElement
        {
            let isOfAlpha = effect.opacityMode.count == 0 or effect.opacityMode == "A_ONE"
            let isShared  = base != NoElement and reader.textureSource(base).image == reader.textureSource(cover).image
            if effect.opacityMode == "RGB_ZERO" or effect.opacityMode == "A_ZERO"
            {
                .scene.noteIgnored(Format.toString("COLLADA % transparency maps", effect.opacityMode))
            }
            else if not isOfAlpha or not isShared
            {
                try add(me, reader, ref entry, textures, .Opacity, .Opacity, cover, isOfAlpha ? .Alpha : .Luminance)
            }

            entry.effect.transparent.isPresent = textures[cast(u32, isOfAlpha and isShared ? TextureSlot.BaseColor : TextureSlot.Opacity)].isPresent()
        }

        if effect.reflective.texture != NoElement
        {
            .scene.noteIgnored("COLLADA reflective maps")
        }

        entry.material      = entry.effect.toMaterial(textures, false)
        entry.material.name = document.label(element)
        let index = cast(u32, .entries.count)
        .entries.add(entry)
        .lookup.add(element, index)
        return index
    }

    // Loads the image that the `texture` element reads, with its placement.
    private mtd load(reader: EffectReader, element: u32, role: Obj.MapRole, channel: Obj.MapChannel)->TextureRef fail
    {
        let source = reader.textureSource(element)
        if source.image == NoElement
        {
            return {}
        }

        var map = Obj.MaterialMap{role: role, directory: .folder, channel: channel, transform: try .placementOf(element)}
        map.name = pathOfUrl(.locationOf(source.image))
        var result: TextureRef
        if map.name.isEmpty() or not .hasFiles
        {
            result = {texture: .embeddedTexture(source.image, role), transform: map.transform}
            if not result.isPresent() and map.name.isEmpty()
            {
                .scene.noteIgnored(Format.toString("COLLADA image '%' held in the document that cannot be read",
                                                   .document.label(source.image)))
            }
        }
        else
        {
            result = .images.load(.scene, ref .files, ref map)
        }

        if not result.isPresent() and not map.name.isEmpty() and not Swag.isCancelled()
        {
            .scene.noteIgnored(Format.toString("COLLADA texture '%' that cannot be read", map.name))
        }

        return .images.wrapped(.scene, result, source.wrapS, source.wrapT)
    }

    // Returns the location that an `image` element gives, empty when it holds the bytes instead.
    private mtd const locationOf(image: u32)->string
    {
        let document = .document
        let from     = document.child(image, "init_from")
        let inner    = document.child(from, "ref")
        return from == NoElement ? "" : document.content(inner == NoElement ? from : inner)
    }

    // Returns the texture of an image whose bytes are in the document, as hexadecimal digits.
    private mtd embeddedTexture(element: u32, role: Obj.MapRole)->u32
    {
        // Another form of the image, such as normals made from heights, needs a file.
        if role != .BaseColor and role != .Emissive and role != .SpecularColor and role != .Normal
        {
            return NoTexture
        }

        if not .embedded.contains(element)
        {
            let document = .document
            var digits   = document.child(element, "data")
            if digits == NoElement
            {
                digits = document.child(document.child(element, "init_from"), "hex")
            }

            let bytes = digits == NoElement ? Array!{u8}{} : bytesOfHex(document.content(digits))
            .embedded.add(element, bytes.isEmpty() ? NoImage : .images.addEmbedded(.scene, bytes.toSlice()))
        }

        let image = .embedded.find(element).value
        if image == NoImage
        {
            return NoTexture
        }

        for texture, index in .scene.textures where texture.image == image
        {
            return cast(u32, index)
        }

        .scene.textures.add({image: image})
        return cast(u32, .scene.textures.count - 1)
    }

    // Returns the repetition and the offset that the tools of Maya and 3ds Max write beside a texture.
    private mtd const placementOf(texture: u32)->TextureTransform fail
    {
        let document = .document
        var result: #returntype
        for extra in document.children(texture, "extra")
        {
            for technique in document.children(extra, "technique")
            {
                let repeatU = try document.number(document.child(technique, "repeatU"), 1)
                let repeatV = try document.number(document.child(technique, "repeatV"), 1)
                let offsetU = try document.number(document.child(technique, "offsetU"), 0)
                let offsetV = try document.number(document.child(technique, "offsetV"), 0)
                if repeatU != 0 and repeatV != 0
                {
                    // V points up in the file.
                    result.scale  = {repeatU, repeatV}
                    result.offset = {offsetU, 1 - repeatV - offsetV}
                }
            }
        }

        return result
    }
}

impl Effect
{
    // Returns the scene material of the effect with `textures`, one per slot or none.
    //
    // The conversion is the one of the OBJ and FBX importers. A texture replaces the color of its
    // property. `isMoving` tells that an animation drives the opacity.
    mtd const toMaterial(textures: [..] const TextureRef, isMoving: bool)->Material
    {
        func tint(color: EffectColor, textures: [..] const TextureRef, slot: TextureSlot, fallback: Vector3)->Vector3
        {
            if textures.count and textures[cast(u32, slot)].isPresent()
            {
                return {1, 1, 1}
            }

            return color.isPresent and color.texture == NoElement ? Vector3{color.value.x, color.value.y, color.value.z} : fallback
        }

        var result: #returntype
        if textures.count
        {
            for ref reference, slot in result.textures
            {
                deref reference = textures[slot]
            }
        }

        // An alpha of the base color texture covers the surface only when the effect says so.
        let isMapped = .transparent.texture != NoElement
        let isCut    = isMapped and .transparent.isPresent and textures.count
        let opacity  = .opacity(isMapped, isMoving)
        let base     = tint(.model == .Constant ? .emission : .diffuse, textures, .BaseColor, .model == .Constant ? {} : {0.8, 0.8, 0.8})
        result.metallic    = 0
        result.baseColor   = {base.x, base.y, base.z, opacity}
        result.doubleSided = .isDoubleSided
        result.alphaMode   = isCut or opacity < 1 or isMoving ? .Blend : .Opaque

        if .model == .Constant
        {
            result.unlit = true
            return result
        }

        result.emissive = tint(.emission, textures, .Emissive, {})
        if .indexOfRefraction > 1
        {
            result.ior = .indexOfRefraction
        }

        if .model == .Phong or .model == .Blinn
        {
            // The shininess of Maya's Blinn is an eccentricity from 0 to 1, that of the others an exponent.
            let isWidth = .model == .Blinn and .shininess >= 0 and .shininess <= 1
            result.roughness      = isWidth ? Math.sqrt(.shininess) : Obj.roughnessFromShininess(.shininess < 0 ? 20 : .shininess)
            result.specular.color = tint(.specular, textures, .SpecularColor, {})
        }

        return result
    }
}

// Returns the index in `sets` of the set that a texture asks for by `symbol`.
//
// The instance of the material binds the symbol to a set. Files without a binding often number their
// symbols, as in `UVSET1` or `TEXCOORD1`, whatever the numbers of the sets.
private func setFor(symbol: string, bindings: [..] const TexCoordBinding, sets: [..] const u32)->u32
{
    for binding in bindings where binding.symbol == symbol
    {
        for number, index in sets where number == binding.set
        {
            return cast(u32, index)
        }
    }

    if bindings.count == 0 and symbol.count and Latin1.isDigit(symbol[symbol.count - 1])
    {
        let number = cast(u32, symbol[symbol.count - 1] - '0')
        for known, index in sets where known == number
        {
            return cast(u32, index)
        }
    }

    return 0
}

// Returns the path in a URL: `file:///C:/a%20b.png` gives `C:/a b.png`. Published files also write
// plain paths where a URL is due.
func pathOfUrl(url: string)->String
{
    var result: String
    if Path.fromFileUri(ref result, url, allowHost: true, lenient: true)
    {
        return result
    }

    let bytes = catch Percent.decode(url, keepMalformed: true) { return String.from(url) }
    return String.from(Utf8.isValid(bytes.toSlice()) ? cast(string, bytes.toSlice()) : url)
}

// Returns the bytes that pairs of hexadecimal digits spell, none for any other text.
private func bytesOfHex(text: string)->Array!{u8}
{
    var result: #returntype
    var high = Swag.U32.Max
    result.reserve(text.count / 2)
    for digit in text
    {
        if Latin1.isHexDigit(digit)
        {
            let value = cast(u32, Latin1.hexValue(digit))
            if high == Swag.U32.Max
            {
                high = value
                continue
            }

            result.add(cast(u8, high * 16 + value))
            high = Swag.U32.Max
        }
        else if not Latin1.isSpace(digit)
        {
            return {}
        }
    }

    return result
}
