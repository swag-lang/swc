#global #[Swag.StrictSafety]
#global namespace Obj

using Core, Core.Math

// What a texture of a material library drives.
enum MapRole
{
    None     // The directive names no texture the importer reads.
    BaseColor
    SpecularColor
    Emissive
    Opacity
    Normal     // Tangent-space normals.
    Bump       // Heights, or tangent-space normals when the image looks like them.
    Roughness
    Metallic
    Shininess     // Share of the Phong exponent `Ns`.
    Sheen
    Clearcoat
    ClearcoatRoughness
    OcclusionPacked     // Occlusion, roughness and metalness in RGB.
    RoughnessPacked     // Roughness, metalness and occlusion in RGB.
}

enum MapChannel
{
    Default     // Alpha for the opacity of an image that has some, else luminance.
    Luminance
    Red
    Green
    Blue
    Alpha
}

// One texture line of a material library.
struct MaterialMap
{
    role:        MapRole
    name:        String     // File name as written, empty when the line names none.
    directory:   String     // Directory of the library, relative to that of the document.
    transform:   TextureTransform
    clamp:       bool
    normalScale: f32 = 1
    channel:     MapChannel
}

impl MaterialMap
{
    // Returns what the lowercase `directive` drives. The maps it leaves out have no counterpart in a
    // scene material: `map_ka` (ambient light), `disp`, `decal` and `refl`.
    func roleOf(directive: string)->MapRole
    {
        switch directive
        {
        case "map_kd":           return .BaseColor
        case "map_ks":           return .SpecularColor
        case "map_ke":           return .Emissive
        case "map_d":            return .Opacity
        case "norm", "map_kn":   return .Normal
        case "bump", "map_bump": return .Bump
        case "map_pr":           return .Roughness
        case "map_pm":           return .Metallic
        case "map_ns":           return .Shininess
        case "map_ps":           return .Sheen
        case "map_pc":           return .Clearcoat
        case "map_pcr":          return .ClearcoatRoughness
        case "map_orm":          return .OcclusionPacked
        case "map_rma":          return .RoughnessPacked
        default:                 return .None
        }
    }

    // Reads the options and the file name of a texture line, which some exporters write in the
    // other order. An option without a meaning here, or with a malformed value, changes nothing.
    func parse(role: MapRole, line: string, offset: u64, directory: string)->MaterialMap
    {
        with var result: #returntype
        {
            .role      = role
            .directory = directory
        }

        var cursor    = offset
        var nameStart = line.count
        var nameEnd   = line.count
        for
        {
            let word = nextWord(line, cursor)
            if word.start == line.count
            {
                break
            }

            let named = nameStart != line.count
            let text  = line[word.start until word.end]
            cursor = word.end
            if result.parseOption(text, line, ref cursor)
            {
                continue
            }

            if named
            {
                nameEnd = word.end
            }
            else if text[0] == '"'
            {
                let quoted = line[word.start + 1 to]
                let length = Utf8.indexOf(quoted, '"')
                if length == Swag.U64.Max
                {
                    return {}
                }

                result.name = textOf(quoted[until length])
                cursor      = word.start + length + 2
            }
            else if text[0] == '-' and text.count > 1 and Latin1.isLetter(text[1])
            {
                // An unknown option takes the numbers that follow it.
                discard readNumbers(line, ref cursor, 3)
            }
            else if result.name.isEmpty()
            {
                nameStart = word.start
                nameEnd   = word.end
            }
        }

        if result.name.isEmpty()
        {
            result.name = textOf(line[nameStart until nameEnd])
        }

        // Apply the authored transform in OBJ's bottom-origin coordinates.
        result.transform.offset.y = 1 - result.transform.scale.y - result.transform.offset.y
        return result
    }

    // Reads the values of a known option, or returns false.
    private mtd parseOption(option, line: string, cursor: *u64)->bool
    {
        switch option
        {
        case "-clamp":
            .clamp = readWord(line, cursor) == "on"

        case "-imfchan":
            switch readWord(line, cursor)
            {
            case "r": .channel = .Red
            case "g": .channel = .Green
            case "b": .channel = .Blue
            case "m": .channel = .Alpha
            case "l": .channel = .Luminance
            default:  break
            }

        case "-s":
            let scale = readNumbers(line, cursor, 3)
            if scale.count > 0 and scale.values[0] != 0
            {
                .transform.scale.x = scale.values[0]
            }

            if scale.count > 1 and scale.values[1] != 0
            {
                .transform.scale.y = scale.values[1]
            }

        case "-o":
            let shift = readNumbers(line, cursor, 3)
            .transform.offset = {shift.values[0], shift.values[1]}

        case "-bm":
            let scale = readNumbers(line, cursor, 1)
            if scale.count > 0
            {
                .normalScale = scale.values[0]
            }

        case "-mm":
            discard readNumbers(line, cursor, 2)

        case "-t":
            discard readNumbers(line, cursor, 3)

        case "-boost", "-texres", "-blendu", "-blendv", "-cc", "-type", "-colorspace":
            discard readWord(line, cursor)

        default:
            return false
        }

        return true
    }

    // Returns the texture slot of a role that reads its image as it is stored.
    mtd const slot()->TextureSlot
    {
        switch .role
        {
        case .BaseColor:          return .BaseColor
        case .SpecularColor:      return .SpecularColor
        case .Emissive:           return .Emissive
        case .Opacity:            return .Opacity
        case .Sheen:              return .SheenColor
        case .Clearcoat:          return .Clearcoat
        case .ClearcoatRoughness: return .ClearcoatRoughness
        case .Normal, .Bump:      return .Normal
        default:                  return .MetallicRoughness
        }
    }
}

private func readWord(line: string, cursor: *u64)->string
{
    let word = nextWord(line, deref cursor)
    deref cursor = word.end
    return line[word.start until word.end]
}

// Reads up to `limit` numbers, at most three, and stops before the first word that is not one.
private func readNumbers(line: string, cursor: *u64, limit: u32)->struct {values: [3] f32, count: u32}
{
    var result: #returntype
    while result.count < limit
    {
        let word   = nextWord(line, deref cursor)
        let number = parseNumber(line[word.start until word.end])
        if not number.valid
        {
            break
        }

        result.values[result.count] = number.value
        result.count += 1
        deref cursor = word.end
    }

    return result
}
