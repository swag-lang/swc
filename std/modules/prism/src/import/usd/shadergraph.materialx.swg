#global namespace Usd

using Core, Core.Math

impl ShaderGraph
{
    // Evaluates output `output` of the MaterialX node `prim`, whose identifier without its `ND_`
    // prefix is `node`: images, constants, and the arithmetic that stays one texture read.
    mtd evaluateMaterialX(prim: u32, node, output: string, depth: u32)->Signal
    {
        func isKind(node, kind: string)->bool
        {
            return Utf8.startsWith(node, kind) and (node.count == kind.count or node[kind.count] == '_')
        }

        if isKind(node, "image") or isKind(node, "tiledimage") or Utf8.startsWith(node, "gltf_")
        {
            return .evaluateImage(prim, node, output, depth)
        }

        if isKind(node, "geompropvalue")
        {
            return .evaluatePrimvar(prim, .inputText(prim, "geomprop", ""), "default", depth)
        }

        if isKind(node, "constant")
        {
            return .evaluate(prim, "inputs:value", depth)
        }

        if isKind(node, "dot") or isKind(node, "convert") or isKind(node, "normalize")
        {
            return .evaluate(prim, "inputs:in", depth)
        }

        if isKind(node, "swizzle") or isKind(node, "extract") or Utf8.startsWith(node, "separate")
        {
            let source = .evaluate(prim, "inputs:in", depth)
            return source.component(.extractedComponent(prim, node, output))
        }

        if isKind(node, "normalmap")
        {
            let scale = cast(f32, .inputNumber(prim, "scale", 1))
            let texel = .evaluate(prim, "inputs:in", depth)
            return texel.mapped([2 * scale, 2 * scale, 2, 1], [-scale, -scale, -1, 0])
        }

        if isKind(node, "multiply") or
           isKind(node, "add") or
           isKind(node, "subtract") or
           isKind(node, "divide")
        {
            let first  = .evaluate(prim, "inputs:in1", depth)
            let second = .evaluate(prim, "inputs:in2", depth)
            return .combine(node, first, second)
        }

        if isKind(node, "invert")
        {
            let amount = cast(f32, .inputNumber(prim, "amount", 1))
            let source = .evaluate(prim, "inputs:in", depth)
            return source.mapped([-1, -1, -1, -1], [amount, amount, amount, amount])
        }

        // An opacity compared with a constant is the one of a masked surface.
        if isKind(node, "ifgreatereq") and
           .inputNumber(prim, "in1", 0) == 1 and
           .inputNumber(prim, "in2", 0) == 0
        {
            .cutoff = cast(f32, .inputNumber(prim, "value2", 0))
            return .evaluate(prim, "inputs:value1", depth)
        }

        if Utf8.startsWith(node, "combine")
        {
            return .evaluateCombine(prim, depth)
        }

        .ignore(Format.toString("ND_%", node))
        return {}
    }

    // Returns `color` multiplied by the scalar `weight`.
    mtd weighted(weight, color: Signal)->Signal
        where ends .unknown
    {
        // A constant weight of zero hides whatever texture the color reads. An animated one shows
        // it later.
        let isHidden = not weight.isTextured() and weight.offset[0] == 0
        if isHidden and not (color.isTextured() and .isMoving())
        {
            return {}
        }

        return .combine("multiply", weight, color)
    }

    // Applies the arithmetic node `node` to two inputs, one of which at least is constant.
    mtd combine(node: string, first, second: Signal)->Signal
        where ends .unknown
    {
        if first.isTextured() and second.isTextured()
        {
            if .factors and not .other.isAuthored and Utf8.startsWith(node, "multiply")
            {
                .other = second
                return first
            }

            .ignore(Format.toString("ND_% of two textures", node))
            return first
        }

        if Utf8.startsWith(node, "multiply")
        {
            let isScaled = second.isTextured()
            let source   = isScaled ? second : first
            let factor   = isScaled ? first : second
            return source.mapped(factor.offset, [0, 0, 0, 0])
        }

        if Utf8.startsWith(node, "add")
        {
            let isAdded = second.isTextured()
            let source  = isAdded ? second : first
            let added   = isAdded ? first : second
            return added.isAuthored ? source.mapped([1, 1, 1, 1], added.offset) : source
        }

        if Utf8.startsWith(node, "subtract")
        {
            if second.isTextured()
            {
                return second.mapped([-1, -1, -1, -1], first.offset)
            }

            let taken = second.offset
            return second.isAuthored ? first.mapped([1, 1, 1, 1], [-taken[0], -taken[1], -taken[2], -taken[3]]) : first
        }

        // A quotient by a texture is not one texture read.
        if second.isTextured()
        {
            .ignore(Format.toString("ND_% by a texture", node))
            return first
        }

        var inverse: [4] f32 = [1, 1, 1, 1]
        for value, i in second.offset where value != 0
        {
            inverse[i] = 1 / value
        }

        return first.mapped(inverse, [0, 0, 0, 0])
    }

    // Returns the component of its input that an extraction node gives.
    private mtd extractedComponent(prim: u32, node, output: string)->u32
    {
        var name = output
        if Utf8.startsWith(node, "extract")
        {
            return cast(u32, Math.clamp(.inputNumber(prim, "index", 0), 0.0, 3.0))
        }

        if Utf8.startsWith(node, "swizzle")
        {
            name = .inputText(prim, "channels", "r")
        }
        else if Utf8.startsWith(name, "out") and name.count > 3
        {
            name = name[3 to]
        }

        switch name.count ? name[0] : 'r'
        {
        case 'g', 'y': return 1
        case 'b', 'z': return 2
        case 'a', 'w': return 3
        default:       return 0
        }
    }

    // Joins scalars into a color or a vector, constants or channels of one texture.
    private mtd evaluateCombine(prim: u32, depth: u32)->Signal
    {
        var result = Signal{offset: [0, 0, 0, 1]}
        for i in 4
        {
            let part = .evaluate(prim, Format.toString("inputs:in%", i + 1), depth)
            if not part.isAuthored
            {
                continue
            }

            result.isAuthored = true
            if part.isTextured()
            {
                if result.isTextured() and .reads[result.read].path != .reads[part.read].path
                {
                    .ignore("ND_combine of two textures")
                    continue
                }

                result.read        = part.read
                result.channels[i] = part.channels[0]
                result.scale[i]    = part.scale[0]
            }

            result.offset[i] = part.offset[0]
        }

        return result
    }

    private mtd evaluateImage(prim: u32, node, output: string, depth: u32)->Signal
    {
        let isGltf = Utf8.startsWith(node, "gltf_")
        var read: TextureRead
        read.path       = .inputText(prim, "file", "")
        read.colorSpace = .colorSpaceOf(prim, "auto")
        read.wrapS      = wrapOf(.inputText(prim, "uaddressmode", ""))
        read.wrapT      = wrapOf(.inputText(prim, "vaddressmode", ""))
        if isGltf
        {
            read.coordinates = .placeCoordinates(prim, "texcoord", true, depth)
        }
        else
        {
            read.coordinates = .coordinatesOf(prim, "texcoord", depth)
        }

        if Utf8.startsWith(node, "tiledimage")
        {
            let tiling = CoordinateMap{uu: .inputNumber(prim, "uvtiling", 1, 0),
                                       vv: .inputNumber(prim, "uvtiling", 1, 1),
                                       u0: -.inputNumber(prim, "uvoffset", 0, 0),
                                       v0: -.inputNumber(prim, "uvoffset", 0, 1)}
            read.coordinates = tiling.after(read.coordinates)
        }

        let fallback = .evaluate(prim, "inputs:default", depth)
        read.hasFallback = fallback.isAuthored and not fallback.isTextured()
        read.fallback    = fallback.offset
        let texel = .addRead(read)
        if Utf8.startsWith(node, "gltf_normalmap")
        {
            return texel.mapped([2, 2, 2, 1], [-1, -1, -1, 0])
        }

        if Utf8.startsWith(node, "gltf_iridescence_thickness")
        {
            let thinnest = cast(f32, .inputNumber(prim, "thicknessMin", 100))
            let range    = cast(f32, .inputNumber(prim, "thicknessMax", 400)) - thinnest
            return texel.component(1).mapped([range, range, range, range], [thinnest, thinnest, thinnest, thinnest])
        }

        let channel = output == "outa" ? texel.component(3) : isSingleFloat(node) ? texel.component(0) : texel
        if not isGltf
        {
            return channel
        }

        let factorName = Utf8.startsWith(node, "gltf_colorimage") ? "inputs:color" : "inputs:factor"
        let factor     = .evaluate(prim, factorName, depth)
        if not factor.isAuthored or factor.isTextured()
        {
            return channel
        }

        return channel.mapped(output == "outa" ? factor.component(3).offset : factor.offset, [0, 0, 0, 0])
    }
}

private func isSingleFloat(node: string)->bool => Utf8.endsWith(node, "_float") or Utf8.indexOf(node, "_float_") != Swag.U64.Max
