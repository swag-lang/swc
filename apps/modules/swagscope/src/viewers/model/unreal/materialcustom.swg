#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors

private struct CustomMaterialInput
{
    name:   String
    source: [..] const u8 = []
}

private enum CustomTokenKind
{
    End
    Identifier
    Number
    Symbol
}

private struct CustomToken
{
    kind: CustomTokenKind
    text: string = ""
}

// Translate a straight-line expression body. Names and operations are resolved by
// the translator, so the generated Swag stage only contains typed graph operations.
private struct CustomMaterialBody
{
    graph:  *MaterialColorGraph
    frame:  *MaterialGraphScope
    source: string
    token:  CustomToken
    at:     u64
    depth:  u32
    inputs: Array!{CustomMaterialInput}
    values: HashTable!{String, MaterialGraphValue}
}

private func customDigit(ch: u8)->bool => ch >= '0' and ch <= '9'
private func customLetter(ch: u8)->bool => (ch >= 'A' and ch <= 'Z') or (ch >= 'a' and ch <= 'z') or ch == '_'

private func customChannel(lane: u8)->u32 fail
{
    switch lane
    {
    case 'x', 'r': return 0
    case 'y', 'g': return 1
    case 'z', 'b': return 2
    case 'w', 'a': return 3
    default: fail UnsupportedFormatError{"Invalid Unreal custom material swizzle."}
    }
}

private func customWidth(name: string)->u32
{
    switch name
    {
    case "float":  return 1
    case "float2": return 2
    case "float3": return 3
    case "float4": return 4
    default:       return 0
    }
}

private impl CustomMaterialBody
{
    mtd const peek(offset = 0_u64)->u8 => .at + offset < .source.count ? .source[.at + offset] : 0

    mtd advance() fail
    {
        for
        {
            let ch = .peek()
            if ch == ' ' or ch == '\r' or ch == '\n' or ch == '\t'
            {
                .at += 1
            }
            else if ch == '/' and .peek(1) == '/'
            {
                .at += 2
                while .peek() and .peek() != '\n'
                {
                    .at += 1
                }
            }
            else if ch == '/' and .peek(1) == '*'
            {
                .at += 2
                while .peek() and not (.peek() == '*' and .peek(1) == '/')
                {
                    .at += 1
                }
                if not .peek()
                {
                    fail InvalidFormatError{"Unterminated comment in Unreal custom material."}
                }
                .at += 2
            }
            else
            {
                break
            }
        }

        let start = .at
        let ch = .peek()
        var kind = CustomTokenKind.Symbol
        if start == .source.count
        {
            .token = {}
            return
        }
        if customLetter(ch)
        {
            kind = .Identifier
            while customLetter(.peek()) or customDigit(.peek())
            {
                .at += 1
            }
        }
        else if customDigit(ch) or (ch == '.' and customDigit(.peek(1)))
        {
            kind = .Number
            while customDigit(.peek())
            {
                .at += 1
            }
            if .peek() == '.'
            {
                .at += 1
                while customDigit(.peek())
                {
                    .at += 1
                }
            }
            if .peek() == 'e' or .peek() == 'E'
            {
                .at += 1
                if .peek() == '+' or .peek() == '-'
                {
                    .at += 1
                }
                while customDigit(.peek())
                {
                    .at += 1
                }
            }
        }
        else
        {
            .at += 1
        }

        .token = {kind, .source[start until .at]}
    }

    mtd take(text: string)->bool fail
    {
        if .token.text != text
        {
            return false
        }
        try .advance()
        return true
    }

    mtd require(text: string) fail
    {
        if not (try .take(text))
        {
            fail UnsupportedFormatError{"Unsupported Unreal custom material syntax."}
        }
    }

    mtd identifier()->string fail
    {
        if .token.kind != .Identifier
        {
            fail UnsupportedFormatError{"Expected an identifier in Unreal custom material."}
        }
        let result = .token.text
        try .advance()
        return result
    }

    mtd const input(name: string)->[..] const u8
    {
        for ref binding in .inputs where binding.name == name
        {
            return binding.source
        }
        return []
    }

    mtd value(name: string)->MaterialGraphValue fail
    {
        if let prior = .values.tryFind(name)
        {
            return prior.value
        }
        let link = .input(name)
        let result = try .graph.lower(.frame, link, .depth + 1)
        if not result.id
        {
            fail UnsupportedFormatError{"Unreal custom material input is unavailable."}
        }
        discard .values.add(String.from(name), result)
        return result
    }

    mtd expression(precedence, nesting: u32)->MaterialGraphValue fail
    {
        if nesting >= 40 or .graph.count >= 4096
        {
            fail UnsupportedFormatError{"Unreal custom material exceeds the expression limit."}
        }
        var result = try .operand(nesting + 1)
        for
        {
            let symbol = .token.text
            var priority: u32
            switch symbol
            {
            case "+", "-": priority = 1
            case "*", "/", "%": priority = 2
            default: break
            }
            if priority <= precedence
            {
                return result
            }

            try .advance()
            let right = try .expression(priority, nesting + 1)
            if symbol == "%"
            {
                result = .graph.apply("(@0 - @1 * Swag.trunc(@0 / @1))", [result, right])
            }
            else
            {
                result = .graph.apply(Format.toString("(@0 % @1)", symbol), [result, right])
            }
        }
    }

    mtd operand(nesting: u32)->MaterialGraphValue fail
    {
        if nesting >= 40
        {
            fail UnsupportedFormatError{"Unreal custom material exceeds the expression limit."}
        }
        if try .take("-")
        {
            return .graph.apply("-@0", [try .operand(nesting + 1)])
        }
        if try .take("+")
        {
            return try .operand(nesting + 1)
        }

        var result: MaterialGraphValue
        if try .take("(")
        {
            result = try .expression(0, nesting + 1)
            try .require(")")
        }
        else if .token.kind == .Number
        {
            let value = try StrConv.toF32(.token.text)
            if not Math.isFinite(value)
            {
                fail InvalidFormatError{"Nonfinite Unreal custom material literal."}
            }
            try .advance()
            result = .graph.constant({value, value, value, value})
        }
        else
        {
            let name = try .identifier()
            if try .take("(")
            {
                result = try .call(name, nesting + 1)
            }
            else
            {
                result = try .value(name)
            }
        }

        while try .take(".")
        {
            let field = try .identifier()
            if not field.count or field.count > 4
            {
                fail UnsupportedFormatError{"Invalid Unreal custom material swizzle."}
            }
            var lanes: [4] String
            var count: u32
            for lane in cast([..] const u8, field)
            {
                let index = try customChannel(lane)
                if index >= result.components
                {
                    fail UnsupportedFormatError{"Unreal custom material swizzle exceeds its input width."}
                }
                lanes[count] = Format.toString("@0[%]", index)
                count += 1
            }
            if count == 1
            {
                result = .graph.apply(Format.toString("splat4(%)", lanes[0]), [result], 1)
            }
            else
            {
                result = .graph.apply(customLanes(lanes, count), [result], count)
            }
        }
        return result
    }

    mtd call(name: string, nesting: u32)->MaterialGraphValue fail
    {
        if name == "Texture2DSample"
        {
            let textureName = try .identifier()
            try .require(",")
            let sampler = try .identifier()
            try .require(",")
            let uv = try .expression(0, nesting + 1)
            try .require(")")
            return try .sample(textureName, sampler, uv)
        }

        var args: Array!{MaterialGraphValue}
        if not (try .take(")"))
        {
            for
            {
                if args.count >= 4
                {
                    fail UnsupportedFormatError{"Unreal custom material intrinsic has too many arguments."}
                }
                args.add(try .expression(0, nesting + 1))
                if not (try .take(","))
                {
                    break
                }
            }
            try .require(")")
        }

        let width = customWidth(name)
        if width
        {
            return try .construct(width, args.toSlice())
        }
        return try .intrinsic(name, args.toSlice())
    }

    mtd construct(width: u32, args: [..] const MaterialGraphValue)->MaterialGraphValue fail
    {
        if args.count == 1 and (args[0].components == 1 or args[0].components == width)
        {
            var result = args[0]
            result.components = width
            return result
        }
        var lanes: [4] String
        var count: u32
        for arg, index in args
        {
            for lane in arg.components
            {
                if count >= width
                {
                    fail UnsupportedFormatError{"Invalid Unreal custom material vector constructor."}
                }
                lanes[count] = Format.toString("@%[%]", index, lane)
                count += 1
            }
        }
        if count != width
        {
            fail UnsupportedFormatError{"Invalid Unreal custom material vector constructor."}
        }
        return .graph.apply(customLanes(lanes, count), args, width)
    }

    mtd intrinsic(name: string, args: [..] const MaterialGraphValue)->MaterialGraphValue fail
    {
        if args.count == 1
        {
            let value = args[0]
            switch name
            {
            case "abs", "sin", "cos", "floor", "round", "sqrt", "exp", "exp2", "log2":
                return .graph.apply(Format.toString("Swag.%(@0)", name), args)
            case "frac": return .graph.apply("(@0 - Swag.floor(@0))", args)
            case "saturate": return .graph.apply("clamp(@0, splat4(0), splat4(1))", args)
            case "length", "normalize":
                let size = .length(value)
                return name == "length" ? size : .graph.apply("(@0 / @1)", [value, size])
            case "fwidth", "ddx", "ddy":
                if value.variation == .Fragment
                {
                    fail UnsupportedFormatError{"Unreal custom material needs a fragment derivative."}
                }
                if value.variation != .Projected
                {
                    return .graph.constant({}, value.components)
                }
                let x = Format.toString("(x% - v%)", value.id, value.id)
                let y = Format.toString("(y% - v%)", value.id, value.id)
                let code = name == "ddx" ? x : name == "ddy" ? y : Format.toString("Swag.abs(%) + Swag.abs(%)", x, y)
                return .graph.emit(code, .Fragment, value.components)
            default: break
            }
        }
        else if args.count == 2
        {
            switch name
            {
            case "min", "max", "pow", "atan2":
                return .graph.apply(Format.toString("Swag.%(@0, @1)", name), args)
            case "fmod": return .graph.apply("(@0 - @1 * Swag.trunc(@0 / @1))", args)
            case "dot":
                let width = Math.max(args[0].components, args[1].components)
                if width == 1
                {
                    return .graph.apply("(@0 * @1)", args, 1)
                }
                let lanes = "xyzw"[until width]
                return .graph.apply(Format.toString("splat4(Swag.vecDot(@0.%, @1.%))", lanes, lanes), args, 1)
            default: break
            }
        }
        else if args.count == 3
        {
            switch name
            {
            case "lerp": return .graph.apply("(@0 + (@1 - @0) * @2)", args)
            case "clamp": return .graph.apply("clamp(@0, @1, @2)", args)
            case "smoothstep":
                let t = .graph.apply("clamp((@2 - @0) / (@1 - @0), splat4(0), splat4(1))", args)
                return .graph.apply("(@0 * @0 * (splat4(3) - splat4(2) * @0))", [t])
            default: break
            }
        }
        fail UnsupportedFormatError{"Unsupported Unreal custom material intrinsic."}
    }

    mtd length(value: MaterialGraphValue)->MaterialGraphValue
    {
        if value.components == 1
        {
            return .graph.apply("Swag.abs(@0)", [value], 1)
        }
        let lanes = "xyzw"[until value.components]
        return .graph.apply(Format.toString("splat4(Swag.sqrt(Swag.vecDot(@0.%, @0.%)))", lanes, lanes), [value], 1)
    }

    mtd sample(textureName, sampler: string, uv: MaterialGraphValue)->MaterialGraphValue fail
    {
        let package = .frame.package
        let expression = landscapeExpression(package, .input(textureName))
        if not expression or sampler != Format.toString("%Sampler", textureName) or uv.components != 2 or uv.variation == .Fragment
        {
            fail UnsupportedFormatError{"Unsupported Unreal custom material texture sample."}
        }
        let object = package.exports[expression - 1]
        let kind = package.className(object)
        if kind != "MaterialExpressionTextureObject" and kind != "MaterialExpressionTextureObjectParameter"
        {
            fail UnsupportedFormatError{"Unreal custom material sample needs a texture object."}
        }
        let type = try materialGraphName(package, object, "SamplerType")
        let color = type.isEmpty() or type == "SAMPLERTYPE_Color"
        if not color and type != "SAMPLERTYPE_Masks" and type != "SAMPLERTYPE_LinearColor"
        {
            fail UnsupportedFormatError{"Unsupported Unreal custom material sampler type."}
        }
        let texture = try readTextureObject(package, object, .graph.parameters)
        if not texture.present
        {
            fail UnsupportedFormatError{"Unreal custom material texture is unavailable."}
        }
        let map = .graph.textureMap(texture.texture, color)
        if not map.count
        {
            fail UnsupportedFormatError{"Unreal custom material exceeds the shader texture bindings."}
        }
        return .graph.sampleTexture(map, uv, 5)
    }

    mtd assign(name: string, value: MaterialGraphValue) fail
    {
        var component = Swag.U32.Max
        if try .take(".")
        {
            let field = try .identifier()
            if field.count != 1
            {
                fail UnsupportedFormatError{"Unreal custom material assignment needs a single vector component."}
            }
            component = try customChannel(field[0])
            if component >= value.components
            {
                fail UnsupportedFormatError{"Unreal custom material assignment exceeds its input width."}
            }
        }

        let op = .token.text
        if op == "+" or op == "-" or op == "*" or op == "/"
        {
            try .advance()
        }
        else if op != "="
        {
            fail UnsupportedFormatError{"Unsupported Unreal custom material assignment."}
        }
        try .require("=")
        let source = try .expression(0, 0)
        let width = component == Swag.U32.Max ? value.components : 1_u32
        var result = try .convert(source, width)
        if op != "="
        {
            let left = component == Swag.U32.Max ? value :
                       .graph.apply(Format.toString("splat4(@0[%])", component), [value], 1)
            result = .graph.apply(Format.toString("(@0 % @1)", op), [left, result], width)
        }
        if component != Swag.U32.Max
        {
            var lanes: [4] String
            for lane in value.components
            {
                lanes[lane] = lane == component ? String.from("@1.x") : Format.toString("@0[%]", lane)
            }
            result = .graph.apply(customLanes(lanes, value.components), [value, result], value.components)
        }
        .graph.code += Format.toString("    discard v%\n", result.id)
        .values[String.from(name)] = result
        try .require(";")
    }

    mtd lower(width: u32)->MaterialGraphValue fail
    {
        try .advance()
        while .token.kind == .Identifier and .token.text != "return"
        {
            let name = .token.text
            let localWidth = customWidth(name)
            if localWidth
            {
                let type = .token
                let at = .at
                try .advance()
                if .token.kind != .Identifier
                {
                    .token = type
                    .at = at
                    break
                }
                let localName = try .identifier()
                if .values.contains(localName) or .input(localName).count
                {
                    fail UnsupportedFormatError{"Duplicate Unreal custom material local."}
                }
                try .require("=")
                let value = try .expression(0, 0)
                let local = try .convert(value, localWidth)
                .graph.code += Format.toString("    discard v%\n", local.id)
                try .require(";")
                discard .values.add(String.from(localName), local)
            }
            else if let local = .values.tryFind(name)
            {
                let value = local.value
                try .advance()
                try .assign(name, value)
            }
            else
            {
                break
            }
        }
        discard try .take("return")
        let result = try .expression(0, 0)
        discard try .take(";")
        if .token.kind != .End
        {
            fail UnsupportedFormatError{"Unsupported statements in Unreal custom material."}
        }
        return try .convert(result, width)
    }

    mtd convert(value: MaterialGraphValue, width: u32)->MaterialGraphValue fail
    {
        if not value.id or (value.components < width and value.components != 1)
        {
            fail UnsupportedFormatError{"Unsupported Unreal custom material value conversion."}
        }
        if width == 1 and value.components > 1
        {
            return .graph.apply("splat4(@0.x)", [value], 1)
        }
        var result = value
        result.components = width
        return result
    }
}

private func customLanes(values: [4] String, count: u32)->String
{
    var result = String.from("[")
    for i in 4
    {
        if i
        {
            result += ", "
        }
        result += i < count ? values[i].toString() : "0.0_f32"
    }
    result += "]"
    return #move result
}

func lowerCustomMaterial(graph: *MaterialColorGraph, frame: *MaterialGraphScope, object: ObjectExport, depth: u32)->MaterialGraphValue fail
{
    let package = frame.package
    var code = Archive{bytes: try landscapeExpressionProperty(package, object, "Code")}
    let source = try code.text()
    if source.isEmpty() or source.count > 8192
    {
        return {}
    }
    for field in ["AdditionalOutputs", "AdditionalDefines", "IncludeFilePaths"]
    {
        let value = try landscapeExpressionProperty(package, object, field)
        if value.count >= 4 and Math.readLittleEndian!{u32}(value, 0) != 0
        {
            return {}
        }
    }

    let type = try materialGraphName(package, object, "OutputType")
    var width: u32
    switch type.toString()
    {
    case "CMOT_Float1": width = 1
    case "CMOT_Float2": width = 2
    case "", "CMOT_Float3": width = 3
    case "CMOT_Float4": width = 4
    default: return {}
    }
    var parser = CustomMaterialBody{graph: graph, frame: frame, source: source, depth: depth}
    var reader = Archive{bytes: try landscapeExpressionProperty(package, object, "Inputs")}
    if reader.bytes.count
    {
        for _ in (try package.beginStructArray(ref reader, 32))
        {
            var entry: CustomMaterialInput
            var property: Property
            while try package.readProperty(ref reader, ref property)
            {
                switch package.name(property.nameIndex)
                {
                case "InputName":
                    var value = Archive{bytes: property.data}
                    entry.name = try package.readNumberedName(ref value)
                case "Input": entry.source = property.data
                default: break
                }
            }
            parser.inputs.add(#move entry)
        }
    }

    let result = catch parser.lower(width)
    {
        try checkCancellation()
        return {}
    }
    graph.specialized = graph.specialized or result.id != 0
    return result
}
