#global namespace Obj

using Core, Core.Math

private const MinMaterials = 16384_u64
private func maxMaterials()->u64 => hostLimit(MinMaterials, 1024)

private const MaxMaterialNameBytes = 4096_u64

// Library lines read between two checks for cancellation.
private const CancellationLines = 4096_u64

// An opacity, a transparency or an illumination model the library does not give.
private const Unset = -1_f32

// A texture line of a material that the importer does not read.
private struct UnreadMap
{
    directive: String     // In lowercase.
    name:      String     // File name as written.
}

// A material and the statements that need the whole of its description to be converted.
private struct MaterialEntry
{
    material:      Material
    maps:          Array!{MaterialMap}
    unreadMaps:    Array!{UnreadMap}     // Texture lines that drive nothing a material holds.
    isDefined:     bool     // Whether a library describes it, rather than only a `usemtl`.
    hasShininess:  bool
    hasRoughness:  bool     // Whether `Pr` gives the roughness, which `Ns` then leaves alone.
    isPhysical:    bool     // Whether the material uses the physically based statements.
    hasFilter:     bool
    shininess:     f32
    specularColor: Vector3
    filter:        Vector3         // Transmission filter `Tf`.
    refraction:    f32             // Index of refraction `Ni`, or zero.
    dissolve:      f32 = Unset     // Opacity `d`.
    transparency:  f32 = Unset     // Transparency `Tr`.
    illumination:  f32 = Unset     // Illumination model `illum`.
}

private impl MaterialEntry
{
    mtd const map(role: MapRole)->maybe *const MaterialMap
    {
        for ref current in .maps where current.role == role
        {
            return current
        }

        return null
    }

    mtd setMap(map: #move MaterialMap)
    {
        for ref current in .maps where current.role == map.role
        {
            deref current = #move map
            return
        }

        .maps.add(#move map)
    }

    // Says what of the look of the material is left out. `isLocal` tells that its images can be read.
    mtd const noteOmissions(scene: *Scene, isLocal: bool)
        where ends scene.ignoredExtensions
    {
        if not .isDefined
        {
            scene.noteIgnored(Format.toString("OBJ material '%' that no library describes", .material.name))
        }

        for ref unread in .unreadMaps
        {
            // Exporters repeat the diffuse texture for the ambient light, which then loses nothing.
            let base = .map(.BaseColor)
            if unread.directive != "map_ka" or not base or base.name != unread.name
            {
                scene.noteIgnored(Format.toString("OBJ % texture", unread.directive))
            }
        }

        if not isLocal
        {
            for ref map in .maps
            {
                noteUnreadable(scene, map.name.toString())
            }
        }
    }

    // Converts the statements that depend on each other, once the library is read.
    mtd finish()
    {
        if .hasShininess and not .hasRoughness
        {
            .material.roughness = roughnessFromShininess(.shininess)
        }

        // Some exporters write the opacity as `Tr`: a fully transparent surface would show nothing.
        var opacity = 1_f32
        if .dissolve >= 0
        {
            opacity = .dissolve
        }
        else if .transparency >= 0 and .transparency < 1
        {
            opacity = 1 - .transparency
        }

        let isGlass = (.illumination == 6 or .illumination == 7) and not .map(.Opacity)
        if isGlass
        {
            .makeGlass(opacity)
        }
        else if opacity < 1
        {
            .material.baseColor.w = opacity
            .material.alphaMode   = .Blend
        }

        // Many exporters write an index of 1 or less for every material, which would take the
        // reflection of an opaque surface away.
        if .refraction > 1 or (isGlass and .refraction == 1)
        {
            .material.ior = .refraction
        }

        // A mirror has no diffuse color and gives its reflection in `Ks`.
        let isMirror = (.illumination == 3 or .illumination == 5) and
                       not .isPhysical and
                       largest(.material.baseColor.xyz()) <= 0.04 and
                       largest(.specularColor) >= 0.5 and
                       not .map(.BaseColor) and
                       not .map(.SpecularColor)
        if isMirror
        {
            let color = .specularColor.clamped({0, 0, 0}, {1, 1, 1})
            .material.baseColor      = {color.x, color.y, color.z, .material.baseColor.w}
            .material.metallic       = 1
            .material.specular.color = {1, 1, 1}
        }
    }

    // Lets light through a refracting material, by its transparency or else by its filter.
    mtd makeGlass(opacity: f32)
    {
        let strength = .hasFilter ? largest(.filter) : 0
        let share    = opacity < 1 ? 1 - opacity : Math.min(strength, 1)
        if share == 0
        {
            return
        }

        let tint = strength > 0 ? .filter / strength : Vector3{1, 1, 1}
        let base = .material.baseColor
        .material.baseColor = {Math.lerp(base.x, tint.x, share),
                               Math.lerp(base.y, tint.y, share),
                               Math.lerp(base.z, tint.z, share),
                               1}
        .material.transmission = share
        if not .hasShininess and not .hasRoughness
        {
            .material.roughness = 0
        }
    }

    // Returns the material with the textures its maps read.
    mtd const textured(scene: *Scene, images: *MapImages, files: *FileLocator)->Material
    {
        var result: #returntype = .material
        for ref map in .maps
        {
            let slot = map.slot()
            if slot == .MetallicRoughness or map.role == .Bump
            {
                continue
            }

            let texture = images.load(scene, files, map)
            if not texture.isPresent()
            {
                noteUnreadable(scene, map.name.toString())
                continue
            }

            // A black factor would hide the texture; exporters write it for a color the map gives.
            result.setTexture(slot, texture)
            switch map.role
            {
            case .BaseColor:
                if largest(result.baseColor.xyz()) == 0
                {
                    result.baseColor = {1, 1, 1, result.baseColor.w}
                }

            case .SpecularColor:
                if largest(result.specular.color) == 0
                {
                    result.specular.color = {1, 1, 1}
                }

            case .Emissive:
                if largest(result.emissive) == 0
                {
                    result.emissive = {1, 1, 1}
                }

            case .Opacity:
                result.alphaMode = .Blend

            case .Normal:
                result.normalScale = map.normalScale

            case .Sheen:
                result.sheen = {{1, 1, 1}, DefaultSheenRoughness}

            case .Clearcoat:
                result.clearcoat.factor = 1

            case .ClearcoatRoughness:
                result.clearcoat.roughness = 1

            default:
                break
            }
        }

        // Heights stand for normals only when the material has none.
        let bump = .map(.Bump)
        if bump and not result.texture(.Normal).isPresent()
        {
            let texture = images.load(scene, files, bump)
            if not texture.isPresent()
            {
                noteUnreadable(scene, bump.name.toString())
            }

            result.setTexture(.Normal, texture)
            result.normalScale = bump.normalScale
        }

        .loadSurface(ref result, scene, images, files)
        return result
    }

    // Fills the metallic-roughness slot, whose maps replace the scalars they stand for.
    mtd const loadSurface(material: *Material, scene: *Scene, images: *MapImages, files: *FileLocator)
    {
        if let packed = .map(.OcclusionPacked) orelse .map(.RoughnessPacked)
        {
            let texture = images.load(scene, files, packed)
            if texture.isPresent()
            {
                material.setTexture(.MetallicRoughness, texture)
                material.setTexture(.Occlusion, texture)
                material.metallic  = 1
                material.roughness = 1
                return
            }

            noteUnreadable(scene, packed.name.toString())
        }

        let roughness = .map(.Roughness) orelse .map(.Shininess)
        let metallic  = .map(.Metallic)
        if not roughness and not metallic
        {
            return
        }

        // One image named for both holds them in the channels glTF uses, and a roughness alone needs
        // no other channel when nothing is metallic.
        let isShared = roughness != null and
                       metallic != null and
                       roughness.role == .Roughness and
                       roughness.name == metallic.name and
                       roughness.channel == .Default and
                       metallic.channel == .Default
        let isAlone = roughness != null and
                      roughness.role == .Roughness and
                      not metallic and
                      material.metallic == 0
        var texture: TextureRef
        if isShared or isAlone
        {
            texture = images.load(scene, files, unwrap roughness)
        }
        else
        {
            texture = images.loadSurface(scene, files, roughness, metallic, .shininess)
        }

        if not texture.isPresent()
        {
            // Which of two images failed is not known.
            for map in [roughness, metallic] where map
            {
                noteUnreadable(scene, map.name.toString())
            }

            return
        }

        material.setTexture(.MetallicRoughness, texture)
        if roughness
        {
            material.roughness = 1
        }

        if metallic
        {
            material.metallic = 1
        }
    }
}

// Roughness of a sheen, which the format gives no statement for.
private const DefaultSheenRoughness = 0.5_f32

// Says that the image `name` of a material is missing, damaged or over the limits.
private func noteUnreadable(scene: *Scene, name: string)
    where ends scene.ignoredExtensions
{
    if not Swag.isCancelled()
    {
        scene.noteIgnored(Format.toString("OBJ texture '%' that cannot be read", name))
    }
}

private func largest(color: Vector3)->f32 => Math.max(color.x, Math.max(color.y, color.z))

// The materials of a document: those its libraries describe and those its faces only name.
//
// Nothing a library holds makes the import fail, except the limits on what it can create. A library
// or an image that cannot be read is left out and named in `Scene.ignoredExtensions`, and a statement with a malformed value changes
// nothing, so the geometry still loads with the material as far as it is known.
struct MaterialLibrary
{
    options:     ImportOptions
    loadedBytes: u64     // Bytes of the document and of the libraries read.

    private
    {
        files:   FileLocator
        isLocal: bool     // Whether the document has a directory to read files from.
        entries: Array!{MaterialEntry}
        indices: HashTable!{String, u32}
        loaded:  HashTable!{String, bool}     // Library names already tried.
        missing: Array!{String}               // Library names that nothing could be read for.
    }
}

impl MaterialLibrary
{
    func create(baseDirectory: maybe string, options: ImportOptions, documentBytes: u64)->MaterialLibrary
        where result from options
    {
        with var result: #returntype
        {
            .options             = options
            .loadedBytes         = documentBytes
            .files.baseDirectory = baseDirectory
            .isLocal             = baseDirectory != null
        }

        return result
    }

    mtd const count()->u64 => .entries.count

    // Returns the material `usemtl` names, created without a description when no library has one yet.
    // An empty name selects the default material.
    mtd select(name: String)->u32 fail
    {
        let found = .indices.tryFind(name)
        if found
        {
            return found.value
        }

        if name.isEmpty()
        {
            return NoMaterial
        }

        return try .add(name)
    }

    private mtd add(name: String)->u32 fail
    {
        if name.length > MaxMaterialNameBytes
        {
            fail limitError("OBJ material name exceeds the limit of %", Format.byteSize(MaxMaterialNameBytes))
        }

        if .entries.count >= maxMaterials()
        {
            fail limitError("OBJ exceeds the limit of % materials", maxMaterials())
        }

        var entry: MaterialEntry
        entry.material.name     = name
        entry.material.metallic = 0
        let index = cast(u32, .entries.count)
        .entries.add(#move entry)
        .indices.add(name, index)
        return index
    }

    // Reads the libraries a `mtllib` line names: one name that can hold spaces, or several of them.
    mtd load(names: String) fail
    {
        if .loaded.contains(names)
        {
            return
        }

        .loaded.add(names, true)
        if not .isLocal
        {
            .missing.add(names)
            return
        }

        if try .loadFile(names)
        {
            return
        }

        const Extension = ".mtl"
        let text  = names.toString()
        var start = 0_u64
        var found = false
        var failed: Array!{String}
        for end in text.count + 1 where end == text.count or text[end] == ' ' or text[end] == '\t'
        {
            let name = Latin1.trim(text[start until end])
            if name.count > 0 and (end == text.count or Utf8.endsWith(name, Extension, .Latin1NoCase))
            {
                if try .loadFile(name)
                {
                    found = true
                }
                else
                {
                    failed.add(String.from(name))
                }

                start = end
            }
        }

        // A renamed model often keeps the library name it had.
        // A scene decoded from memory has no document path.
        if not found and .options.documentPath.count != 0
        {
            if let document = Path.fileNameWithoutExtension(.options.documentPath)
            {
                var sibling = String.from(document)
                sibling += Extension
                if try .loadFile(sibling)
                {
                    return
                }
            }
        }

        if found
        {
            .missing.add(failed.toSlice())
        }
        else
        {
            .missing.add(names)
        }
    }

    // Returns whether the library file could be read.
    private mtd loadFile(name: string)->bool fail
    {
        let isQuoted = name.count >= 2 and name[0] == '"' and name[name.count - 1] == '"'
        let path     = .files.locate("", isQuoted ? name[1 until name.count - 1] : name)
        if path.isEmpty()
        {
            return false
        }

        let remaining = .options.maxInputBytes - .loadedBytes
        if not remaining
        {
            return false
        }

        let bytes = catch .files.read(path, remaining) { return false }
        .loadedBytes += bytes.count
        try .parse(bytes.toSlice(), Path.directoryName(path) orelse "")
        return true
    }

    private mtd parse(bytes: [..] const u8, directory: string) fail
    {
        let wideText = wideTextOf(bytes)
        var reader   = LineReader.create(wideText.isEmpty() ? bytes : wideText.toSlice())
        var current  = NoMaterial
        var lines    = 0_u64
        while reader.readLine()
        {
            lines += 1
            if lines % CancellationLines == 0
            {
                try checkImportCancellation("OBJ")
            }

            // Writers disagree on the case of the statements, `map_Kd` above all.
            var buffer: [16] u8
            let directive = nextToken(reader.line, 0)
            if directive.value.count == 0 or directive.value.count > buffer.count
            {
                continue
            }

            let lowered = buffer[until directive.value.count]
            for ref byte, index in lowered
            {
                deref byte = Latin1.toLower(directive.value[index])
            }

            let name = cast(string, lowered)
            if name == "newmtl"
            {
                current = try .define(textOf(nameOf(reader.line, directive.next)))
            }
            else if current != NoMaterial
            {
                readStatement(ref .entries[current], name, reader.line, directive.next, directory)
            }
        }
    }

    // Returns the entry a library describes. The first description of a name is kept.
    private mtd define(name: String)->u32 fail
    {
        let found = .indices.tryFind(name)
        let index = found ? found.value : try .add(name)
        if .entries[index].isDefined
        {
            return NoMaterial
        }

        .entries[index].isDefined = true
        return index
    }

    // Moves the materials to `scene`, with the maps of those that `textured` marks. Returns the index
    // each one has for primitives with texture coordinates: another one when a primitive without
    // them, marked in `untextured`, needs the material free of textures.
    mtd publish(scene: *Scene, textured, untextured: [..] const bool)->Array!{u32}
    {
        for name in .missing
        {
            scene.noteIgnored(Format.toString("OBJ material library '%' that cannot be read", name))
        }

        var result: #returntype
        for ref entry, index in .entries
        {
            if textured[index] or untextured[index]
            {
                entry.noteOmissions(scene, .isLocal)
            }

            entry.finish()
            scene.materials.add(entry.material)
            result.add(cast(u32, index))
        }

        if not .isLocal
        {
            return result
        }

        var images = MapImages{options: .options, loadedBytes: .loadedBytes}
        for ref entry, index in .entries where textured[index] and not entry.maps.isEmpty()
        {
            if Swag.isCancelled()
            {
                break
            }

            let material = entry.textured(scene, ref images, ref .files)
            if not material.textureMask()
            {
                continue
            }

            if untextured[index]
            {
                result[index] = cast(u32, scene.materials.count)
                scene.materials.add(material)
            }
            else
            {
                scene.materials[index] = material
            }
        }

        return result
    }
}

// Applies one statement of a library, by its lowercase name.
private func readStatement(entry: *MaterialEntry, name, line: string, offset: u64, directory: string)
{
    let role = MaterialMap.roleOf(name)
    if role != .None
    {
        var map = MaterialMap.parse(role, line, offset, directory)
        if not map.name.isEmpty()
        {
            entry.isPhysical = entry.isPhysical or
                               role == .Roughness or
                               role == .Metallic or
                               role == .OcclusionPacked or
                               role == .RoughnessPacked
            entry.setMap(#move map)
        }

        return
    }

    if Utf8.startsWith(name, "map_") or name == "disp" or name == "decal" or name == "refl"
    {
        let map = MaterialMap.parse(.None, line, offset, directory)
        if not map.name.isEmpty()
        {
            entry.unreadMaps.add({String.from(name), map.name})
        }

        return
    }

    let material = ref entry.material
    switch name
    {
    case "kd", "ks", "ke", "tf":
        let color = readColor(line, offset)
        if not color.valid
        {
            return
        }

        switch name
        {
        case "kd":
            material.baseColor = {Math.min(color.value.x, 1),
                                  Math.min(color.value.y, 1),
                                  Math.min(color.value.z, 1),
                                  material.baseColor.w}

        case "ks":
            entry.specularColor     = color.value
            material.specular.color = color.value

        case "ke":
            material.emissive = color.value

        default:
            entry.filter    = color.value
            entry.hasFilter = true
        }

    case "ns", "ni", "d", "tr", "illum", "pr", "pm", "ps", "pc", "pcr", "aniso", "anisor":
        var token = nextToken(line, offset)
        if token.value == "-halo"
        {
            token = nextToken(line, token.next)
        }

        let number = parseNumber(token.value)
        if not number.valid
        {
            return
        }

        let value = number.value
        let share = Math.clamp(value, 0, 1)
        switch name
        {
        case "ns":
            entry.shininess    = Math.max(value, 0)
            entry.hasShininess = true

        case "ni":
            entry.refraction = value

        case "d":
            entry.dissolve = share

        case "tr":
            entry.transparency = share

        case "illum":
            entry.illumination = value

        case "pr":
            material.roughness = share
            entry.hasRoughness = true
            entry.isPhysical   = true

        case "pm":
            material.metallic = share
            entry.isPhysical  = true

        case "ps":
            material.sheen = {{share, share, share}, DefaultSheenRoughness}

        case "pc":
            material.clearcoat.factor = share

        case "pcr":
            material.clearcoat.roughness = share

        case "aniso":
            material.anisotropy.strength = share

        case "anisor":
            material.anisotropy.rotation = Angle.fromRadians(value * Math.ConstF32.TwoPi)

        default:
            break
        }

    default:
        break
    }
}

// Reads a color: one to three linear components, the missing ones equal to the first, or CIE XYZ
// ones after `xyz`. A spectral curve file is not read.
private func readColor(line: string, offset: u64)->struct {value: Vector3, valid: bool}
{
    var token = nextToken(line, offset)
    let isXyz = token.value == "xyz"
    if isXyz
    {
        token = nextToken(line, token.next)
    }

    var values: [3] f32
    for index in 3
    {
        if index > 0 and token.value.count == 0
        {
            values[index] = values[0]
            continue
        }

        let number = parseNumber(token.value)
        if not number.valid
        {
            return {{}, false}
        }

        values[index] = number.value
        token         = nextToken(line, token.next)
    }

    var color = Vector3{values[0], values[1], values[2]}
    if isXyz
    {
        color = {3.2404542 * values[0] - 1.5371385 * values[1] - 0.4985314 * values[2],
                 -0.969266 * values[0] + 1.8760108 * values[1] + 0.041556 * values[2],
                 0.0556434 * values[0] - 0.2040259 * values[1] + 1.0572252 * values[2]}
    }

    return {{Math.max(color.x, 0), Math.max(color.y, 0), Math.max(color.z, 0)}, true}
}
