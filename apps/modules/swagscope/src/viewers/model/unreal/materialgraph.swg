#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors

// A graph value either has geometric gradients, is uniform, or depends on
// fragment data for which this translator cannot supply sample gradients.
enum MaterialGraphVariation
{
    Uniform
    Object
    Projected
    Fragment
}

enum MaterialGraphFormat
{
    Float
    Unsigned
}

// Distance to the nearest surface where no distance field gives it, in Unreal units.
private const FarthestSurface = 100000_f32

struct MaterialGraphValue
{
    id:        u32
    components: u32 = 4
    variation: MaterialGraphVariation
    format:    MaterialGraphFormat
    limit:     f32 = -1     // Absolute component bound for vertex culling, negative when unknown.
    scalar:    f32
    fixed:     bool
    gradient:  u32          // Projected coordinates that a texture moves, zero for none.
}

impl MaterialGraphValue
{
    mtd const bounded(limit: f32)->MaterialGraphValue
    {
        var result: MaterialGraphValue = deref me
        result.limit = limit
        return result
    }

    mtd const known(value: Vector4)->MaterialGraphValue
    {
        var result: MaterialGraphValue = deref me
        result.fixed = .components == 1
        result.scalar = value.x
        result.limit = Math.max(Math.max(Math.abs(value.x), Math.abs(value.y)), Math.max(Math.abs(value.z), Math.abs(value.w)))
        return result
    }
}

struct MaterialGraphScope
{
    source:  maybe *const Package
    output:  HashTable!{u64, MaterialGraphValue}
    parent:  maybe *MaterialGraphScope
    call:    ObjectExport
    calls:   HashTable!{u64, *MaterialGraphScope}     // By the offset of each call, so that its outputs share their values.
}

impl MaterialGraphScope
{
    mtd const package()->*const Package => unwrap .source
}

private struct MaterialGraphFunction
{
    path:    String
    package: Package
}

// One value of the program of a material. Its number is its place in the graph, from one.
struct MaterialGraphStatement
{
    expression: String
    x, y:       String          // The value at the other pixels of the quad, empty for a value without projected gradients.
    format:     MaterialGraphFormat
    inputs:     Array!{u32}     // The values that it reads.
    isTexture:  bool            // Reads a texture, which costs more than all the arithmetic around it.
    base, layer, weight: u32    // The values that a blend mixes, zero for any other statement.
}

struct MaterialColorGraph
{
    mounts:     *ProjectMounts
    parameters: *MaterialParameters
    statements: Array!{MaterialGraphStatement}
    textures:   Array!{MaterialShaderTexture}
    blockedNode: String
    uniforms:   Array!{MaterialCollectionParameter}
    visits:     u32
    values:     HashTable!{String, MaterialGraphValue}     // By expression: the layers and the outputs of a material read the same textures the same way.
    specialized: bool
    missingDistanceField: bool
    scopes:     List!{MaterialGraphScope}     // Lists keep their items in place.
    functions:  List!{MaterialGraphFunction}
    displaced: bool     // The material moves its vertices, so positions with and without the offset differ.
}

private func materialGraphExpression(pattern: string, inputs: [..] const MaterialGraphValue, component: string)->String
{
    var result = String.from(pattern)
    for input, index in inputs
    {
        let variable = input.variation == .Projected ? component : "v"
        var name = String.from(variable)
        name += Format.toString("%", input.id)
        result.replace(Format.toString("@%", index), name)
    }

    return #move result
}

impl MaterialColorGraph
{
    mtd emit(expression: string, variation = MaterialGraphVariation.Uniform, components = 4_u32,
             format = MaterialGraphFormat.Float)->MaterialGraphValue
    {
        var result = MaterialGraphValue{variation: variation, components: components, format: format}
        if let known = .values.tryFind(expression)
        {
            if known.value.format == format
            {
                result.id = known.value.id
                return result
            }
        }

        .statements.add({expression: String.from(expression), format: format})
        result.id = cast(u32, .statements.count)
        .values[String.from(expression)] = result
        return result
    }

    // Forgets the statements added after the first `count`.
    mtd rewind(count: u64)
    {
        .statements.resize(count)
        var dropped: Array!{String}
        for ref expression, value in .values where value.id > count
        {
            dropped.add(expression)
        }

        for expression in dropped
        {
            discard .values.remove(expression)
        }
    }

    mtd emitProjected(center, x, y: string, components: u32, format = MaterialGraphFormat.Float)->MaterialGraphValue
    {
        let count = .statements.count
        let value = .emit(center, .Projected, components, format)
        if value.id > count
        {
            .statements.backPtr().x = String.from(x)
            .statements.backPtr().y = String.from(y)
        }

        return value
    }

    mtd apply(pattern: string, inputs: [..] const MaterialGraphValue, components = 0_u32,
              level = MaterialGraphVariation.Uniform, format = MaterialGraphFormat.Float)->MaterialGraphValue
    {
        var variation = level
        var width = components
        for input in inputs
        {
            if not input.id
            {
                return {}
            }

            if not components
            {
                width = Math.max(width, input.components)
            }

            if cast(u32, input.variation) > cast(u32, variation)
            {
                variation = input.variation
            }
        }

        let center = materialGraphExpression(pattern, inputs, "v")
        if variation == .Projected
        {
            let x = materialGraphExpression(pattern, inputs, "x")
            let y = materialGraphExpression(pattern, inputs, "y")
            let projected = .emitProjected(center, x, y, width, format)
            .connect(projected, inputs)
            return projected
        }

        var result = .emit(center, variation, width, format)
        .connect(result, inputs)
        if variation == .Fragment
        {
            for input in inputs where not result.gradient
            {
                result.gradient = input.variation == .Projected and input.components == 2 ? input.id : input.gradient
            }
        }
        return result
    }

    // Records what a statement reads.
    mtd connect(value: MaterialGraphValue, inputs: [..] const MaterialGraphValue)
    {
        let reads = ref .statements[value.id - 1].inputs
        for input in inputs where not reads.contains(input.id)
        {
            reads.add(input.id)
        }
    }

    // Mixes `layer` over `base`. The textures that only the layer reads are left alone where its weight is zero.
    mtd blend(base, layer, weight: MaterialGraphValue, components = 0_u32)->MaterialGraphValue
    {
        let result = .apply("(@0 + (@1 - @0) * @2)", [base, layer, weight], components)
        if result.id and result.variation != .Projected and layer.id != base.id and layer.id != weight.id
        {
            let statement = ref .statements[result.id - 1]
            statement.base   = base.id
            statement.layer  = layer.id
            statement.weight = weight.id
        }

        return result
    }

    mtd constant(value: Vector4, components = 1_u32)->MaterialGraphValue => .emit(materialConstant(value), components: components).known(value)

    // Keep shader expressions independent of where the material record places a parameter.
    mtd authoredValue(value: Vector4, components: u32)->MaterialGraphValue
    {
        for ref current, i in .uniforms where current.key.isEmpty() and current.value == value and current.components == components
        {
            return .emit(Format.toString("materialParameter%", i), components: components).known(value)
        }

        let index = .uniforms.count
        .uniforms.add({value: value, components: components})
        return .emit(Format.toString("materialParameter%", index), components: components).known(value)
    }

    mtd collectionValue(parameter: #move MaterialCollectionParameter)->MaterialGraphValue
    {
        for ref current, index in .uniforms where current.key == parameter.key
        {
            return .emit(Format.toString("materialParameter%", index), components: current.components)
        }

        let index = .uniforms.count
        let components = parameter.components
        .uniforms.add(#move parameter)
        return .emit(Format.toString("materialParameter%", index), components: components)
    }

    mtd operand(frame: *MaterialGraphScope, object: ObjectExport, field, fallback: string,
                defaultValue: f32, depth: u32)->MaterialGraphValue fail
    {
        let source = try landscapeExpressionProperty(frame.package(), object, field)
        if source.count >= 4 and Math.readLittleEndian!{s32}(source, 0)
        {
            return try .lower(frame, source, depth + 1)
        }

        let raw = try landscapeExpressionProperty(frame.package(), object, fallback)
        var reader = Archive{bytes: raw}
        let value = raw.count == 4 ? try finiteFloat(ref reader) : defaultValue
        return .constant({value, value, value, value})
    }

    mtd lower(frame: *MaterialGraphScope, input: [..] const u8, depth: u32)->MaterialGraphValue fail
    {
        if depth >= 64 or .visits >= 512 or input.count < 8
        {
            return {}
        }

        let expression = landscapeExpression(frame.package(), input)
        let output = Math.readLittleEndian!{u32}(input, 4)
        if not expression
        {
            return {}
        }

        let key = (cast(u64, expression) << 32) | output
        if let prior = frame.output.tryFind(key)
        {
            return prior.value
        }

        .visits += 1
        try checkCancellation()
        let object = frame.package().exports[expression - 1]
        let value = try .lowerExpression(frame, object, input, output, depth)
        if not value.id and .blockedNode.isEmpty()
        {
            .blockedNode = String.from(frame.package().className(object))
        }

        discard frame.output.add(key, value)
        return value
    }

    // Resolve only the requested channel. A bundle can feed several outputs
    // of the same expression, so its path is separate from the numeric cache.
    mtd attribute(frame: *MaterialGraphScope, input: [..] const u8, pin: SurfacePin, depth: u32)->MaterialGraphValue fail
    {
        let package = frame.package()
        let link = try expressionLink(package, input)
        let index = link.expression
        if not index or depth >= 64 or .visits >= 512
        {
            return {}
        }

        try checkCancellation()
        .visits += 1
        let object = package.exports[index - 1]
        let kind = package.className(object)
        let rule = PinRules[cast(u32, pin)]
        let output = link.output
        switch kind
        {
        case "MaterialExpressionStrataLegacyConversion", "MaterialExpressionSubstrateLegacyConversion", "MaterialExpressionMakeMaterialAttributes":
            let field = pin == .Subsurface and kind != "MaterialExpressionMakeMaterialAttributes" ? "SubSurfaceColor" : rule.field
            return try .lower(frame, try landscapeExpressionProperty(package, object, field), depth + 1)

        case "MaterialExpressionMaterialFunctionCall":
            return try .lowerCall(frame, object, output, depth, pin)

        case "MaterialExpressionFunctionInput":
            if let parent = frame.parent
            {
                let call = LandscapeCall{package: parent.package(), object: frame.call}
                return try .attribute(parent, try landscapeCallInput(ref call, try landscapeExpressionProperty(package, object, "Id")), pin, depth + 1)
            }

        case "MaterialExpressionSetMaterialAttributes":
            let inputs = try nativeElements(package, try landscapeExpressionProperty(package, object, "Inputs"))
            let types = try nativeElements(package, try landscapeExpressionProperty(package, object, "AttributeSetTypes"))
            if not inputs.count or inputs.size < 8 or (types.count and types.size < 4)
            {
                return {}
            }

            for i in Math.min(types.count, inputs.count - 1) where Math.readLittleEndian!{u32}(types.bytes, i * types.size) == rule.guid
            {
                let at = (i + 1) * inputs.size
                let source = inputs.bytes[at until at + inputs.size]
                if landscapeExpression(package, source)
                {
                    return try .lower(frame, source, depth + 1)
                }
            }

            return try .attribute(frame, inputs.bytes[until inputs.size], pin, depth + 1)

        case "MaterialExpressionGetMaterialAttributes":
            if not output
            {
                return try .attribute(frame, try landscapeExpressionProperty(package, object, "MaterialAttributes"), pin, depth + 1)
            }

        case "MaterialExpressionBlendMaterialAttributes":
            let first  = try .attribute(frame, try landscapeExpressionProperty(package, object, "A"), pin, depth + 1)
            let second = try .attribute(frame, try landscapeExpressionProperty(package, object, "B"), pin, depth + 1)
            if not .blockedNode.isEmpty() or (not first.id and not second.id)
            {
                return {}
            }

            let share = try .operand(frame, object, "Alpha", "ConstAlpha", 0.5, depth)
            return .blend(first.id ? first : .constant(rule.value, rule.width),
                          second.id ? second : .constant(rule.value, rule.width), share, rule.width)

        case "MaterialExpressionRayTracingQualitySwitch":
            return try .attribute(frame, try landscapeExpressionProperty(package, object, "Normal"), pin, depth + 1)

        case "MaterialExpressionStaticSwitchParameter":
            return try .attribute(frame, try landscapeSwitchInput(package, object, .parameters), pin, depth + 1)

        case "MaterialExpressionReroute", "MaterialExpressionNamedRerouteDeclaration", "MaterialExpressionNamedRerouteUsage":
            return try .attribute(frame, try landscapeRerouteInput(package, object, kind), pin, depth + 1)

        default: break
        }

        if .blockedNode.isEmpty()
        {
            .blockedNode = String.from(kind)
        }
        return {}
    }

    mtd lowerExpression(frame: *MaterialGraphScope, object: ObjectExport, input: [..] const u8,
                        output, depth: u32)->MaterialGraphValue fail
    {
        let package = frame.package()
        let kind = package.className(object)
        switch kind
        {
        case "MaterialExpressionBreakMaterialAttributes", "MaterialExpressionGetMaterialAttributes":
            let source = try landscapeExpressionProperty(package, object, "MaterialAttributes")
            let split = kind == "MaterialExpressionBreakMaterialAttributes"
            let types = try nativeElements(package, split ? [] : try landscapeExpressionProperty(package, object, "AttributeGetTypes"))
            for rule in PinRules
            {
                if split ? output == rule.output : output and output <= types.count and types.size >= 4 and
                   Math.readLittleEndian!{u32}(types.bytes, (output - 1) * types.size) == rule.guid
                {
                    return try .attribute(frame, source, rule.pin, depth + 1)
                }
            }

            return {}

        case "MaterialExpressionMaterialFunctionCall":
            return try .lowerCall(frame, object, output, depth)

        case "MaterialExpressionFunctionInput":
            if frame.parent
            {
                let call = LandscapeCall{package: frame.parent.package(), object: frame.call}
                let id = try landscapeExpressionProperty(package, object, "Id")
                let source = try landscapeCallInput(ref call, id)
                if landscapeExpression(call.package, source)
                {
                    return try .lower(frame.parent, source, depth + 1)
                }
                if try materialGraphBool(package, object, "bUsePreviewValueAsDefault")
                {
                    let preview = try landscapeExpressionProperty(package, object, "Preview")
                    if landscapeExpression(package, preview)
                    {
                        return try .lower(frame, preview, depth + 1)
                    }
                    var lanes: [4] f32
                    let width = try materialInputDefault(package, object, lanes)
                    if width
                    {
                        let value = width == 1 ? Vector4{lanes[0], lanes[0], lanes[0], lanes[0]} :
                                    Vector4{lanes[0], lanes[1], width >= 3 ? lanes[2] : 0, width == 4 ? lanes[3] : 0}
                        return .constant(value, width)
                    }
                }
            }
            return {}

        case "MaterialExpressionReroute", "MaterialExpressionNamedRerouteDeclaration", "MaterialExpressionNamedRerouteUsage":
            return try .lower(frame, try landscapeRerouteInput(package, object, kind), depth + 1)

        case "MaterialExpressionStaticSwitchParameter":
            return try .lower(frame, try landscapeSwitchInput(package, object, .parameters), depth + 1)

        case "MaterialExpressionMeshPaintTextureReplace":
            let field = .parameters.readPaint().count ? "MeshPaintTexture" : "Default"
            return try .lower(frame, try landscapeExpressionProperty(package, object, field), depth + 1)

        case "MaterialExpressionVertexColor":
            if output > 5
            {
                return {}
            }

            .specialized = true
            let code = output >= 1 and output <= 4 ?
                       Format.toString("splat4(input.vertexColor[%])", output - 1) : String.from("input.vertexColor")
            return .emit(code, .Fragment, output >= 1 and output <= 4 ? 1 : 4)

        default: break
        }

        if Utf8.startsWith(kind, "MaterialExpressionTextureSample")
        {
            return try .lowerTexture(frame, object, output, depth)
        }
        if kind == "MaterialExpressionVectorParameter" and output >= 1 and output <= 4
        {
            var steps: u32
            let value = try readSignal(package, input, .parameters, 0, ref steps)
            if value.present and not value.approximate
            {
                let v = value.factor
                let scalar = output == 1 ? v.x : output == 2 ? v.y : output == 3 ? v.z : v.w
                return .authoredValue({scalar, scalar, scalar, scalar}, 1)
            }
        }
        if output != 0
        {
            return {}
        }

        switch kind
        {
        case "MaterialExpressionRayTracingQualitySwitch", "MaterialExpressionPathTracingRayTypeSwitch":
            let field = kind == "MaterialExpressionRayTracingQualitySwitch" ? "Normal" : "Main"
            return try .lower(frame, try landscapeExpressionProperty(package, object, field), depth + 1)

        case "MaterialExpressionPerInstanceRandom":
            .specialized = true
            return .emit("splat4(input.instanceRandom)", .Object, 1)

        case "MaterialExpressionObjectPositionWS":
            .specialized = true
            return .emit("withAlpha(input.objectCenter.xzy * 100, 0)", .Object, 3)

        case "MaterialExpressionTime":
            .specialized = true
            let clock = .emit("splat4(input.time)", .Uniform, 1)
            if try materialGraphBool(package, object, "bOverride_Period")
            {
                let period = try materialGraphFloat(package, object, "Period", 0)
                if period <= 0
                {
                    return .constant({})
                }
                return .apply("(@0 - Swag.floor(@0 / @1) * @1)", [clock, .constant({period, period, period, period})], 1)
            }
            return clock

        case "MaterialExpressionPanner":
            .specialized = true
            let coordinate = try landscapeExpressionProperty(package, object, "Coordinate")
            let index = try landscapeExpressionProperty(package, object, "ConstCoordinate")
            let channel = index.count == 4 ? Math.readLittleEndian!{u32}(index, 0) : 0
            if channel >= 4 and not landscapeExpression(package, coordinate)
            {
                return {}
            }
            let uv = landscapeExpression(package, coordinate) ? try .lower(frame, coordinate, depth + 1) : .texCoord(channel)
            let time = try landscapeExpressionProperty(package, object, "Time")
            let clock = landscapeExpression(package, time) ? try .lower(frame, time, depth + 1) : .emit("splat4(input.time)", .Uniform, 1)
            let speed = try landscapeExpressionProperty(package, object, "Speed")
            let x = try materialGraphFloat(package, object, "SpeedX", 0)
            let y = try materialGraphFloat(package, object, "SpeedY", 0)
            let rate = landscapeExpression(package, speed) ? try .lower(frame, speed, depth + 1) : .constant({x, y, 0, 0}, 2)
            var offset = .apply("(@0 * splat4(@1.x))", [rate, clock], 2)
            if try materialGraphBool(package, object, "bFractionalPart")
            {
                offset = .apply("(@0 - Swag.floor(@0))", [offset], 2)
            }
            return .apply("(@0 + @1)", [uv, offset], 2)

        case "MaterialExpressionRotator":
            .specialized = true
            let coordinate = try landscapeExpressionProperty(package, object, "Coordinate")
            let index = try landscapeExpressionProperty(package, object, "ConstCoordinate")
            let uv = landscapeExpression(package, coordinate) ? try .lower(frame, coordinate, depth + 1) : .texCoord(index.count ? cast(u32, index[0]) : 0)
            let time = try landscapeExpressionProperty(package, object, "Time")
            let clock = landscapeExpression(package, time) ? try .lower(frame, time, depth + 1) : .emit("splat4(input.time)", .Uniform, 1)
            let speed = .constant({try materialGraphFloat(package, object, "Speed", 0.25), 0, 0, 0}, 1)
            let x = try materialGraphFloat(package, object, "CenterX", 0.5)
            let y = try materialGraphFloat(package, object, "CenterY", 0.5)
            let center = .constant({x, y, 0, 0}, 2)
            let angle  = .apply("(@0 * @1)", [clock, speed], 1)
            let turn   = .apply("[Swag.cos(@0.x), -Swag.sin(@0.x), Swag.sin(@0.x), Swag.cos(@0.x)]", [angle], 4)
            let place  = .apply("(@0 - @1)", [uv, center], 2)
            return .apply("([Swag.vecDot(@0.xy, @1.xy), Swag.vecDot(@0.zw, @1.xy), 0, 0] + @2)", [turn, place, center], 2)

        case "MaterialExpressionFresnel":
            .specialized = true
            let exponent = try .operand(frame, object, "ExponentIn", "Exponent", 5, depth)
            let base = try .operand(frame, object, "BaseReflectFractionIn", "BaseReflectFraction", 0.04, depth)
            let source = try landscapeExpressionProperty(package, object, "Normal")
            let normal = landscapeExpression(package, source) ? try .lower(frame, source, depth + 1) :
                         .emit("withAlpha(input.shadingNormal.xzy, 0)", .Fragment, 3)
            let eye = .emit("withAlpha((input.cameraPosition - input.worldPosition).xzy, 0)", .Fragment, 3)
            let cosine = .apply("splat4(Swag.vecDot(@0.xyz, @1.xyz) / Swag.max(Swag.sqrt(Swag.vecDot(@1.xyz, @1.xyz)), 1e-10))", [normal, eye], 1)
            return .apply("splat4(@0.x + (1 - @0.x) * Swag.pow(Swag.max(1.0_f32 - Swag.max(@1.x, 0.0_f32), 0.0_f32), @2.x))", [base, cosine, exponent], 1)

        case "MaterialExpressionFloor":
            let value = try .lower(frame, try landscapeExpressionProperty(package, object, "Input"), depth + 1)
            return .apply("Swag.floor(@0)", [value])

        case "MaterialExpressionFrac":
            let value = try .lower(frame, try landscapeExpressionProperty(package, object, "Input"), depth + 1)
            return .apply("(@0 - Swag.floor(@0))", [value])

        case "MaterialExpressionConstantBiasScale":
            let value = try .lower(frame, try landscapeExpressionProperty(package, object, "Input"), depth + 1)
            let bias = try materialGraphFloat(package, object, "Bias", 1)
            let scale = try materialGraphFloat(package, object, "Scale", 0.5)
            return .apply("((@0 + @1) * @2)", [value, .constant({bias, bias, bias, bias}), .constant({scale, scale, scale, scale})])

        case "MaterialExpressionCustom":
            return try lowerCustomMaterial(me, frame, object, depth)

        case "MaterialExpressionCollectionParameter":
            var value = try readMaterialCollectionDefault(.mounts, package, object)
            if value.components
            {
                .specialized = true
                return .collectionValue(#move value)
            }

        case "MaterialExpressionConstant", "MaterialExpressionConstant2Vector", "MaterialExpressionConstant3Vector",
             "MaterialExpressionConstant4Vector", "MaterialExpressionScalarParameter", "MaterialExpressionVectorParameter":
            var steps: u32
            let value = try readSignal(package, input, .parameters, 0, ref steps)
            if value.present and not value.approximate
            {
                let components = kind == "MaterialExpressionConstant" or kind == "MaterialExpressionScalarParameter" ? 1 :
                                 kind == "MaterialExpressionConstant2Vector" ? 2 : kind == "MaterialExpressionConstant3Vector" ? 3 : 4
                return .authoredValue(value.factor, components)
            }

        case "MaterialExpressionStaticBool":
            let value = try materialGraphBool(package, object, "Value")
            return .constant(value ? Vector4{1, 1, 1, 1} : Vector4{})

        case "MaterialExpressionStaticSwitch":
            let source = try landscapeExpressionProperty(package, object, "Value")
            let switchInput = try .staticValue(frame, source, depth + 1)
            if switchInput >= 0
            {
                return try .lower(frame, try landscapeExpressionProperty(package, object, switchInput ? "A" : "B"), depth + 1)
            }

        case "MaterialExpressionWorldPosition":
            let mode = try materialGraphName(package, object, "WorldPositionShaderOffset")
            if not mode.isEmpty() and mode != "WPT_Default" and (mode != "WPT_ExcludeAllShaderOffsets" or .displaced)
            {
                return {}
            }

            .specialized = true
            return .emitProjected("withAlpha(input.worldPosition.xzy * 100, 0)",
                                  "withAlpha((input.worldPosition + input.worldPositionDx).xzy * 100, 0)",
                                  "withAlpha((input.worldPosition + input.worldPositionDy).xzy * 100, 0)", 3)

        case "MaterialExpressionPixelDepth":
            .specialized = true
            return .emit("splat4(input.pixelDepth * 100)", .Fragment, 1)

        case "MaterialExpressionSphereMask":
            let place = try .lower(frame, try landscapeExpressionProperty(package, object, "A"), depth + 1)
            let center = try .lower(frame, try landscapeExpressionProperty(package, object, "B"), depth + 1)
            let radius = try .operand(frame, object, "Radius", "AttenuationRadius", 256, depth)
            let percent = try materialGraphFloat(package, object, "HardnessPercent", 100)
            let linked = try landscapeExpressionProperty(package, object, "Hardness")
            let hardness = landscapeExpression(package, linked) ? try .lower(frame, linked, depth + 1) :
                           .constant({percent * 0.01, percent * 0.01, percent * 0.01, percent * 0.01})
            let width = Math.max(place.components, center.components)
            let channels = width == 1 ? "x" : width == 2 ? "xy" : width == 3 ? "xyz" : "xyzw"
            let square = width == 1 ? String.from("splat4((@0.x - @1.x) * (@0.x - @1.x))") :
                         Format.toString("splat4(Swag.vecDot(@0.% - @1.%, @0.% - @1.%))", channels, channels, channels, channels)
            let reach = .apply(square, [place, center], 1)
            return .apply("splat4(clamp((1 - Swag.sqrt(@0.x) / Swag.max(@1.x, 1e-5)) / Swag.max(1 - @2.x, 1e-5), 0.0_f32, 1.0_f32))",
                          [reach, radius, hardness], 1).bounded(1)

        case "MaterialExpressionPixelNormalWS":
            .specialized = true
            return .emitProjected("withAlpha(input.shadingNormal.xzy, 0)",
                                  "withAlpha((input.shadingNormal + input.shadingNormalDx).xzy, 0)",
                                  "withAlpha((input.shadingNormal + input.shadingNormalDy).xzy, 0)", 3)

        case "MaterialExpressionDistanceFieldApproxAO":
            // CalculateDistanceFieldApproxAO returns full visibility outside all
            // clipmaps. Prism currently has no scene distance field.
            .missingDistanceField = true
            return .constant({1, 1, 1, 1})

        case "MaterialExpressionDistanceToNearestSurface":
            // The same missing field reads as far from every surface.
            .missingDistanceField = true
            return .constant({FarthestSurface, FarthestSurface, FarthestSurface, FarthestSurface})

        case "MaterialExpressionCameraVectorWS":
            .specialized = true
            let direction = .emit("withAlpha((input.cameraPosition - input.worldPosition).xzy, 0)", .Fragment, 3)
            return .apply("withAlpha(@0.xyz / Swag.max(Swag.sqrt(Swag.vecDot(@0.xyz, @0.xyz)), 1e-10), 0)", [direction], 3)

        case "MaterialExpressionTwoSidedSign":
            .specialized = true
            return .emit("splat4(input.faceSign)", .Fragment, 1)

        case "MaterialExpressionAppendVector":
            let left = try .lower(frame, try landscapeExpressionProperty(package, object, "A"), depth + 1)
            let right = try .lower(frame, try landscapeExpressionProperty(package, object, "B"), depth + 1)
            let width = left.components + right.components
            if width <= 4
            {
                var fields: [4] String
                for i in 4_u32
                {
                    fields[i] = i < left.components ? Format.toString("@0[%]", i) :
                                i < width ? Format.toString("@1[%]", i - left.components) : String.from("0.0_f32")
                }
                return .apply(Format.toString("[%, %, %, %]", fields[0], fields[1], fields[2], fields[3]), [left, right], width)
            }

        case "MaterialExpressionCameraPositionWS":
            .specialized = true
            return .emit("withAlpha(input.cameraPosition.xzy * 100, 0)", .Object, 3)

        case "MaterialExpressionActorPositionWS":
            .specialized = true
            return .emit("withAlpha(input.objectOrigin.xzy * 100, 0)", .Object, 3)

        case "MaterialExpressionVertexNormalWS", "MaterialExpressionPreSkinnedNormal":
            .specialized = true
            let normal = kind == "MaterialExpressionVertexNormalWS" ? "input.geometricNormal" : "input.objectNormal"
            return .emit(Format.toString("withAlpha(%.xzy, 0)", normal), .Fragment, 3).bounded(1)

        case "MaterialExpressionVertexInterpolator":
            let binding = try landscapeExpressionProperty(package, object, "Input")
            let index = landscapeExpression(package, binding)
            if index
            {
                let source = package.className(package.exports[index - 1])
                if source == "MaterialExpressionVertexNormalWS" or source == "MaterialExpressionPreSkinnedNormal"
                {
                    return try .lower(frame, binding, depth + 1)
                }
            }

        case "MaterialExpressionTransform":
            let from = try materialGraphName(package, object, "TransformSourceType")
            let target = try materialGraphName(package, object, "TransformType")
            if (from.isEmpty() or from == "TRANSFORMSOURCE_Tangent") and (target.isEmpty() or target == "TRANSFORM_World")
            {
                let value = try .lower(frame, try landscapeExpressionProperty(package, object, "Input"), depth + 1)
                return .apply("withAlpha((input.tangent * @0.x - input.bitangent * @0.y + input.geometricNormal * @0.z).xzy, 0)",
                              [value], 3, .Fragment)
            }
            if from == "TRANSFORMSOURCE_Local" and (target.isEmpty() or target == "TRANSFORM_World")
            {
                let value = try .lower(frame, try landscapeExpressionProperty(package, object, "Input"), depth + 1)
                return .apply("withAlpha((input.objectAxisX * @0.x + input.objectAxisY * @0.z + input.objectAxisZ * @0.y).xzy, 0)",
                              [value], 3, .Object)
            }

        case "MaterialExpressionNormalize":
            let value = try .lower(frame, try landscapeExpressionProperty(package, object, "VectorInput"), depth + 1)
            if value.components == 3
            {
                return .apply("withAlpha(@0.xyz / Swag.max(Swag.sqrt(Swag.vecDot(@0.xyz, @0.xyz)), 1e-10), 0)", [value], 3)
            }

        case "MaterialExpressionDotProduct":
            let left  = try .operand(frame, object, "A", "", 0, depth)
            let right = try .operand(frame, object, "B", "", 0, depth)
            let width = Math.max(left.components, right.components)
            if width == 1
            {
                return .apply("splat4(@0.x * @1.x)", [left, right], 1)
            }

            let channels = width == 2 ? "xy" : width == 3 ? "xyz" : "xyzw"
            return .apply(Format.toString("splat4(Swag.vecDot(@0.%, @1.%))", channels, channels), [left, right], 1)

        case "MaterialExpressionTextureCoordinate":
            let field = try landscapeExpressionProperty(package, object, "CoordinateIndex")
            let index = field.count == 4 ? Math.readLittleEndian!{u32}(field, 0) : 0
            if index < 4 and not ((try materialGraphBool(package, object, "UnMirrorU")) or
                                  (try materialGraphBool(package, object, "UnMirrorV")))
            {
                let scaleU = try materialGraphFloat(package, object, "UTiling", 1)
                let scaleV = try materialGraphFloat(package, object, "VTiling", 1)
                return .texCoord(index, scaleU, scaleV)
            }

        case "MaterialExpressionComponentMask":
            let operand = try .lower(frame, try landscapeExpressionProperty(package, object, "Input"), depth + 1)
            var chosen: [4] bool
            for channel, index in ["R", "G", "B", "A"]
            {
                chosen[index] = try materialGraphBool(package, object, channel)
            }
            return .maskChannels(operand, chosen)

        case "MaterialExpressionStaticComponentMaskParameter":
            let operand = try .lower(frame, try landscapeExpressionProperty(package, object, "Input"), depth + 1)
            return .maskChannels(operand, try .parameters.channelMask(package, object))

        case "MaterialExpressionRemap", "MaterialExpressionMaterialXRemap":
            let value = try .lower(frame, try landscapeExpressionProperty(package, object, "Input"), depth + 1)
            let low   = try .operand(frame, object, "InputLow", "InputLowDefault", 0, depth)
            let high  = try .operand(frame, object, "InputHigh", "InputHighDefault", 1, depth)
            let start = try .operand(frame, object, "TargetLow", "TargetLowDefault", 0, depth)
            let end   = try .operand(frame, object, "TargetHigh", "TargetHighDefault", 1, depth)
            return .apply("(@3 + (@0 - @1) * (@4 - @3) / (@2 - @1))", [value, low, high, start, end])

        case "MaterialExpressionSaturate", "MaterialExpressionAbs":
            let operand = try .lower(frame, try landscapeExpressionProperty(package, object, "Input"), depth + 1)
            let pattern = kind == "MaterialExpressionSaturate" ? "clamp(@0, splat4(0), splat4(1))" : "Swag.abs(@0)"
            return .apply(pattern, [operand])

        case "MaterialExpressionOneMinus", "MaterialExpressionRound":
            let operand = try .lower(frame, try landscapeExpressionProperty(package, object, "Input"), depth + 1)
            return .apply(kind == "MaterialExpressionOneMinus" ? "(splat4(1) - @0)" : "Swag.round(@0)", [operand])

        case "MaterialExpressionPower":
            let base = try .lower(frame, try landscapeExpressionProperty(package, object, "Base"), depth + 1)
            let exponent = try .operand(frame, object, "Exponent", "ConstExponent", 2, depth)
            return .apply("Swag.pow(Swag.max(Swag.abs(@0), splat4(1e-6)), @1)", [base, exponent])

        case "MaterialExpressionClamp":
            let mode = try materialGraphName(package, object, "ClampMode")
            let value = try .lower(frame, try landscapeExpressionProperty(package, object, "Input"), depth + 1)
            if mode == "CMODE_ClampMin"
            {
                let minimum = try .operand(frame, object, "Min", "MinDefault", 0, depth)
                return .apply("Swag.max(@0, @1)", [value, minimum])
            }
            if mode == "CMODE_ClampMax"
            {
                let maximum = try .operand(frame, object, "Max", "MaxDefault", 1, depth)
                return .apply("Swag.min(@0, @1)", [value, maximum])
            }
            if mode.isEmpty() or mode == "CMODE_Clamp"
            {
                let minimum = try .operand(frame, object, "Min", "MinDefault", 0, depth)
                let maximum = try .operand(frame, object, "Max", "MaxDefault", 1, depth)
                return .apply("clamp(@0, @1, @2)", [value, minimum, maximum])
            }

        case "MaterialExpressionDesaturation":
            let value = try .lower(frame, try landscapeExpressionProperty(package, object, "Input"), depth + 1)
            let fraction = try .operand(frame, object, "Fraction", "", 1, depth)
            var reader = Archive{bytes: try landscapeExpressionProperty(package, object, "LuminanceFactors")}
            var factors = Vector4{0.3, 0.59, 0.11, 0}
            if reader.bytes.count == 16
            {
                factors = {try finiteFloat(ref reader), try finiteFloat(ref reader), try finiteFloat(ref reader), 0}
            }

            return .apply("withAlpha(@0.xyz + (splat3(Swag.vecDot(@0.xyz, @2.xyz)) - @0.xyz) * @1.x, @0.w)",
                          [value, fraction, .constant(factors, 3)], 3)

        case "MaterialExpressionIf":
            let left = try .operand(frame, object, "A", "ConstA", 0, depth)
            let right = try .operand(frame, object, "B", "ConstB", 0, depth)
            let greater = try .lower(frame, try landscapeExpressionProperty(package, object, "AGreaterThanB"), depth + 1)
            let less = try .lower(frame, try landscapeExpressionProperty(package, object, "ALessThanB"), depth + 1)
            let equalInput = try landscapeExpressionProperty(package, object, "AEqualsB")
            if landscapeExpression(package, equalInput)
            {
                let equal = try .lower(frame, equalInput, depth + 1)
                let threshold = try materialGraphFloat(package, object, "EqualsThreshold", 1e-5)
                let eps = .constant({threshold, threshold, threshold, threshold})
                return .apply("(Swag.abs(@0.x - @1.x) <= @5.x ? @4 : (@0.x > @1.x ? @2 : @3))",
                              [left, right, greater, less, equal, eps]).bounded(
                                  greater.limit < 0 or less.limit < 0 or equal.limit < 0 ? -1 :
                                  Math.max(greater.limit, Math.max(less.limit, equal.limit)))
            }

            return .apply("(@0.x >= @1.x ? @2 : @3)", [left, right, greater, less]).bounded(
                greater.limit < 0 or less.limit < 0 ? -1 : Math.max(greater.limit, less.limit))

        case "MaterialExpressionLinearInterpolate", "MaterialExpressionMultiply", "MaterialExpressionAdd",
             "MaterialExpressionSubtract", "MaterialExpressionDivide":
            let multiply = kind == "MaterialExpressionMultiply"
            let divide = kind == "MaterialExpressionDivide"
            let left  = try .operand(frame, object, "A", "ConstA", 0, depth)
            let right = try .operand(frame, object, "B", "ConstB", multiply or divide ? 1 : 0, depth)
            if kind == "MaterialExpressionLinearInterpolate"
            {
                let weight = try .operand(frame, object, "Alpha", "ConstAlpha", 0.5, depth)
                let limit = left.limit < 0 or right.limit < 0 or weight.limit < 0 ? -1.0_f32 :
                            left.limit + (left.limit + right.limit) * weight.limit
                return .blend(left, right, weight).bounded(limit)
            }

            if divide
            {
                return .apply("(@0 / Swag.vecSelect(@1 < 0, Swag.min(@1, splat4(-1e-5)), Swag.max(@1, splat4(1e-5))))",
                              [left, right]).bounded(right.fixed and left.limit >= 0 ?
                                  left.limit / Math.max(Math.abs(right.scalar), 1e-5_f32) : -1)
            }

            let op = multiply ? "*" : kind == "MaterialExpressionAdd" ? "+" : "-"
            let limit = left.limit < 0 or right.limit < 0 ? -1.0_f32 :
                        multiply ? left.limit * right.limit : left.limit + right.limit
            return .apply(Format.toString("(@0 % @1)", op), [left, right]).bounded(limit)

        default: break
        }

        return {}
    }

    mtd const staticValue(frame: *MaterialGraphScope, input: [..] const u8, depth: u32)->s32 fail
    {
        let package = frame.package()
        let expression = landscapeExpression(package, input)
        if not expression or depth >= 64
        {
            return -1
        }
        let object = package.exports[expression - 1]
        switch package.className(object)
        {
        case "MaterialExpressionStaticBool": return (try materialGraphBool(package, object, "Value")) ? 1 : 0
        case "MaterialExpressionStaticBoolParameter":
            let name = String.toLower(try materialGraphName(package, object, "ParameterName"), .Unicode)
            if let override = findParameter(.parameters.switches.toSlice(), name)
            {
                return override.value.factor.x != 0 ? 1 : 0
            }
            return (try materialGraphBool(package, object, "DefaultValue")) ? 1 : 0

        case "MaterialExpressionFunctionInput":
            if frame.parent
            {
                let call = LandscapeCall{package: frame.parent.package(), object: frame.call}
                let source = try landscapeCallInput(ref call, try landscapeExpressionProperty(package, object, "Id"))
                if landscapeExpression(call.package, source)
                {
                    return try .staticValue(frame.parent, source, depth + 1)
                }
                if try materialGraphBool(package, object, "bUsePreviewValueAsDefault")
                {
                    return try .staticValue(frame, try landscapeExpressionProperty(package, object, "Preview"), depth + 1)
                }
            }

        default: break
        }

        return -1
    }

    mtd lowerCall(frame: *MaterialGraphScope, object: ObjectExport, output, depth: u32, pin = SurfacePin.Unknown)->MaterialGraphValue fail
    {
        let package = frame.package()
        let path = package.importPath(try package.objectReference(object, "MaterialFunction"))
        if not isContentReference(path)
        {
            return {}
        }

        // Use the intrinsic forms without requiring an engine installation. Other
        // engine functions carry ordinary graphs in their mounted packages.
        if path == "/Engine/Functions/Engine_MaterialFunctions02/Utility/BreakOutFloat3Components" or
           path == "/Engine/Functions/Engine_MaterialFunctions02/Utility/MakeFloat3" or
           path == "/Engine/Functions/Engine_MaterialFunctions01/ImageAdjustment/CheapContrast"
        {
            if pin != .Unknown
            {
                return {}
            }

            var inputs: [3] [..] const u8 = [[], [], []]
            let raw = try landscapeExpressionProperty(package, object, "FunctionInputs")
            if not raw.count
            {
                return {}
            }
            try readFunctionInputs(package, raw, inputs)
            if path == "/Engine/Functions/Engine_MaterialFunctions02/Utility/BreakOutFloat3Components" and output < 3
            {
                let base = try .lower(frame, inputs[0], depth + 1)
                return .apply(Format.toString("splat4(@0[%])", output), [base], 1)
            }
            if path == "/Engine/Functions/Engine_MaterialFunctions02/Utility/MakeFloat3" and not output
            {
                let x = try .lower(frame, inputs[0], depth + 1)
                let y = try .lower(frame, inputs[1], depth + 1)
                let z = try .lower(frame, inputs[2], depth + 1)
                return .apply("[@0.x, @1.x, @2.x, 0.0_f32]", [x, y, z], 3)
            }
            if path == "/Engine/Functions/Engine_MaterialFunctions01/ImageAdjustment/CheapContrast" and not output
            {
                let base = try .lower(frame, inputs[0], depth + 1)
                let contrast = try .lower(frame, inputs[1], depth + 1)
                return .apply("clamp(@0 * (splat4(1) + @1 * 2) - @1, splat4(0), splat4(1))", [base, contrast])
            }
        }

        let outputId = try landscapeFunctionOutputId(package, object, output)
        if outputId.count != 16
        {
            return {}
        }

        var nested: *MaterialGraphScope
        if let known = frame.calls.tryFind(object.offset)
        {
            nested = known.value
        }
        else
        {
            nested = ref .scopes.addBack({source: try .function(path), call: object, parent: frame}).value
            frame.calls[object.offset] = nested
        }

        let function = nested.package()
        for item in function.exports where function.className(item) == "MaterialExpressionFunctionOutput"
        {
            let id = try landscapeExpressionProperty(function, item, "Id")
            if Slice.equals(id, outputId)
            {
                let source = try landscapeExpressionProperty(function, item, "A")
                return pin == .Unknown ? try .lower(nested, source, depth + 1) : try .attribute(nested, source, pin, depth + 1)
            }
        }

        return {}
    }

    private mtd function(path: string)->*const Package fail
    {
        for ref known in .functions where known.path == path
        {
            return ref known.package
        }

        return ref .functions.addBack({String.from(path), try loadMountedAsset(.mounts, path)}).value.package
    }

    mtd texCoord(index: u32, scaleU = 1_f32, scaleV = 1_f32)->MaterialGraphValue
    {
        let uScale = Format.toString("cast #bit(f32, %_u32)", cast #bit (u32, scaleU))
        let vScale = Format.toString("cast #bit(f32, %_u32)", cast #bit (u32, scaleV))
        let center = Format.toString("[input.texCoords[%].x * %, input.texCoords[%].y * %, 0, 0]", index, uScale, index, vScale)
        let x = Format.toString("v% + [input.texCoordDx[%].x * %, input.texCoordDx[%].y * %, 0, 0]",
                                .statements.count + 1, index, uScale, index, vScale)
        let y = Format.toString("v% + [input.texCoordDy[%].x * %, input.texCoordDy[%].y * %, 0, 0]",
                                .statements.count + 1, index, uScale, index, vScale)
        return .emitProjected(center, x, y, 2)
    }

    // Texture objects are passed into functions separately from the UVs.
    mtd textureSource(frame: *MaterialGraphScope, object: ObjectExport, depth: u32, sampler: *String)->String fail
    {
        if depth >= 64
        {
            return {}
        }

        let package = frame.package()
        let kind = package.className(object)
        if kind == "MaterialExpressionFunctionInput" and frame.parent
        {
            let call = LandscapeCall{package: frame.parent.package(), object: frame.call}
            let given = try landscapeCallInput(ref call, try landscapeExpressionProperty(package, object, "Id"))
            let index = landscapeExpression(call.package, given)
            if index
            {
                return try .textureSource(frame.parent, call.package.exports[index - 1], depth + 1, sampler)
            }
        }

        if kind == "MaterialExpressionMeshPaintTextureObject"
        {
            deref sampler = "SAMPLERTYPE_Color"
            return String.from(.parameters.readPaint())
        }

        if kind != "MaterialExpressionTextureObject" and kind != "MaterialExpressionTextureObjectParameter" and
           not Utf8.startsWith(kind, "MaterialExpressionTextureSample")
        {
            return {}
        }

        // Functions can pass a mask or normal texture to a generic sampler.
        deref sampler = try materialGraphName(package, object, "SamplerType")
        let name = String.toLower(try materialGraphName(package, object, "ParameterName"), .Unicode)
        if not name.isEmpty()
        {
            if let saved = findParameter(.parameters.samples.toSlice(), name)
            {
                return saved.value.texture
            }
        }

        return package.importPath(try package.objectReference(object, "Texture"))
    }

    mtd lowerTexture(frame: *MaterialGraphScope, object: ObjectExport, output, depth: u32)->MaterialGraphValue fail
    {
        let package = frame.package()
        let mipMode = try materialGraphName(package, object, "MipValueMode")
        let samplerSource = try materialGraphName(package, object, "SamplerSource")
        var clamped = samplerSource == "SSM_Clamp_WorldGroupSettings"
        if output > 5 or (not mipMode.isEmpty() and mipMode != "TMVM_None") or
           (not clamped and not samplerSource.isEmpty() and samplerSource != "SSM_FromTextureAsset" and samplerSource != "SSM_Wrap_WorldGroupSettings")
        {
            return {}
        }

        var sampler: String
        let source = landscapeExpression(package, try landscapeExpressionProperty(package, object, "TextureObject"))
        let path = try .textureSource(frame, source ? package.exports[source - 1] : object, depth, ref sampler)
        let normal = sampler == "SAMPLERTYPE_Normal" or sampler == "SAMPLERTYPE_VirtualNormal"
        let color = sampler.isEmpty() or sampler == "SAMPLERTYPE_Color" or sampler == "SAMPLERTYPE_VirtualColor"
        let grayscale = sampler == "SAMPLERTYPE_LinearGrayscale" or sampler == "SAMPLERTYPE_VirtualLinearGrayscale" or
                        sampler == "SAMPLERTYPE_Alpha" or sampler == "SAMPLERTYPE_VirtualAlpha"
        if not color and not normal and not grayscale and sampler != "SAMPLERTYPE_Masks" and sampler != "SAMPLERTYPE_LinearColor" and
           sampler != "SAMPLERTYPE_VirtualMasks" and sampler != "SAMPLERTYPE_VirtualLinearColor"
        {
            return {}
        }

        // Unreal clamps the paint of a mesh.
        let painted = path == .parameters.component.paint and not path.isEmpty()
        clamped = clamped or painted
        if not painted and not isContentReference(path)
        {
            return {}
        }

        let coords = try landscapeExpressionProperty(package, object, "Coordinates")
        let connected = landscapeExpression(package, coords) != 0
        let channel = try landscapeExpressionProperty(package, object, "ConstCoordinate")
        let index = channel.count == 4 ? Math.readLittleEndian!{u32}(channel, 0) : 0
        if not connected and index >= 4
        {
            return {}
        }
        let uv = connected ? try .lower(frame, coords, depth + 1) : .texCoord(index)
        if not uv.id or (uv.variation == .Fragment and not uv.gradient)
        {
            return {}
        }

        let map = .textureMap(path, color, normal, clamped)
        if not map.count
        {
            if .blockedNode.isEmpty()
            {
                .blockedNode = String.from(color ? "color texture slots exhausted" : "data texture slots exhausted")
            }
            return {}
        }

        .specialized = .specialized or connected or index != 0
        if grayscale
        {
            return .sampleTexture(map, uv, 1)
        }
        if normal
        {
            // The normal cooker already converted Y to Prism's tangent frame.
            // Evaluate the graph in Unreal's convention until the final write.
            let raw = .sampleTexture(map, uv, 5)
            let xy = .apply("[@0.x * 2 - 1, 1 - @0.y * 2, 0, 0]", [raw], 2)
            let decoded = .apply("[@0.x, @0.y, Swag.sqrt(Swag.max(1.0_f32 - Swag.vecDot(@0.xy, @0.xy), 0.0_f32)), @1.w]", [xy, raw], output == 5 ? 4 : 3)
            return output >= 1 and output <= 4 ? .apply(Format.toString("splat4(@0[%])", output - 1), [decoded], 1) : decoded
        }
        return .sampleTexture(map, uv, output)
    }

    mtd maskChannels(operand: MaterialGraphValue, chosen: [4] bool)->MaterialGraphValue
    {
        var fields = [String.from("0.0_f32"), String.from("0.0_f32"), String.from("0.0_f32"), String.from("0.0_f32")]
        var count  = 0_u32
        for index in 4_u32 where chosen[index]
        {
            fields[count] = Format.toString("@0[%]", index)
            count += 1
        }

        if not count
        {
            return {}
        }

        let pattern = count == 1 ? Format.toString("splat4(%)", fields[0]) :
                      Format.toString("[%, %, %, %]", fields[0], fields[1], fields[2], fields[3])
        return .apply(pattern, [operand], count)
    }

    mtd sampleTexture(map: string, uv: MaterialGraphValue, output: u32)->MaterialGraphValue
    {
        // Coordinates that a texture warps keep the footprint of those that it moves.
        let from = uv.variation == .Projected ? uv.id : uv.gradient
        let dx = from ? Format.toString("x%.xy - v%.xy", from, from) : String.from("splat2(0)")
        let dy = from ? Format.toString("y%.xy - v%.xy", from, from) : String.from("splat2(0)")
        let text = map[0] >= '0' and map[0] <= '9' ?
                   Format.toString("sampleMaterialTextureAt(input, %, v%.xy, %, %)", map, uv.id, dx, dy) :
                   Format.toString("sampleMaterialTexture(input, .%, v%.xy, %, %)", map, uv.id, dx, dy)

        // The channels of a texture share one read.
        let texel = .emit(text, .Fragment)
        .connect(texel, [uv])
        let statement = ref .statements[texel.id - 1]
        statement.isTexture = true
        if from and not statement.inputs.contains(from)
        {
            statement.inputs.add(from)
        }

        if output >= 1 and output <= 4
        {
            return .apply(Format.toString("splat4(@0[%])", output - 1), [texel], 1).bounded(1)
        }
        if output == 0
        {
            return .apply("withAlpha(@0.xyz, 0)", [texel], 3).bounded(1)
        }

        return texel.bounded(1)
    }

    mtd textureMap(path: string, color: bool, normal = false, clamped = false)->string
    {
        var used = 0_u32
        var extra = 0_u32
        for ref binding in .textures
        {
            if not binding.indexName.isEmpty()
            {
                extra += 1
                if binding.value.texture == path and binding.value.clamped == clamped and binding.linearColor == color and binding.normal == normal
                {
                    return binding.indexName.toString()
                }
                continue
            }
            used |= 1_u32 << cast(u32, binding.slot)
            if binding.value.texture == path and binding.value.clamped == clamped and (materialGraphColor(binding.slot) or binding.linearColor) == color and binding.normal == normal
            {
                return materialGraphMapName(binding.slot)
            }
        }

        for slot in [Prism.TextureSlot.ShaderColor0, .ShaderColor1, .ShaderColor2, .ShaderColor3,
                     .ShaderData0, .ShaderData1, .ShaderData2, .ShaderData3, .ShaderData4, .ShaderData5, .ShaderData6]
            where color == materialGraphColor(slot) and not (used & (1_u32 << cast(u32, slot)))
        {
            .textures.add({value: {texture: String.from(path), present: true, clamped: clamped}, slot: slot, normal: normal})
            return materialGraphMapName(slot)
        }

        // The indexed table reads linear data. Decode sRGB before filtering and mip generation.
        .textures.add({value: {texture: String.from(path), present: true, clamped: clamped}, normal: normal,
                       linearColor: color, indexName: Format.toString("%", extra)})
        return .textures.backPtr().indexName.toString()
    }
}

func materialGraphColor(slot: Prism.TextureSlot)->bool =>
    slot == .ShaderColor0 or slot == .ShaderColor1 or slot == .ShaderColor2 or slot == .ShaderColor3

private func materialGraphMapName(slot: Prism.TextureSlot)->string
{
    switch slot
    {
    case .ShaderColor0: return "ShaderColor0"
    case .ShaderColor1: return "ShaderColor1"
    case .ShaderData0:  return "ShaderData0"
    case .ShaderData1:  return "ShaderData1"
    case .ShaderColor2: return "ShaderColor2"
    case .ShaderColor3: return "ShaderColor3"
    case .ShaderData2: return "ShaderData2"
    case .ShaderData3: return "ShaderData3"
    case .ShaderData4: return "ShaderData4"
    case .ShaderData5: return "ShaderData5"
    case .ShaderData6: return "ShaderData6"
    default: return ""
    }
}

// Disconnected function inputs use the same typed default during baking and shading.
func materialInputDefault(package: *const Package, object: ObjectExport, lanes: [..] f32)->u32 fail
{
    var width = 3_u32
    let type  = try materialGraphName(package, object, "InputType")
    switch type.toString()
    {
    case "FunctionInput_Scalar", "FunctionInput_StaticBool", "FunctionInput_Bool": width = 1
    case "FunctionInput_Vector2":            width = 2
    case "", "FunctionInput_Vector3":        break
    case "FunctionInput_Vector4":            width = 4
    default: return 0
    }

    var stored = Archive{bytes: try landscapeExpressionProperty(package, object, "PreviewValue")}
    for lane in stored.bytes.count == 16 or stored.bytes.count == 32 ? 4_u32 : 0
    {
        lanes[lane] = stored.bytes.count == 16 ? try finiteFloat(ref stored) : cast(f32, try stored.number!{f64}())
    }

    return width
}

func materialGraphName(package: *const Package, object: ObjectExport, field: string)->String fail
{
    var value = Archive{bytes: try landscapeExpressionProperty(package, object, field)}
    return value.bytes.count == 8 ? try package.readNumberedName(ref value) : String{}
}

private func materialGraphFloat(package: *const Package, object: ObjectExport, field: string, fallback: f32)->f32 fail
{
    var value = Archive{bytes: try landscapeExpressionProperty(package, object, field)}
    return value.bytes.count == 4 ? try finiteFloat(ref value) : fallback
}

func materialGraphBool(package: *const Package, object: ObjectExport, field: string)->bool fail
{
    var reader = try package.objectData(object)
    try package.beginObjectProperties(ref reader)
    var property: Property
    while try package.readProperty(ref reader, ref property)
    {
        if package.name(property.nameIndex) == field
        {
            return property.truth
        }
    }

    return false
}

// A material shader is shared by all of its supported outputs. Each input can
// still take the regular texture and parameter path if its branch cannot cook.
func translateMaterial(mounts: *ProjectMounts, package: *const Package, inputs: *const MaterialInputLinks,
                       parameters: *MaterialParameters, tangentNormal, unlit, blended: bool, bundle: [..] const u8 = [],
                       specular = false, subsurface = false)->MaterialShaderSource fail
{
    var graph = MaterialColorGraph{mounts: mounts, parameters: parameters, displaced: landscapeExpression(package, inputs.offset) != 0}
    var result: MaterialShaderSource
    var writes: String
    var outputs: Array!{u32}
    let pins = [SurfaceInput.BaseColor, .Roughness, .Metallic, .Occlusion, .Emissive, .Normal, .Specular, .Subsurface, .Opacity]
    let attributes = [SurfacePin.BaseColor, .Roughness, .Metallic, .Occlusion, .Emissive, .Normal, .Specular, .Subsurface, .Opacity]
    let labels = ["Base color", "Roughness", "Metallic", "Occlusion", "Emissive", "Normal", "Specular", "Subsurface color", "Opacity"]
    let fields = ["baseColor", "roughness", "metallic", "occlusion", unlit ? "baseColor" : "emission",
                  tangentNormal ? "tangentNormal" : "normal", "specularTint", "scatterTint", "opacity"]
    for slot, i in pins
    {
        if (slot == .Specular and (not bundle.count or not specular)) or
           (slot == .Subsurface and (not bundle.count or not subsurface)) or
           (slot == .Opacity and not blended)
        {
            continue
        }
        let input = bundle.count ? bundle : inputs.pin[cast(u32, slot)]
        if (unlit and slot != .Emissive and slot != .Opacity) or (not bundle.count and not landscapeExpression(package, input))
        {
            continue
        }

        let textures = graph.textures.count
        let values = graph.statements.count
        let uniforms = graph.uniforms.count
        // Each output has an independent scope. A failed layer must not starve
        // subsequent outputs of their traversal allowance.
        graph.visits = 0
        graph.scopes.clear()
        graph.missingDistanceField = false
        graph.blockedNode.clear()
        graph.specialized = false
        var frame = MaterialGraphScope{source: package}
        var value: MaterialGraphValue
        catch
        {
            value = bundle.count ? try graph.attribute(ref frame, input, attributes[i], 0) : try graph.lower(ref frame, input, 0)
        } as error
        {
            try checkCancellation()
            graph.blockedNode = String.from(Errors.message(error))
        }
        if value.id and slot == .Normal and value.components != 3
        {
            graph.blockedNode = "a normal of another size"
        }
        if not value.id or not graph.specialized or (slot == .Normal and value.components != 3)
        {
            if result.blockedNode.isEmpty() and not graph.blockedNode.isEmpty()
            {
                result.blockedNode = String.from(graph.blockedNode)
                result.blockedInput = labels[i]
            }
            graph.rewind(values)
            graph.textures.resize(textures)
            graph.uniforms.resize(uniforms)
            continue
        }

        let lanes = slot == .Normal and not tangentNormal ? "xzy" :
                    slot == .BaseColor or slot == .Emissive or slot == .Normal or slot == .Subsurface or slot == .Specular ? "xyz" : "x"
        if slot == .Specular
        {
            // Unreal's unit specular level reflects 8% at normal incidence.
            value = graph.apply("splat4(@0.x * 2)", [value], 3)
        }
        if slot == .Normal and tangentNormal
        {
            value = graph.apply("[@0.x, -@0.y, @0.z, 0]", [value], 3)
        }
        outputs.add(value.id)
        writes += Format.toString("    surface.% = v%.%\n", fields[i], value.id, lanes)
        result.missingDistanceField = result.missingDistanceField or graph.missingDistanceField
        result.outputs |= 1_u32 << cast(u32, slot)
    }

    var displacement: String
    if landscapeExpression(package, inputs.offset)
    {
        // Vertex and fragment programs share bindings, but not expression caches or derivatives.
        var vertex = MaterialColorGraph{mounts: mounts, parameters: parameters}
        let saved = graph.textures.count
        vertex.textures = #move graph.textures
        var vertexScope = MaterialGraphScope{source: package}
        let offset = try vertex.lower(ref vertexScope, inputs.offset, 0)
        if offset.id and not vertex.missingDistanceField and offset.limit >= 0 and Math.isFinite(offset.limit)
        {
            result.displacementExtent = offset.limit * 0.01
            displacement = String.from("func displaceMaterial(input: *const MaterialShaderInput)->F32x3\n{\n    discard input\n")
            for ref uniform, index in vertex.uniforms
            {
                result.collectionDefaults = result.collectionDefaults or not uniform.key.isEmpty()
                displacement += Format.toString("    let materialParameter%: F32x4 = %\n    discard materialParameter%\n", index, materialConstant(uniform.value), index)
            }
            displacement += vertex.write([offset.id])
            displacement += Format.toString("    return v%.xzy * 0.01_f32\n}\n", offset.id)
            result.outputs |= 1_u32 << cast(u32, SurfaceInput.Offset)
        }
        else
        {
            vertex.textures.resize(saved)
        }
        graph.textures = #move vertex.textures
    }

    if result.outputs
    {
        result.source = String.from("func shadeMaterial(input: *const MaterialShaderInput, surface: *MaterialShaderSurface)\n{\n")
        result.source += "    discard input\n    discard surface\n"
        writeMaterialUniforms(graph.uniforms.toSlice(), ref result)
        result.source += graph.write(outputs.toSlice())
        result.source += writes
        result.source += "}\n"
        result.source += displacement
        result.textures = #move graph.textures
    }
    return #move result
}

private func materialConstant(value: Vector4)->String
{
    return Format.toString("[cast #bit (f32, %_u32), cast #bit (f32, %_u32), cast #bit (f32, %_u32), cast #bit (f32, %_u32)]",
                           cast #bit (u32, value.x), cast #bit (u32, value.y), cast #bit (u32, value.z), cast #bit (u32, value.w))
}

private func writeMaterialUniforms(uniforms: [..] const MaterialCollectionParameter, result: *MaterialShaderSource)
{
    var locations: Array!{s32}
    locations.resize(uniforms.count)
    Slice.fill(locations.toSlice(), -1)

    var lanes: [Prism.MaterialShaderParameterCount] f32
    var next = 0_u32
    // Collection values can change through Sequencer. Admit them before constants that can
    // always live in the source.
    for collections in [true, false]
    {
        for uniform, index in uniforms where collections == not uniform.key.isEmpty()
        {
            if next + uniform.components > lanes.count
            {
                result.collectionDefaults = result.collectionDefaults or collections
                continue
            }

            let values = [uniform.value.x, uniform.value.y, uniform.value.z, uniform.value.w]
            for i in uniform.components
            {
                lanes[next + i] = values[i]
            }

            locations[index] = cast(s32, next)
            if collections
            {
                result.collections.add({key: uniform.key, first: cast(u8, next), components: cast(u8, uniform.components)})
            }
            next += uniform.components
        }
    }

    for uniform, index in uniforms
    {
        let first = locations[index]
        var code: String
        if first < 0
        {
            code = materialConstant(uniform.value)
        }
        else
        {
            switch uniform.components
            {
            case 1: code = Format.toString("splat4(%)", shaderParameter(first))
            case 2: code = Format.toString("[%, %, 0, 0]", shaderParameter(first), shaderParameter(first + 1))
            case 3: code = Format.toString("[%, %, %, 0]", shaderParameter(first), shaderParameter(first + 1), shaderParameter(first + 2))
            default: code = Format.toString("[%, %, %, %]", shaderParameter(first), shaderParameter(first + 1),
                                            shaderParameter(first + 2), shaderParameter(first + 3))
            }
        }
        result.source += Format.toString("    let materialParameter%: F32x4 = %\n    discard materialParameter%\n", index, code, index)
    }

    result.parameters = {lanes[0], lanes[1], lanes[2], lanes[3]}
    result.extraParameters = {lanes[4], lanes[5], lanes[6], lanes[7]}
}

private func shaderParameter(index: s32)->String
{
    return index < 4 ? Format.toString("input.parameters[%]", index) : Format.toString("input.extraParameters[%]", index - 4)
}
