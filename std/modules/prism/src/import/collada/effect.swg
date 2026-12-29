#global #[Swag.StrictSafety]
#global namespace Collada

using Core, Core.Math, Prism.Usd

// What a color of an effect holds: a color, or a texture that replaces it.
struct EffectColor
{
    isPresent: bool
    value:     Vector4 = {0, 0, 0, 1}
    texture:   u32     = NoElement     // `texture` element, or `NoElement` for a color.
}

// The kind of surface an effect describes.
enum EffectModel
{
    Constant
    Lambert
    Phong
    Blinn
}

// The surface of a material: the common profile of its effect, with the parameters it sets.
struct Effect
{
    model:             EffectModel
    emission:          EffectColor
    diffuse:           EffectColor
    specular:          EffectColor
    transparent:       EffectColor
    reflective:        EffectColor
    shininess:         f32    = -1     // Negative when the effect gives none.
    transparency:      f32    = 1
    indexOfRefraction: f32
    opacityMode:       string = ""            // How `transparent` covers the background.
    bump:              u32    = NoElement     // `texture` element of a bump or normal map.
    isNormalMap:       bool
    isDoubleSided:     bool
    element:           u32    = NoElement     // `effect`, or `NoElement` for a material without one.
}

// Where a texture comes from, and how it repeats.
struct TextureSource
{
    image: u32 = NoElement     // `image` element.
    wrapS: TextureWrap
    wrapT: TextureWrap
}

impl Effect
{
    // Reads the effect of the `material` element.
    func read(document: *const Document, material: u32)->Effect fail
    {
        var result: #returntype
        let instance = document.child(material, "instance_effect")
        if instance == NoElement
        {
            return result
        }

        result.element = document.target(instance, "url", "effect")
        let profile   = result.element == NoElement ? NoElement : document.child(result.element, "profile_COMMON")
        let technique = document.child(profile, "technique")
        if technique == NoElement
        {
            return result
        }

        var surface = NoElement
        for child in document.children(technique)
        {
            switch document.name(child)
            {
            case "constant":
                result.model = .Constant
                surface      = child

            case "lambert":
                result.model = .Lambert
                surface      = child

            case "phong":
                result.model = .Phong
                surface      = child

            case "blinn":
                result.model = .Blinn
                surface      = child

            default:
                break
            }
        }

        let reader = EffectReader{document, instance, result.element, profile, technique}
        for child in document.children(surface)
        {
            switch document.name(child)
            {
            case "emission":
                result.emission = try reader.color(child)

            case "diffuse":
                result.diffuse = try reader.color(child)

            case "specular":
                result.specular = try reader.color(child)

            case "reflective":
                result.reflective = try reader.color(child)

            case "shininess":
                result.shininess = Math.max(try reader.number(child, 0), 0)

            case "transparency":
                result.transparency = try reader.number(child, 1)

            case "index_of_refraction":
                result.indexOfRefraction = try reader.number(child, 0)

            case "transparent":
                result.transparent = try reader.color(child)
                result.opacityMode = document.attribute(child, "opaque")

            default:
                break
            }
        }

        // Exporters agree on the names of two extensions, which each puts under its own profile and at its
        // own level.
        for owner in [technique, profile, result.element, material]
        {
            for extra in document.children(owner, "extra")
            {
                for extension in document.children(extra, "technique")
                {
                    let bump = document.child(extension, "bump")
                    if bump != NoElement and result.bump == NoElement
                    {
                        result.bump        = document.child(bump, "texture")
                        result.isNormalMap = document.attribute(bump, "bumptype") == "NORMALMAP"
                    }

                    let sides = document.child(extension, "double_sided")
                    result.isDoubleSided = result.isDoubleSided or
                                           document.content(sides) == "1" or
                                           document.content(sides) == "true"
                }
            }
        }

        return result
    }

    // Returns the opacity of the surface, apart from the texture of `transparent`.
    //
    // `A_ONE`, the default, reads an opacity in the alpha of the color, and `RGB_ZERO` a transparency
    // in its luminance. Exporters disagree on the direction: many give an opaque surface what makes
    // it disappear. A still surface that shows nothing is drawn opaque.
    mtd const opacity(isMapped, isMoving: bool)->f32
    {
        if not .transparent.isPresent and .transparency == 1
        {
            return 1
        }

        let color     = .transparent.value
        let luminance = color.x * 0.212671 + color.y * 0.715160 + color.z * 0.072169
        var result: f32
        switch .opacityMode
        {
        case "RGB_ZERO": result = isMapped ? 1 : 1 - luminance * .transparency
        case "RGB_ONE":  result = (isMapped or not .transparent.isPresent ? 1 : luminance) * .transparency
        case "A_ZERO":   result = isMapped ? 1 : 1 - color.w * .transparency
        default:         result = (isMapped or not .transparent.isPresent ? 1 : color.w) * .transparency
        }

        let clamped = Math.saturate(result)
        return clamped > 0 or isMoving ? clamped : 1
    }
}

// Follows the parameters of an effect. The ones that the material sets hide those of the effect.
struct EffectReader
{
    #[Swag.View]
    document:  *const Document
    instance:  u32
    effect:    u32
    profile:   u32
    technique: u32
}

impl EffectReader
{
    // Returns the element that gives the parameter `name` its value, or `NoElement`.
    private mtd const parameter(name: string)->u32
    {
        let document = .document
        for child in document.children(.instance, "setparam") where document.attribute(child, "ref") == name
        {
            return child
        }

        for owner in [.technique, .profile, .effect]
        {
            for child in document.children(owner, "newparam") where document.attribute(child, "sid") == name
            {
                return child
            }
        }

        return NoElement
    }

    private mtd const number(element: u32, fallback: f32)->f32 fail
    {
        let document = .document
        let direct   = document.child(element, "float")
        if direct != NoElement
        {
            return try document.number(direct, fallback)
        }

        let link = document.child(element, "param")
        if link == NoElement
        {
            return fallback
        }

        return try document.number(document.child(.parameter(document.attribute(link, "ref")), "float"), fallback)
    }

    private mtd const color(element: u32)->EffectColor fail
    {
        let document = .document
        var result: #returntype
        result.texture = document.child(element, "texture")
        if result.texture != NoElement
        {
            result.isPresent = true
            return result
        }

        var holder = document.child(element, "color")
        let link   = document.child(element, "param")
        if holder == NoElement and link != NoElement
        {
            let parameter = .parameter(document.attribute(link, "ref"))
            for name in ["float4", "float3", "color"] where holder == NoElement
            {
                holder = document.child(parameter, name)
            }
        }

        if holder == NoElement
        {
            return result
        }

        let values = try document.floats(holder)
        if values.count >= 3
        {
            result.isPresent = true
            result.value     = {values[0], values[1], values[2], values.count > 3 ? values[3] : 1}
        }

        return result
    }

    // Follows the sampler and the surface of the `texture` element to the image.
    mtd const textureSource(texture: u32)->TextureSource
    {
        let document = .document
        var result: #returntype
        let name     = document.attribute(texture, "texture")
        let sampler  = document.child(.parameter(name), "sampler2D")
        if sampler == NoElement
        {
            // Some exporters name the image itself.
            result.image = .imageNamed(name)
            return result
        }

        result.wrapS = wrapOf(document.content(document.child(sampler, "wrap_s")))
        result.wrapT = wrapOf(document.content(document.child(sampler, "wrap_t")))

        // Version 1.5 names the image in the sampler, and 1.4 through a surface.
        let instance = document.child(sampler, "instance_image")
        if instance != NoElement
        {
            result.image = .imageNamed(document.attribute(instance, "url"))
            return result
        }

        let source  = document.content(document.child(sampler, "source"))
        let surface = document.child(.parameter(source), "surface")
        result.image = .imageNamed(surface == NoElement ? source : document.content(document.child(surface, "init_from")))
        return result
    }

    private mtd const imageNamed(name: string)->u32
    {
        let result = .document.find(name)
        return result != NoElement and .document.name(result) == "image" ? result : NoElement
    }
}

private func wrapOf(name: string)->TextureWrap
{
    switch name
    {
    case "CLAMP", "BORDER", "NONE": return .ClampToEdge
    case "MIRROR", "MIRROR_ONCE":   return .MirroredRepeat
    default: return .Repeat
    }
}
