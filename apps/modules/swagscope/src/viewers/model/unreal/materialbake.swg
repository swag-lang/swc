#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors

// The attributes a material graph gives a surface.
enum SurfacePin: u32
{
    BaseColor
    Metallic
    Specular
    Roughness
    Anisotropy
    Emissive
    Opacity
    OpacityMask
    Normal
    Tangent
    Offset
    Subsurface
    Coat
    CoatRoughness
    Occlusion
    Refraction
    Depth
    ShadingModel
    Unknown
}

private const SurfacePinCount = cast(u32, SurfacePin.Unknown)

// How the nodes that carry a whole bundle of attributes name each one.
struct PinRule
{
    pin:    SurfacePin
    field:  string      // Input of the node that makes a bundle.
    label:  string      // In a report.
    output: u32         // Of the node that breaks a bundle.
    guid:   u32         // First word of the identifier the other nodes use.
    value:  Vector4     // Without a connection.
    width:  u32 = 1
}

const PinRules: [..] const PinRule = [
    {.BaseColor, "BaseColor", "Base color", 0, 0x69B8D336, {0, 0, 0, 0}, 3},
    {.Metallic, "Metallic", "Metallic", 1, 0x57C3A161, {0, 0, 0, 0}},
    {.Specular, "Specular", "Specular", 2, 0x9FDAB399, {0.5, 0.5, 0.5, 0.5}},
    {.Roughness, "Roughness", "Roughness", 3, 0xD1DD967C, {0.5, 0.5, 0.5, 0.5}},
    {.Anisotropy, "Anisotropy", "Anisotropy", 4, 0x55E2B4FB, {0, 0, 0, 0}},
    {.Emissive, "EmissiveColor", "Emissive color", 5, 0xB769B54D, {0, 0, 0, 0}, 3},
    {.Opacity, "Opacity", "Opacity", 6, 0xB8F50FBA, {1, 1, 1, 1}},
    {.OpacityMask, "OpacityMask", "Opacity mask", 7, 0x679FFB17, {1, 1, 1, 1}},
    {.Normal, "Normal", "Normal", 8, 0x0FA2821A, {0, 0, 1, 0}, 3},
    {.Tangent, "Tangent", "Tangent", 9, 0xD5F8E9CF, {1, 0, 0, 0}, 3},
    {.Offset, "WorldPositionOffset", "World position offset", 10, 0xF905F895, {0, 0, 0, 0}, 3},
    {.Subsurface, "SubsurfaceColor", "Subsurface color", 11, 0x5B8FC679, {1, 1, 1, 0}, 3},
    {.Coat, "ClearCoat", "Clear coat", 12, 0x9E502E69, {1, 1, 1, 1}},
    {.CoatRoughness, "ClearCoatRoughness", "Clear coat roughness", 13, 0xBE4F2FFD, {0.1, 0.1, 0.1, 0.1}},
    {.Occlusion, "AmbientOcclusion", "Ambient occlusion", 14, 0xE8EBD0AD, {1, 1, 1, 1}},
    {.Refraction, "Refraction", "Refraction", 15, 0xD0B0FA03, {1, 0, 0, 0}, 3},
    {.Depth, "PixelDepthOffset", "Pixel depth offset", 24, 0x0AC97EC3, {0, 0, 0, 0}},
    {.ShadingModel, "ShadingModel", "Shading model", 25, 0xD9423FFF, {0, 0, 0, 0}}]

private enum BakeKind
{
    Missing         // Nothing is connected.
    Blocked         // `text` says what the value depends on.
    Constant        // `value`.
    Texels          // `node` of the texel graph.
    Coordinates     // Texture coordinates, moved and scaled.
    Texture         // The texture `text`, not sampled.
    Attributes      // `bundle`.
    ViewDirection
    VertexNormal
    Model           // The shading model `text`.
}

private struct BakeValue
{
    kind:   BakeKind
    width:  u32 = 1
    unit:   bool     // Every lane lies between zero and one.
    value:  Vector4
    node:   u32
    set:    u32
    axes:   [2] Vector3     // Each coordinate as shares of U and V, then a constant.
    bundle: u32
    inherited: u32     // One-based index of the numeric layer below a blocked override.
    text:   String
}

private struct PinBundle
{
    pins:    [SurfacePinCount] BakeValue
    problem: String     // What the model of the surface has and these attributes do not.
}

// One material or function, and the call that opened it.
private struct BakeScope
{
    source: maybe *const Package
    parent: maybe *BakeScope
    call:   ObjectExport
    values: HashTable!{u64, BakeValue}
    calls:  HashTable!{u64, *BakeScope}
}

private impl BakeScope
{
    mtd const package()->*const Package => unwrap .source
}

private struct BakeFunction
{
    path:    String
    package: Package
}

// Evaluates the graph of a material whose parameters are known.
//
// What does not depend on a texture becomes a constant, and the rest a graph over texels. An
// input that depends on the view, the time or the place of the surface has no such form: it is
// blocked, with the name of the expression that blocks it.
private struct MaterialBaker
{
    mounts:          *ProjectMounts
    parameters:      *const MaterialParameters
    program:         TexelProgram
    depthFade:       bool
    cameraFade:      bool
    faceOn:          bool
    unpainted:       bool     // The paint of the mesh was left out.
    translucent:     bool
    decal:           bool
    facing:          f32      // Of a decal: the cosine to its direction that gives its whole opacity, zero for any.
    upright:         bool     // The normal of the surface was read as the one of a wall.
    defaultCoordinates: String
    units:           Array!{bool}     // Per node of the program.
    inherited:       Array!{BakeValue}
    bundles:         Array!{PinBundle}
    scopes:          List!{BakeScope}     // Lists keep their items in place.
    functions:       List!{BakeFunction}
}

struct ExpressionLink
{
    expression: u32
    output:     u32
}

private func blocked(reason: string)->BakeValue => {kind: .Blocked, text: String.from(reason)}

private func constantValue(value: Vector4, width = 1_u32)->BakeValue
{
    let low  = Math.min(Math.min(value.x, value.y), Math.min(value.z, value.w))
    let high = Math.max(Math.max(value.x, value.y), Math.max(value.z, value.w))
    return {kind: .Constant, width: width, value: value, unit: low >= 0 and high <= 1}
}

private func scalarValue(value: f32)->BakeValue => constantValue({value, value, value, value})

private func modelValue(name: string)->BakeValue => {kind: .Model, text: String.from(name)}

private func pinRule(pin: SurfacePin)->PinRule => PinRules[cast(u32, pin)]

private impl BakeValue
{
    mtd const isEvery(value: f32)->bool
    {
        if .kind != .Constant
        {
            return false
        }

        let lanes = [.value.x, .value.y, .value.z, .value.w]
        for lane in .width where lanes[lane] != value
        {
            return false
        }

        return true
    }

    mtd const isNumber()->bool => .kind == .Constant or .kind == .Texels
}

// Substrate gives a color that nothing sets the albedo of a gray card.
private func grayCardRule()->PinRule
{
    var result = pinRule(.BaseColor)
    result.value = {0.18, 0.18, 0.18, 0}
    return result
}

// The links to a front material and to a shading model are tagged structures. The others store
// their fields one after the other.
func expressionLink(package: *const Package, input: [..] const u8)->ExpressionLink fail
{
    if input.count < 8
    {
        return {landscapeExpression(package, input), 0}
    }

    let first    = Math.readLittleEndian!{u32}(input, 0)
    let second   = Math.readLittleEndian!{u32}(input, 4)
    let isNative = input.count == 8 or (input.count >= 36 and input.count <= 60 and input.count % 4 == 0)
    if isNative or first >= package.names.count or package.name(first) != "Expression"
    {
        return {landscapeExpression(package, input), second}
    }

    var result: ExpressionLink
    var reader   = Archive{bytes: input}
    var property = Property{}
    while try package.readProperty(ref reader, ref property)
    {
        if property.data.count == 4
        {
            switch package.name(property.nameIndex)
            {
            case "Expression":  result.expression = landscapeExpression(package, property.data)
            case "OutputIndex": result.output = Math.readLittleEndian!{u32}(property.data, 0)
            default: break
            }
        }
    }

    return result
}

// Reports whether a material describes its surface with Substrate.
func hasFrontMaterial(package: *const Package, input: [..] const u8)->bool fail => (try expressionLink(package, input)).expression != 0

private func graphFlag(package: *const Package, object: ObjectExport, field: string, fallback = false)->bool fail
{
    var reader = try package.objectData(object)
    try package.beginObjectProperties(ref reader)
    var property = Property{}
    while try package.readProperty(ref reader, ref property)
    {
        if package.name(property.nameIndex) == field
        {
            return property.truth
        }
    }

    return fallback
}

private func graphFloat(package: *const Package, object: ObjectExport, field: string, fallback: f32)->f32 fail
{
    var value = Archive{bytes: try landscapeExpressionProperty(package, object, field)}
    return value.bytes.count == 4 ? try finiteFloat(ref value) : fallback
}

// Returns the elements of an array of structures that are stored without tags.
func nativeElements(package: *const Package, bytes: [..] const u8)->struct {count: u32, size: u64, bytes: [..] const u8} fail
{
    if not bytes.count
    {
        return {0, 0, []}
    }

    var reader = Archive{bytes: bytes}
    let count  = try package.beginStructArray(ref reader)
    let rest   = bytes[reader.offset to]
    return {count, count ? rest.count / count : 0, rest}
}

private impl MaterialBaker
{
    mtd link(frame: *BakeScope, input: [..] const u8, depth: u32)->BakeValue fail
    {
        let source = try expressionLink(frame.package(), input)
        var value  = try .lower(frame, source, depth)
        if input.count >= 36 and
           value.width > 1 and
           value.isNumber() and
           Math.readLittleEndian!{s32}(input, 16)
        {
            var chosen: [4] bool
            for lane in 4
            {
                chosen[lane] = Math.readLittleEndian!{s32}(input, 20 + lane * 4) != 0
            }

            return .masked(value, chosen)
        }

        return #move value
    }

    mtd input(frame: *BakeScope, object: ObjectExport, field: string, depth: u32)->BakeValue fail
        => try .link(frame, try landscapeExpressionProperty(frame.package(), object, field), depth)

    // Reads an input that a constant of the expression replaces when nothing is connected.
    mtd operand(frame: *BakeScope, object: ObjectExport, field, constant: string, fallback: f32, depth: u32)->BakeValue fail
    {
        let value = try .input(frame, object, field, depth)
        return value.kind != .Missing ? value : scalarValue(try graphFloat(frame.package(), object, constant, fallback))
    }

    mtd lower(frame: *BakeScope, source: ExpressionLink, depth: u32)->BakeValue fail
    {
        if not source.expression
        {
            return {}
        }

        let key = (cast(u64, source.expression) << 32) | source.output
        if let prior = frame.values.tryFind(key)
        {
            return prior.value
        }

        if depth >= 400
        {
            return blocked("a graph that is too deep")
        }

        try checkCancellation()
        frame.values[key] = blocked("a cyclic graph")
        let value = try .expression(frame, frame.package().exports[source.expression - 1], source.output, depth + 1)
        frame.values[key] = value
        return value
    }

    // Adds an operation, or its result when every operand is constant.
    mtd apply(operator: TexelOperator, a: BakeValue, b: BakeValue = {}, c: BakeValue = {}, width = 0_u32, offset = 0_u8, lanes: [4] u8 = [0, 0, 0, 0])->BakeValue
    {
        var node   = TexelNode{operator: operator, offset: offset, lanes: lanes}
        var isText = false
        var widest = 1_u32
        var unit   = true
        var places: [3] u32
        for index in texelOperandCount(operator)
        {
            let operand = index == 0 ? ref a : index == 1 ? ref b : ref c
            switch operand.kind
            {
            case .Constant:    break
            case .Texels:      isText = true
            case .Blocked:     return deref operand
            case .Missing:     return blocked("an input that is not connected")
            case .Coordinates: isText = true
            default:
                // What another operand depends on tells more.
                for other in texelOperandCount(operator)
                {
                    let beside = other == 0 ? ref a : other == 1 ? ref b : ref c
                    if beside.kind == .Blocked
                    {
                        return deref beside
                    }
                }

                return blocked(operand.kind == .VertexNormal ? "the direction of the surface" : "a value that is not a number")
            }

            widest = Math.max(widest, operand.width)
            unit   = unit and operand.unit
        }

        node.width = cast(u8, width ? width : widest)
        if not isText
        {
            return constantValue(texelOperation(ref node, a.value, b.value, c.value), node.width)
        }

        for index in texelOperandCount(operator)
        {
            places[index] = .place(index == 0 ? ref a : index == 1 ? ref b : ref c)
        }

        node.a = places[0]
        node.b = places[1]
        node.c = places[2]
        switch operator
        {
        case .Saturate, .Step, .SmoothStep, .Fraction: unit = true

        case .Multiply, .Lerp, .Swizzle, .Append, .Minimum,
             .Maximum, .Absolute, .SquareRoot, .Power, .Round:
            break

        default: unit = false
        }

        return .push(node, unit)
    }

    mtd push(node: TexelNode, unit: bool)->BakeValue
    {
        let index = cast(u32, .program.nodes.count)
        .program.nodes.add(node)
        .units.add(unit)
        return {kind: .Texels, width: node.width, node: index, unit: unit}
    }

    mtd place(value: *const BakeValue)->u32
    {
        if value.kind == .Coordinates
        {
            let u = value.axes[0]
            let x = .push({operator: .Coordinate, a: value.set, value: {u.x, u.y, u.z, 0}}, false)
            if value.width == 1
            {
                return x.node
            }

            let v = value.axes[1]
            let y = .push({operator: .Coordinate, a: value.set, value: {v.x, v.y, v.z, 0}}, false)
            return .append(x, y).node
        }

        return value.kind == .Texels ? value.node : .push({operator: .Constant, width: cast(u8, value.width), value: value.value}, value.unit).node
    }

    mtd add(a, b: BakeValue)->BakeValue
    {
        if a.kind == .Coordinates and (b.kind == .Constant or b.kind == .Coordinates)
        {
            return addCoordinates(ref a, ref b, 1)
        }

        if b.kind == .Coordinates and a.kind == .Constant
        {
            return addCoordinates(ref b, ref a, 1)
        }

        if a.isEvery(0) and a.width <= b.width
        {
            return b
        }

        return b.isEvery(0) and b.width <= a.width ? a : .apply(.Add, a, b)
    }

    mtd subtract(a, b: BakeValue)->BakeValue
    {
        if a.kind == .Coordinates and (b.kind == .Constant or b.kind == .Coordinates)
        {
            return addCoordinates(ref a, ref b, -1)
        }

        if b.isEvery(0) and b.width <= a.width
        {
            return a
        }

        var result = .apply(.Subtract, a, b)
        result.unit = result.unit or (a.isEvery(1) and b.unit)
        if result.kind == .Texels
        {
            .units[result.node] = result.unit
        }

        return #move result
    }

    mtd multiply(a, b: BakeValue)->BakeValue
    {
        // Zero hides what the other side depends on.
        if a.isEvery(0) or b.isEvery(0)
        {
            return constantValue({}, Math.max(a.width, b.width))
        }

        if a.kind == .VertexNormal and b.kind == .Constant or a.kind == .Constant and b.kind == .VertexNormal
        {
            // A decal turns its direction to compare it with the normal of the surface it faces.
            // Keep how much a factor stretches their product.
            if .decal
            {
                return {kind: .VertexNormal, value: {a.value.x * b.value.x, 0, 0, 0}}
            }

            // The upward share of a normal lays dust or snow on a surface. A wall has none.
            let share = a.kind == .Constant ? a.value : b.value
            if share.x == 0 and share.y == 0 and Math.max(a.width, b.width) >= 3
            {
                .upright = true
                return constantValue({}, 3)
            }
        }

        if a.kind == .Coordinates and b.kind == .Constant or a.kind == .Constant and b.kind == .Coordinates
        {
            let moved = a.kind == .Coordinates ? ref a : ref b
            let scale = a.kind == .Coordinates ? ref b : ref a
            return scaleCoordinates(moved, scale.value.x, scale.value.y, scale.width)
        }

        if a.isEvery(1) and a.width <= b.width
        {
            return b
        }

        return b.isEvery(1) and b.width <= a.width ? a : .apply(.Multiply, a, b)
    }

    mtd divide(a, b: BakeValue)->BakeValue
    {
        if .decal and a.kind == .VertexNormal and b.kind == .Constant and b.value.x != 0
        {
            return {kind: .VertexNormal, value: {a.value.x / b.value.x, 0, 0, 0}}
        }

        if b.isEvery(1) and b.width <= a.width
        {
            return a
        }

        if a.kind == .Coordinates and b.kind == .Constant
        {
            return scaleCoordinates(ref a, 1 / b.value.x, 1 / b.value.y, b.width)
        }

        return .apply(.Divide, a, b)
    }

    mtd power(base, exponent: BakeValue)->BakeValue
        => base.unit and exponent.isEvery(1) ? base : .apply(.Power, base, exponent)

    mtd lerp(a, b, share: BakeValue)->BakeValue
    {
        if share.isEvery(0) and a.kind != .Missing
        {
            return a
        }

        if share.isEvery(1) and b.kind != .Missing
        {
            return b
        }

        if a.isEvery(0) and b.isEvery(1) and share.width >= Math.max(a.width, b.width)
        {
            return share
        }

        return .apply(.Lerp, a, b, share)
    }

    mtd saturate(value: BakeValue)->BakeValue => value.unit ? value : .apply(.Saturate, value)

    mtd select(condition, yes, no: BakeValue)->BakeValue
    {
        if condition.kind == .Constant and condition.width == 1
        {
            return condition.value.x != 0 ? yes : no
        }

        return .apply(.Select, condition, yes, no)
    }

    mtd swizzle(value: BakeValue, lanes: [4] u8, width: u32)->BakeValue => .apply(.Swizzle, value, width: width, lanes: lanes)

    // Keeps the chosen lanes, packed first.
    mtd masked(value: BakeValue, chosen: [4] bool)->BakeValue
    {
        if not value.isNumber() and value.kind != .Coordinates
        {
            // The upward share of a normal lays dust or snow on a surface. A wall has none.
            if value.kind == .VertexNormal and not .decal and chosen[2] and not chosen[0] and not chosen[1]
            {
                .upright = true
                return scalarValue(0)
            }

            return value.kind == .Missing ? blocked("an input that is not connected") : value
        }

        var lanes: [4] u8 = [NoTexelLane, NoTexelLane, NoTexelLane, NoTexelLane]
        var width         = 0_u32
        for lane in 4_u32 where chosen[lane]
        {
            lanes[width] = cast(u8, value.width == 1 ? 0 : lane)
            width        += 1
        }

        if not width or width == value.width
        {
            return value
        }

        if value.kind == .Coordinates
        {
            var result = value
            result.width   = Math.min(width, 2)
            result.axes[0] = value.axes[Math.min(lanes[0], 1_u8)]
            result.axes[1] = value.axes[Math.min(lanes[1], 1_u8)]
            return #move result
        }

        return .swizzle(value, width == 1 ? [lanes[0], lanes[0], lanes[0], lanes[0]] : lanes, width)
    }

    // Selects the output of an expression that offers a color, then each of its channels.
    mtd colorOutput(value: BakeValue, output: u32)->BakeValue
    {
        switch output
        {
        case 0:          return .masked(value, [true, true, true, false])
        case 1, 2, 3, 4: return .masked(value, [output == 1, output == 2, output == 3, output == 4])
        default:         return value
        }
    }

    mtd append(a, b: BakeValue)->BakeValue
    {
        if a.kind == .Coordinates and
           b.kind == .Coordinates and
           a.width == 1 and
           b.width == 1 and
           a.set == b.set
        {
            var result = a
            result.width   = 2
            result.axes[1] = b.axes[0]
            return #move result
        }

        let width = a.width + b.width
        return width > 4 ? blocked("a vector of more than four lanes") :
               .apply(.Append, a, b, width: width, offset: cast(u8, a.width))
    }

    mtd dot(a, b: BakeValue)->BakeValue
    {
        if a.kind == .Coordinates and b.kind == .Constant or a.kind == .Constant and b.kind == .Coordinates
        {
            let turned = a.kind == .Coordinates ? ref a : ref b
            let shares = a.kind == .Coordinates ? ref b : ref a
            var result = deref turned
            result.width   = 1
            result.axes[0] = turned.axes[0] * shares.value.x + (turned.width == 2 ? turned.axes[1] * shares.value.y : Vector3.Zero)
            return #move result
        }

        // A scalar fills four lanes, and counts once for each lane of the other vector.
        let width = Math.max(a.width, b.width)
        return width == 1 ? .multiply(a, b) : .apply(.Dot, .widened(a, width), .widened(b, width), width: 1)
    }

    mtd widened(value: BakeValue, width: u32)->BakeValue
    {
        return value.width != 1 or width == 1 or not value.isNumber() ? value :
               .swizzle(value, [0, 0, width >= 3 ? 0 : NoTexelLane, width == 4 ? 0 : NoTexelLane], width)
    }

    mtd bundleOf(bundle: #move PinBundle)->BakeValue
    {
        let index = cast(u32, .bundles.count)
        .bundles.add(#move bundle)
        return {kind: .Attributes, bundle: index}
    }

    mtd expression(frame: *BakeScope, object: ObjectExport, output, depth: u32)->BakeValue fail
    {
        let package = frame.package()
        var kind    = package.className(object)
        const Prefix = "MaterialExpression"
        if Utf8.startsWith(kind, Prefix)
        {
            kind = kind[Prefix.count to]
        }

        // Substrate had another name before its release.
        const Substrate = "Substrate"
        if Utf8.startsWith(kind, Substrate) or Utf8.startsWith(kind, "Strata")
        {
            let front = kind[(Utf8.startsWith(kind, Substrate) ? Substrate.count : "Strata".count) to]
            return try .front(frame, object, front, output, depth)
        }

        if Utf8.startsWith(kind, "TextureSample")
        {
            return try .sample(frame, object, output, depth)
        }

        switch kind
        {
        case "Reroute", "NamedRerouteDeclaration", "NamedRerouteUsage":
            return try .link(frame, try landscapeRerouteInput(package, object, package.className(object)), depth)

        case "FunctionInput":
            return try .argument(frame, object, depth)

        case "MaterialFunctionCall":
            return try .call(frame, object, output, depth)

        case "StaticSwitchParameter":
            return try .link(frame, try landscapeSwitchInput(package, object, .parameters), depth)

        case "StaticSwitch":
            var value = try .input(frame, object, "Value", depth)
            if value.kind == .Missing
            {
                value = scalarValue(try graphFlag(package, object, "DefaultValue") ? 1 : 0)
            }

            return value.kind == .Constant ? try .input(frame, object, value.value.x != 0 ? "A" : "B", depth) :
                   blocked("a static switch without a value")

        case "StaticBool":
            return scalarValue(try graphFlag(package, object, "Value") ? 1 : 0)

        case "StaticBoolParameter":
            let name = String.toLower(try materialGraphName(package, object, "ParameterName"), .Unicode)
            if let saved = findParameter(.parameters.switches.toSlice(), name)
            {
                return scalarValue(saved.value.factor.x)
            }

            return scalarValue(try graphFlag(package, object, "DefaultValue") ? 1 : 0)

        // A preview draws the scene of an ordinary view, at the quality of the desktop.
        case "RayTracingQualitySwitch", "PathTracingRayTypeSwitch":
            return try .input(frame, object, kind == "RayTracingQualitySwitch" ? "Normal" : "Main", depth)

        // A preview shows the first instant: time is zero unless the graph gives a number.
        case "Rotator":
            var place = try .input(frame, object, "Coordinate", depth)
            let time  = try .input(frame, object, "Time", depth)
            if time.kind != .Missing and time.kind != .Constant
            {
                return blocked("a rotation that changes over the surface")
            }

            if place.kind == .Missing
            {
                let index = try landscapeExpressionProperty(package, object, "ConstCoordinate")
                place = {kind: .Coordinates, width: 2, set: index.count ? cast(u32, index[0]) : 0, axes: [{1, 0, 0}, {0, 1, 0}]}
            }

            let angle = time.kind == .Constant ? time.value.x * try graphFloat(package, object, "Speed", 0.25) : 0
            if angle == 0 or place.kind != .Coordinates
            {
                return place
            }

            let center     = Vector2{try graphFloat(package, object, "CenterX", 0.5), try graphFloat(package, object, "CenterY", 0.5)}
            let cosine     = Math.cos(angle)
            let sine       = Math.sin(angle)
            let u          = place.axes[0] - Vector3{0, 0, center.x}
            let v          = place.axes[1] - Vector3{0, 0, center.y}
            place.axes[0]  = u * cosine - v * sine + Vector3{0, 0, center.x}
            place.axes[1]  = u * sine + v * cosine + Vector3{0, 0, center.y}
            return place

        // An unpainted mesh has a white vertex color.
        case "VertexColor":
            return .colorOutput(constantValue({1, 1, 1, 1}, 4), output)

        // Paint covers the mesh once while other textures repeat: only a shader reads both.
        case "MeshPaintTextureReplace":
            .unpainted = .unpainted or .parameters.readPaint().count != 0
            return try .input(frame, object, "Default", depth)

        case "NaniteReplace", "ShadowReplace", "LightmassReplace", "GIReplace":
            return try .input(frame, object, kind == "LightmassReplace" ? "Realtime" : "Default", depth)

        case "QualitySwitch", "FeatureLevelSwitch", "ShadingPathSwitch":
            return try .platformSwitch(frame, object, kind, depth)

        case "ShadingModel":
            let model = try materialGraphName(package, object, "ShadingModel")
            return {kind: .Model, text: model.isEmpty() ? String.from("MSM_DefaultLit") : model}

        case "MakeMaterialAttributes", "SetMaterialAttributes", "GetMaterialAttributes",
             "BreakMaterialAttributes", "BlendMaterialAttributes":
            return try .attributes(frame, object, kind, output, depth)

        case "CameraVectorWS":
            return {kind: .ViewDirection}

        case "VertexNormalWS":
            return {kind: .VertexNormal, value: {1, 0, 0, 0}}

        // A decal fades where the surface under it turns away from its direction. The texels
        // keep what it shows on a surface that faces it, and `facing` how it fades.
        case "ObjectOrientation":
            return .decal ? {kind: .VertexNormal, value: {1, 0, 0, 0}} : blocked(kind)

        case "SceneTexture":
            let id = Archive{bytes: try landscapeExpressionProperty(package, object, "SceneTextureId")}
            if .decal and id.bytes.count >= 4 and package.name(Math.readLittleEndian!{u32}(id.bytes.buffer)) == "PPI_WorldNormal"
            {
                return {kind: .VertexNormal, value: {1, 0, 0, 0}}
            }

            return blocked(kind)

        case "VertexInterpolator":
            let value = try .input(frame, object, "Input", depth)
            if value.kind == .Coordinates or value.kind == .Constant or value.kind == .Blocked or value.kind == .VertexNormal
            {
                return value
            }

            return blocked("interpolation of a vertex expression")

        case "TextureCoordinate":
            let index = try landscapeExpressionProperty(package, object, "CoordinateIndex")
            return {kind: .Coordinates, width: 2, set: index.count == 4 ? Math.readLittleEndian!{u32}(index, 0) : 0,
                    axes: [{try graphFloat(package, object, "UTiling", 1), 0, 0},
                           {0, try graphFloat(package, object, "VTiling", 1), 0}]}

        case "TextureObject", "TextureObjectParameter":
            return {kind: .Texture, text: try .texturePath(package, object)}

        default:
            return try .arithmetic(frame, object, kind, output, depth)
        }
    }

    // The nodes that compute numbers.
    mtd arithmetic(frame: *BakeScope, object: ObjectExport, kind: string, output, depth: u32)->BakeValue fail
    {
        let package = frame.package()
        switch kind
        {
        case "Constant", "ScalarParameter", "Constant2Vector",
             "Constant3Vector", "Constant4Vector", "VectorParameter":
            return try .authored(package, object, kind, output)

        case "Add", "Subtract", "Multiply", "Divide", "Min", "Max", "Fmod":
            let first  = kind == "Subtract" or kind == "Divide" ? 1_f32 : 0
            let second = kind == "Divide" ? 2_f32 : 1
            let a      = try .operand(frame, object, "A", "ConstA", first, depth)
            let b      = try .operand(frame, object, "B", "ConstB", second, depth)
            switch kind
            {
            case "Add":      return .add(a, b)
            case "Subtract": return .subtract(a, b)
            case "Multiply": return .multiply(a, b)
            case "Divide":   return .divide(a, b)
            case "Min":      return .apply(.Minimum, a, b)
            case "Max":      return .apply(.Maximum, a, b)
            default:         return .apply(.Modulo, a, b)
            }

        case "LinearInterpolate":
            return .lerp(try .operand(frame, object, "A", "ConstA", 0, depth),
                         try .operand(frame, object, "B", "ConstB", 1, depth),
                         try .operand(frame, object, "Alpha", "ConstAlpha", 0.5, depth))

        case "Power":
            return .power(try .input(frame, object, "Base", depth), try .operand(frame, object, "Exponent", "ConstExponent", 2, depth))

        case "Clamp":
            let mode  = try materialGraphName(package, object, "ClampMode")
            var value = try .input(frame, object, "Input", depth)
            let low   = try .operand(frame, object, "Min", "MinDefault", 0, depth)
            let high  = try .operand(frame, object, "Max", "MaxDefault", 1, depth)
            if mode.isEmpty() and low.isEvery(0) and high.isEvery(1)
            {
                return .saturate(value)
            }

            if mode != "CMODE_ClampMax"
            {
                value = .apply(.Maximum, value, low)
            }

            return mode == "CMODE_ClampMin" ? value : .apply(.Minimum, value, high)

        case "Remap", "MaterialXRemap":
            let value = try .input(frame, object, "Input", depth)
            let low   = try .operand(frame, object, "InputLow", "InputLowDefault", 0, depth)
            let high  = try .operand(frame, object, "InputHigh", "InputHighDefault", 1, depth)
            let start = try .operand(frame, object, "TargetLow", "TargetLowDefault", 0, depth)
            let end   = try .operand(frame, object, "TargetHigh", "TargetHighDefault", 1, depth)
            let slope = .divide(.subtract(end, start), .subtract(high, low))
            return .add(start, .multiply(.subtract(value, low), slope))

        case "DepthFade":
            // Scene depth is unavailable at bake time. Preserve opacity away from intersections.
            .depthFade = true
            return try .operand(frame, object, "InOpacity", "OpacityDefault", 1, depth)

        case "Saturate":
            return .saturate(try .input(frame, object, "Input", depth))

        case "OneMinus":
            return .subtract(scalarValue(1), try .input(frame, object, "Input", depth))

        case "Abs":
            return .apply(.Absolute, try .input(frame, object, "Input", depth))

        case "Round":
            return .apply(.Round, try .input(frame, object, "Input", depth))

        case "Floor":
            return .apply(.Floor, try .input(frame, object, "Input", depth))

        case "Ceil":
            return .apply(.Ceiling, try .input(frame, object, "Input", depth))

        case "Truncate":
            return .apply(.Truncate, try .input(frame, object, "Input", depth))

        case "Frac":
            return .apply(.Fraction, try .input(frame, object, "Input", depth))

        case "Sign":
            return .apply(.Sign, try .input(frame, object, "Input", depth))

        case "SquareRoot":
            return .apply(.SquareRoot, try .input(frame, object, "Input", depth))

        case "Normalize":
            let vector = try .input(frame, object, "VectorInput", depth)
            if vector.kind == .ViewDirection or vector.kind == .VertexNormal
            {
                return vector
            }

            return .apply(.Normalize, vector)

        case "Length":
            return .apply(.Length, try .input(frame, object, "Input", depth), width: 1)

        case "Sine", "Cosine":
            let period = try graphFloat(package, object, "Period", 1)
            let angle  = try .input(frame, object, "Input", depth)
            return .apply(kind == "Sine" ? .Sine : .Cosine,
                          period > 0 ? .multiply(angle, scalarValue(ConstF32.TwoPi / period)) : angle)

        case "DotProduct":
            let a = try .input(frame, object, "A", depth)
            let b = try .input(frame, object, "B", depth)
            if .decal and a.kind == .VertexNormal and b.kind == .VertexNormal
            {
                // The product reaches one at this cosine. One that never does fades from a surface that faces it.
                let stretch = Math.abs(a.value.x * b.value.x)
                .facing = stretch > 0 ? Math.min(1 / stretch, 1) : 0
                return scalarValue(1)
            }

            if .translucent and ((a.kind == .ViewDirection and b.kind == .VertexNormal) or
                                 (b.kind == .ViewDirection and a.kind == .VertexNormal))
            {
                .faceOn = true
                return scalarValue(1)
            }

            return .dot(a, b)

        case "CrossProduct":
            return .apply(.Cross, try .input(frame, object, "A", depth), try .input(frame, object, "B", depth), width: 3)

        case "Distance":
            let across = .subtract(try .input(frame, object, "A", depth), try .input(frame, object, "B", depth))
            return .apply(across.width == 1 ? .Absolute : .Length, across, width: 1)

        case "SphereMask":
            let across   = .subtract(try .input(frame, object, "A", depth), try .input(frame, object, "B", depth))
            let distance = .apply(across.width == 1 ? .Absolute : .Length, across, width: 1)
            let radius   = try .operand(frame, object, "Radius", "AttenuationRadius", 256, depth)
            var hardness = try .input(frame, object, "Hardness", depth)
            if hardness.kind == .Missing
            {
                hardness = scalarValue(try graphFloat(package, object, "HardnessPercent", 100) * 0.01)
            }

            // The mask is one around the center, and fades to zero at the radius.
            let inside = .subtract(scalarValue(1), .divide(distance, .apply(.Maximum, radius, scalarValue(1e-5))))
            let fade   = .apply(.Maximum, .subtract(scalarValue(1), hardness), scalarValue(1e-5))
            return .saturate(.divide(inside, fade))

        case "AppendVector":
            return .append(try .input(frame, object, "A", depth), try .input(frame, object, "B", depth))

        case "ComponentMask":
            var chosen: [4] bool
            for field, lane in ["R", "G", "B", "A"]
            {
                chosen[lane] = try graphFlag(package, object, field)
            }

            return .masked(try .input(frame, object, "Input", depth), chosen)

        case "StaticComponentMaskParameter":
            return .masked(try .input(frame, object, "Input", depth), try .parameters.channelMask(package, object))

        case "ConstantBiasScale":
            let moved = .add(try .input(frame, object, "Input", depth), scalarValue(try graphFloat(package, object, "Bias", 1)))
            return .multiply(moved, scalarValue(try graphFloat(package, object, "Scale", 0.5)))

        case "Desaturation":
            let color = try .input(frame, object, "Input", depth)
            let share = try .input(frame, object, "Fraction", depth)
            if share.isEvery(0)
            {
                return color
            }

            var stored  = Archive{bytes: try landscapeExpressionProperty(package, object, "LuminanceFactors")}
            var weights = Vector4{0.212639, 0.715169, 0.072192, 0}
            if stored.bytes.count == 16
            {
                weights = {try finiteFloat(ref stored), try finiteFloat(ref stored), try finiteFloat(ref stored), 0}
            }

            let gray = .dot(color, constantValue(weights, 3))
            return share.kind == .Missing ? gray : .lerp(color, gray, share)

        case "SmoothStep":
            return .apply(.SmoothStep, try .operand(frame, object, "Min", "ConstMin", 0, depth), try .operand(frame, object, "Max", "ConstMax", 1, depth), try .operand(frame, object, "Value", "ConstValue", 0, depth))

        case "Step":
            return .apply(.Step, try .operand(frame, object, "Y", "ConstY", 0, depth), try .operand(frame, object, "X", "ConstX", 1, depth))

        case "If":
            let a      = try .input(frame, object, "A", depth)
            let b      = try .operand(frame, object, "B", "ConstB", 0, depth)
            let above  = try .input(frame, object, "AGreaterThanB", depth)
            let below  = try .input(frame, object, "ALessThanB", depth)
            let equal  = try .input(frame, object, "AEqualsB", depth)
            let choice = .select(.apply(.Step, b, a), above, below)
            if equal.kind == .Missing
            {
                return choice
            }

            let threshold = scalarValue(try graphFloat(package, object, "EqualsThreshold", 0.00001))
            return .select(.apply(.Step, .apply(.Absolute, .subtract(a, b)), threshold), equal, choice)

        case "Custom":

            // Some engine functions wrap a value that only matters to a shader compiler.
            let code = try landscapeExpressionProperty(package, object, "Code")
            if Utf8.contains(cast(string, code), "return MakePrecise(InValue);")
            {
                var inputs   = Archive{bytes: try landscapeExpressionProperty(package, object, "Inputs")}
                let count    = try package.beginStructArray(ref inputs)
                var property = Property{}
                while count == 1 and try package.readProperty(ref inputs, ref property)
                {
                    if package.name(property.nameIndex) == "Input"
                    {
                        return try .link(frame, property.data, depth)
                    }
                }
            }

        default:
            break
        }

        return blocked(kind)
    }

    // The values written in the graph, or given by an instance of the material.
    mtd authored(package: *const Package, object: ObjectExport, kind: string, output: u32)->BakeValue fail
    {
        if (kind == "ScalarParameter" or kind == "VectorParameter") and try graphFlag(package, object, "bUseCustomPrimitiveData")
        {
            let stored = try landscapeExpressionProperty(package, object, "PrimitiveDataIndex")
            let index  = stored.count ? cast(u32, stored[0]) : 0_u32
            var placed: Vector4
            if .parameters.readPrimitive(index, kind == "ScalarParameter" ? 1 : 4, ref placed)
            {
                return kind == "ScalarParameter" ? scalarValue(placed.x) : .colorOutput(constantValue(placed, 4), output)
            }
        }

        if kind == "Constant" or kind == "ScalarParameter"
        {
            let name = String.toLower(try materialGraphName(package, object, "ParameterName"), .Unicode)
            if kind == "ScalarParameter"
            {
                if let saved = findParameter(.parameters.scalars.toSlice(), name)
                {
                    return scalarValue(saved.value.factor.x)
                }
            }

            return scalarValue(try graphFloat(package, object, kind == "Constant" ? "R" : "DefaultValue", 0))
        }

        if kind == "Constant2Vector"
        {
            let value = constantValue({try graphFloat(package, object, "R", 0), try graphFloat(package, object, "G", 0), 0, 0}, 2)
            return output ? .masked(value, [output == 1, output == 2, false, false]) : value
        }

        var stored         = Archive{bytes: try landscapeExpressionProperty(package, object, kind == "VectorParameter" ? "DefaultValue" : "Constant")}
        var value: Vector4 = kind == "VectorParameter" ? {0, 0, 0, 0} : {0, 0, 0, 1}
        if stored.bytes.count == 16
        {
            value = {try finiteFloat(ref stored), try finiteFloat(ref stored), try finiteFloat(ref stored), try finiteFloat(ref stored)}
        }
        else if kind == "Constant3Vector"
        {
            // The first packages store the lanes apart.
            value = {try graphFloat(package, object, "R", 0), try graphFloat(package, object, "G", 0), try graphFloat(package, object, "B", 0), 0}
        }

        if kind == "VectorParameter"
        {
            let name = String.toLower(try materialGraphName(package, object, "ParameterName"), .Unicode)
            if let saved = findParameter(.parameters.colors.toSlice(), name)
            {
                value = saved.value.factor
            }

            return .colorOutput(constantValue(value, 4), output)
        }

        if kind == "Constant3Vector"
        {
            return .colorOutput(constantValue({value.x, value.y, value.z, 0}, 3), output)
        }

        return output ? .colorOutput(constantValue(value, 4), output) : constantValue(value, 4)
    }

    mtd platformSwitch(frame: *BakeScope, object: ObjectExport, kind: string, depth: u32)->BakeValue fail
    {
        // The high quality, the desktop features and the deferred renderer.
        let wanted = kind == "QualitySwitch" ? 1_u32 : kind == "FeatureLevelSwitch" ? 4 : 0
        var reader = try frame.package().objectData(object)
        try frame.package().beginObjectProperties(ref reader)
        var property = Property{}
        while try frame.package().readProperty(ref reader, ref property)
        {
            if property.arrayIndex == wanted and
               frame.package().name(property.nameIndex) == "Inputs" and
               landscapeExpression(frame.package(), property.data)
            {
                return try .link(frame, property.data, depth)
            }
        }

        return try .input(frame, object, "Default", depth)
    }

    mtd texturePath(package: *const Package, object: ObjectExport)->String fail
    {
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

    mtd sample(frame: *BakeScope, object: ObjectExport, output, depth: u32)->BakeValue fail
    {
        let package = frame.package()
        let mips    = try materialGraphName(package, object, "MipValueMode")
        let source  = try materialGraphName(package, object, "SamplerSource")
        let sampler = try materialGraphName(package, object, "SamplerType")
        if not mips.isEmpty() and mips != "TMVM_None"
        {
            return blocked("a texture read at a chosen level")
        }

        let given = try .input(frame, object, "TextureObject", depth)
        if given.kind != .Missing and given.kind != .Texture
        {
            return given.kind == .Blocked ? given : blocked("an unknown texture")
        }

        var image = TexelImage{path: given.kind == .Texture ? given.text : try .texturePath(package, object)}
        if not isContentReference(image.path)
        {
            return blocked("a texture outside the content of the project")
        }

        var place = try .input(frame, object, "Coordinates", depth)
        if place.kind == .Blocked and .translucent
        {
            // Keep the sampled mask when a runtime UV offset cannot be baked.
            .defaultCoordinates = place.text
            place = {}
        }

        if place.kind == .Blocked
        {
            return place
        }

        if place.kind == .Missing
        {
            let index = try landscapeExpressionProperty(package, object, "ConstCoordinate")
            place = {kind: .Coordinates, width: 2, set: index.count ? cast(u32, index[0]) : 0, axes: [{1, 0, 0}, {0, 1, 0}]}
        }

        if place.kind != .Coordinates or place.width != 2
        {
            return blocked("transformed texture coordinates")
        }

        // A turn and a scale of the axes. A shear has no texture transform here.
        let rotation = Math.atan2(-place.axes[1].x, place.axes[0].x)
        let cosine   = Math.cos(rotation)
        let sine     = Math.sin(rotation)
        let across   = place.axes[0].x * cosine - place.axes[1].x * sine
        let down     = place.axes[0].y * sine + place.axes[1].y * cosine
        if Math.abs(place.axes[0].y - sine * down) > 1e-4 or Math.abs(place.axes[1].y - cosine * down) > 1e-4
        {
            return blocked("transformed texture coordinates")
        }

        var decoding = SampleDecoding.Values
        switch sampler.toString()
        {
        case "", "SAMPLERTYPE_Color", "SAMPLERTYPE_Grayscale",
             "SAMPLERTYPE_VirtualColor", "SAMPLERTYPE_VirtualGrayscale":
            image.color = true

        case "SAMPLERTYPE_Normal", "SAMPLERTYPE_VirtualNormal": decoding = .TangentNormal

        case "SAMPLERTYPE_Masks", "SAMPLERTYPE_LinearColor", "SAMPLERTYPE_LinearGrayscale",
             "SAMPLERTYPE_Alpha", "SAMPLERTYPE_VirtualMasks", "SAMPLERTYPE_VirtualLinearColor",
             "SAMPLERTYPE_VirtualLinearGrayscale", "SAMPLERTYPE_VirtualAlpha":
            break

        default: return blocked("an unknown texture sampler")
        }

        image.coordinate = place.set
        image.scale      = {across, down}
        image.rotation   = Math.abs(rotation) > 1e-5 ? rotation : 0

        image.clamped = source == "SSM_Clamp_WorldGroupSettings"
        image.offset  = {place.axes[0].z, place.axes[1].z}

        // Whole turns of a repeating texture change nothing.
        if not image.clamped
        {
            image.offset -= {Math.floor(image.offset.x), Math.floor(image.offset.y)}
        }
        return .colorOutput(.sampled(image, decoding), output)
    }

    // Reads each texture once, however many expressions sample it.
    mtd sampled(image: TexelImage, decoding: SampleDecoding)->BakeValue
    {
        let unit = decoding == .Values
        for ref node, index in .program.nodes where node.operator == .Sample and node.b == cast(u32, decoding)
        {
            let known = ref .program.images[node.a]
            if known.path == image.path and
               known.color == image.color and
               known.clamped == image.clamped and
               known.coordinate == image.coordinate and
               known.scale == image.scale and
               known.rotation == image.rotation and
               known.offset == image.offset
            {
                return {kind: .Texels, width: 4, node: cast(u32, index), unit: unit}
            }
        }

        .program.images.add(image)
        return .push({operator: .Sample, width: 4, a: cast(u32, .program.images.count - 1), b: cast(u32, decoding)}, unit)
    }

    mtd argument(frame: *BakeScope, object: ObjectExport, depth: u32)->BakeValue fail
    {
        if let caller = frame.parent
        {
            let call   = LandscapeCall{package: caller.package(), object: frame.call}
            let source = try landscapeCallInput(ref call, try landscapeExpressionProperty(frame.package(), object, "Id"))
            let given  = try .link(caller, source, depth)
            if given.kind != .Missing
            {
                return given
            }
        }

        if not try graphFlag(frame.package(), object, "bUsePreviewValueAsDefault")
        {
            return {}
        }

        let preview = try .input(frame, object, "Preview", depth)
        if preview.kind != .Missing
        {
            return preview
        }

        if try materialGraphName(frame.package(), object, "InputType") == "FunctionInput_MaterialAttributes"
        {
            return .bundleOf({})
        }

        var lanes: [4] f32
        let width = try materialInputDefault(frame.package(), object, lanes)
        if not width
        {
            return {}
        }
        return width == 1 ? scalarValue(lanes[0]) :
               constantValue({lanes[0], lanes[1], width >= 3 ? lanes[2] : 0, width == 4 ? lanes[3] : 0}, width)
    }

    mtd call(frame: *BakeScope, object: ObjectExport, output, depth: u32)->BakeValue fail
    {
        let package = frame.package()
        let path    = package.importPath(try package.objectReference(object, "MaterialFunction"))
        if not isContentReference(path)
        {
            return blocked("a function without a package")
        }

        if .translucent and output == 0 and path == "/Engine/Functions/Engine_MaterialFunctions01/Opacity/CameraDepthFade"
        {
            .cameraFade = true
            return scalarValue(1)
        }

        let split3 = path == "/Engine/Functions/Engine_MaterialFunctions02/Utility/BreakOutFloat3Components"
        let split4 = path == "/Engine/Functions/Engine_MaterialFunctions02/Utility/BreakOutFloat4Components"
        let make2  = path == "/Engine/Functions/Engine_MaterialFunctions02/Utility/MakeFloat2"
        if (split3 and output < 3) or (split4 and output < 4) or (make2 and output == 0)
        {
            var inputs: [2] [..] const u8 = [[], []]
            let raw = try landscapeExpressionProperty(package, object, "FunctionInputs")
            if not raw.count
            {
                return blocked("a missing vector input")
            }

            try readFunctionInputs(package, raw, inputs)
            let value = try .link(frame, inputs[0], depth + 1)
            if make2
            {
                return .append(value, try .link(frame, inputs[1], depth + 1))
            }

            return .masked(value, [output == 0, output == 1, output == 2, output == 3])
        }

        var nested: maybe *BakeScope
        if let known = frame.calls.tryFind(object.offset)
        {
            nested = known.value
        }
        else
        {
            let function = catch .function(path)
            {
                try checkCancellation()
                return blocked(Format.toString("the function '%'", path))
            }

            let opened = ref .scopes.addBack({source: function, parent: frame, call: object}).value
            frame.calls[object.offset] = opened
            nested = opened
        }

        let inner    = unwrap nested
        let outputId = try landscapeFunctionOutputId(package, object, output)
        for item in inner.package().exports where inner.package().className(item) == "MaterialExpressionFunctionOutput"
        {
            let id = try landscapeExpressionProperty(inner.package(), item, "Id")
            if outputId.count == 16 and Slice.equals(id, outputId)
            {
                return try .input(inner, item, "A", depth)
            }
        }

        return blocked(Format.toString("the function '%'", path))
    }

    mtd function(path: string)->*const Package fail
    {
        for ref known in .functions where known.path == path
        {
            return ref known.package
        }

        return ref .functions.addBack({String.from(path), try loadMountedAsset(.mounts, path)}).value.package
    }

    // The nodes that carry every attribute of a surface at once.
    mtd attributes(frame: *BakeScope, object: ObjectExport, kind: string, output, depth: u32)->BakeValue fail
    {
        let package = frame.package()
        if kind == "MakeMaterialAttributes"
        {
            var bundle: PinBundle
            for rule in PinRules
            {
                bundle.pins[cast(u32, rule.pin)] = try .input(frame, object, rule.field, depth)
            }

            return .bundleOf(#move bundle)
        }

        if kind == "BlendMaterialAttributes"
        {
            let a     = try .input(frame, object, "A", depth)
            let b     = try .input(frame, object, "B", depth)
            let share = try .operand(frame, object, "Alpha", "ConstAlpha", 0.5, depth)
            if a.kind == .Blocked or b.kind == .Blocked
            {
                return a.kind == .Blocked ? a : b
            }

            var bundle: PinBundle
            for rule in PinRules
            {
                let first  = .pin(a, rule.pin)
                let second = .pin(b, rule.pin)
                let same   = first.kind == .Missing and second.kind == .Missing
                bundle.pins[cast(u32, rule.pin)] = same ? BakeValue{} :
                                                   rule.pin == .ShadingModel ? (first.text == second.text ? first : blocked("a blend of shading models")) :
                                                   .lerp(.connected(first, rule), .connected(second, rule), share)
            }

            return .bundleOf(#move bundle)
        }

        let isSet  = kind == "SetMaterialAttributes"
        let inputs = try nativeElements(package, isSet ? try landscapeExpressionProperty(package, object, "Inputs") : [])
        let base   = isSet ? inputs.count ? try .link(frame, inputs.bytes[until inputs.size], depth) : BakeValue{} :
                     try .input(frame, object, "MaterialAttributes", depth)
        if base.kind != .Attributes and base.kind != .Missing
        {
            return base.kind == .Blocked ? base : blocked("material attributes of an unknown kind")
        }

        if kind == "BreakMaterialAttributes"
        {
            for rule in PinRules where rule.output == output
            {
                return .connected(.pin(base, rule.pin), rule)
            }

            return blocked("a custom material attribute")
        }

        let field = isSet ? "AttributeSetTypes" : "AttributeGetTypes"
        let types = try nativeElements(package, try landscapeExpressionProperty(package, object, field))
        if kind == "GetMaterialAttributes"
        {
            if output == 0
            {
                return base.kind == .Missing ? .bundleOf({}) : base
            }

            for rule in PinRules where output <= types.count and Math.readLittleEndian!{u32}(types.bytes, (output - 1) * types.size) == rule.guid
            {
                return .connected(.pin(base, rule.pin), rule)
            }

            return blocked("a custom material attribute")
        }

        var bundle = base.kind == .Attributes ? .bundles[base.bundle] : PinBundle{}
        for index in Math.min(types.count, inputs.count - 1) where inputs.count
        {
            let at    = (index + 1) * inputs.size
            let value = try .link(frame, inputs.bytes[at until at + inputs.size], depth)
            for rule in PinRules where value.kind != .Missing and Math.readLittleEndian!{u32}(types.bytes, index * types.size) == rule.guid
            {
                let current = ref bundle.pins[cast(u32, rule.pin)]
                // Preserve the actual underlying surface for a preview when a
                // spatial override cannot be evaluated. Keep the override blocked
                // during graph evaluation so other expressions never bake it as exact.
                var replacement = value
                if value.kind == .Blocked and (rule.pin == .BaseColor or rule.pin == .Normal or rule.pin == .Roughness)
                {
                    if current.isNumber()
                    {
                        .inherited.add(deref current)
                        replacement.inherited = cast(u32, .inherited.count)
                    }
                    else if current.inherited
                    {
                        replacement.inherited = current.inherited
                    }
                }
                deref current = #move replacement
            }
        }

        return .bundleOf(#move bundle)
    }

    mtd const pin(value: BakeValue, pin: SurfacePin)->BakeValue
        => value.kind == .Attributes ? .bundles[value.bundle].pins[cast(u32, pin)] : BakeValue{}

    // Gives an attribute without a connection the value Unreal defines for it.
    mtd const connected(value: BakeValue, rule: PinRule)->BakeValue
    {
        return value.kind != .Missing ? value :
               rule.pin == .ShadingModel ? value : constantValue(rule.value, rule.width)
    }

    // The Substrate nodes that describe a surface. The attributes they set are those of the legacy
    // model, whose parameters every slab of a single layer has.
    mtd front(frame: *BakeScope, object: ObjectExport, kind: string, output, depth: u32)->BakeValue fail
    {
        let package = frame.package()
        switch kind
        {
        case "LegacyConversion":
            var bundle: PinBundle
            for rule in PinRules
            {
                let field = rule.pin == .Subsurface ? "SubSurfaceColor" : rule.field
                let value = try .input(frame, object, field, depth)
                bundle.pins[cast(u32, rule.pin)] = .connected(value, rule)
            }

            let model = ref bundle.pins[cast(u32, SurfacePin.ShadingModel)]
            if model.kind == .Missing
            {
                let chosen = try materialGraphName(package, object, "ShadingModelOverride")
                deref model = modelValue(chosen.isEmpty() ? "MSM_DefaultLit" : chosen.toString())
            }

            return .bundleOf(#move bundle)

        case "SlabBSDF":
            return try .slab(frame, object, depth)

        case "UnlitBSDF":
            var bundle: PinBundle
            bundle.pins[cast(u32, SurfacePin.Emissive)]     = .connected(try .input(frame, object, "EmissiveColor", depth), pinRule(.Emissive))
            bundle.pins[cast(u32, SurfacePin.ShadingModel)] = modelValue("MSM_Unlit")
            return (try .input(frame, object, "TransmittanceColor", depth)).kind == .Missing ? .bundleOf(#move bundle) :
                   blocked("a colored transmittance")

        case "ConvertToDecal":
            let decal    = try .input(frame, object, "DecalMaterial", depth)
            let coverage = try .input(frame, object, "Coverage", depth)
            if decal.kind != .Attributes
            {
                return decal
            }

            var bundle = .bundles[decal.bundle]
            bundle.pins[cast(u32, SurfacePin.Opacity)] = .connected(coverage, pinRule(.Opacity))
            return .bundleOf(#move bundle)

        case "MetalnessToDiffuseAlbedoF0":

            // Read alone, each output is the color it computes.
            let base     = .connected(try .input(frame, object, "BaseColor", depth), grayCardRule())
            let metallic = .connected(try .input(frame, object, "Metallic", depth), pinRule(.Metallic))
            let specular = .connected(try .input(frame, object, "Specular", depth), pinRule(.Specular))
            switch output
            {
            case 0:  return .multiply(base, .subtract(scalarValue(1), metallic))
            case 1:  return .lerp(.multiply(specular, scalarValue(0.08)), base, metallic)
            default: return blocked("SubstrateMetalnessToDiffuseAlbedoF0")
            }

        default:
            return blocked(Format.toString("Substrate%", kind))
        }
    }

    mtd slab(frame: *BakeScope, object: ObjectExport, depth: u32)->BakeValue fail
    {
        let package = frame.package()
        var bundle: PinBundle
        bundle.pins[cast(u32, SurfacePin.ShadingModel)] = modelValue("MSM_DefaultLit")
        let color = try expressionLink(package, try landscapeExpressionProperty(package, object, "DiffuseAlbedo"))
        let front = try expressionLink(package, try landscapeExpressionProperty(package, object, "F0"))
        if color.expression and
           color.expression == front.expression and
           color.output == 0 and
           front.output == 1 and
           Utf8.endsWith(package.className(package.exports[color.expression - 1]), "MetalnessToDiffuseAlbedoF0")
        {
            // The slab only splits what the metallic model holds.
            let split = package.exports[color.expression - 1]
            for rule in [grayCardRule(), pinRule(.Metallic), pinRule(.Specular)]
            {
                bundle.pins[cast(u32, rule.pin)] = .connected(try .input(frame, split, rule.field, depth), rule)
            }
        }
        else
        {
            let albedo = try .input(frame, object, "DiffuseAlbedo", depth)
            let mirror = try .input(frame, object, "F0", depth)
            bundle.pins[cast(u32, SurfacePin.BaseColor)] = .connected(albedo, grayCardRule())
            bundle.pins[cast(u32, SurfacePin.Metallic)]  = scalarValue(0)
            bundle.pins[cast(u32, SurfacePin.Specular)]  = mirror.kind == .Missing ? scalarValue(0.5) : .divide(mirror, scalarValue(0.08))
        }

        for rule in [pinRule(.Roughness), pinRule(.Anisotropy), pinRule(.Emissive), pinRule(.Normal), pinRule(.Tangent)]
        {
            bundle.pins[cast(u32, rule.pin)] = .connected(try .input(frame, object, rule.field, depth), rule)
        }

        // What the metallic model has no place for must have no effect.
        let neutral: [5] f32 = [0, 0, 0, 1, 1]
        for field, index in ["FuzzAmount", "SecondRoughnessWeight", "SSSMFP", "F90", "GlintValue"]
        {
            let value = try .input(frame, object, field, depth)
            if value.kind != .Missing and not value.isEvery(neutral[index])
            {
                bundle.problem = Format.toString("Prism has no equivalent of the input '%' of a Substrate slab.", field)
            }
        }

        return .bundleOf(#move bundle)
    }
}

// Gives a single coordinate the lanes of the vector it is combined with.
private func widenedCoordinates(value: *const BakeValue, width: u32)->BakeValue
{
    var result = deref value
    if value.width == 1 and width > 1
    {
        result.width   = 2
        result.axes[1] = value.axes[0]
    }

    return #move result
}

private func scaleCoordinates(value: *const BakeValue, scaleU, scaleV: f32, width: u32)->BakeValue
{
    var result = widenedCoordinates(value, width)
    result.axes[0] = result.axes[0] * scaleU
    result.axes[1] = result.axes[1] * scaleV
    return #move result
}

// Adds `other` to `value`, `share` times.
private func addCoordinates(value, other: *const BakeValue, share: f32)->BakeValue
{
    if other.kind == .Coordinates and other.set != value.set
    {
        return blocked("a mix of texture coordinates")
    }

    var result = widenedCoordinates(value, other.width)
    let moved  = other.kind == .Coordinates ? widenedCoordinates(other, value.width) :
                 BakeValue{axes: [{0, 0, other.value.x}, {0, 0, other.value.y}]}
    result.axes[0] += moved.axes[0] * share
    result.axes[1] += moved.axes[1] * share
    return #move result
}

// What a graph gives a surface once it is evaluated.
struct MaterialBake
{
    values:   [SurfaceInputCount] SurfaceValue
    blockedProblem: [ShaderInputCount] u32     // One-based problem index superseded by a translated shader output.
    spatialProblems: u64     // One bit per problem about the place of a pixel or the way to the eye, which a shader knows.
    known:    u32     // One bit per input of `values` the graph gives.
    foliage:  SurfaceValue     // Backlit color of a two-sided leaf.
    specular: SurfaceValue     // Share of the reflection at normal incidence, over 0.08.
    unlit:    bool
    facing:   f32                // Of a decal, as [[Prism.Decal.facing]].
    problems: Array!{String}     // What keeps an input approximate, one sentence each.
}

private impl MaterialBake
{
    // Marks the problem that comes next.
    mtd addSpatialMark()
    {
        if .problems.count < 64
        {
            .spatialProblems |= 1_u64 << .problems.count
        }
    }
}

// The shading model of a flat surface of water, over a volume that the scene behind it bounds.
const LiquidModel = "MSM_SingleLayerWater"

// What the water under such a surface does to the light, per meter.
struct LiquidMedium
{
    scattering: Vector3
    absorption: Vector3
    isKnown:    bool
}

// Reads the medium of the water that the graph of a material of the model [[LiquidModel]] describes.
func readLiquid(mounts: *ProjectMounts, package: *const Package, parameters: *const MaterialParameters)->LiquidMedium fail
{
    const PerMeter = 100_f32
    var result = LiquidMedium{isKnown: true}
    var baker  = MaterialBaker{mounts: mounts, parameters: parameters}
    let frame  = ref baker.scopes.addBack({source: package}).value
    for object in package.exports where package.className(object) == "MaterialExpressionSingleLayerWaterMaterialOutput"
    {
        var reader = try package.objectData(object)
        try package.beginObjectProperties(ref reader)
        var property = Property{}
        while try package.readProperty(ref reader, ref property)
        {
            let name = package.name(property.nameIndex)
            if name != "ScatteringCoefficients" and name != "AbsorptionCoefficients"
            {
                continue
            }

            let value = try baker.link(frame, property.data, 0)
            if value.kind != .Constant
            {
                result.isKnown = result.isKnown and value.kind == .Missing
                continue
            }

            let rate = Vector3{Math.max(value.value.x, 0), Math.max(value.value.y, 0), Math.max(value.value.z, 0)} * PerMeter
            if name == "ScatteringCoefficients"
            {
                result.scattering = rate
            }
            else
            {
                result.absorption = rate
            }
        }
    }

    return result
}

// What the settings of a material say about its graph.
struct BakeSettings
{
    alphaMode:     Prism.AlphaMode
    blend:         String
    model:         String
    attributes:    bool     // One pin carries all the attributes.
    tangentNormal: bool
}

private enum BakeUse
{
    Color
    Emission
    Scalar
    Normal
}

// Evaluates the inputs of `object`. Its editor data holds them in recent packages.
func bakeMaterial(mounts: *ProjectMounts, package: *const Package, object: ObjectExport, parameters: *const MaterialParameters, settings: BakeSettings)->struct {bake: MaterialBake, front: bool} fail
{
    var baker = MaterialBaker{mounts: mounts, parameters: parameters, translucent: settings.alphaMode == .Blend}
    let frame = ref baker.scopes.addBack({source: package}).value

    // The editor data can come before the material that states its domain.
    let stated = Archive{bytes: try landscapeExpressionProperty(package, object, "MaterialDomain")}
    if stated.bytes.count >= 4
    {
        baker.decal = package.name(Math.readLittleEndian!{u32}(stated.bytes.buffer)) == "MD_DeferredDecal"
    }

    var root:  PinBundle
    var front: BakeValue
    var domain = ""
    for owner in package.exports
        where (owner.offset == object.offset and owner.nameIndex == object.nameIndex) or
              package.className(owner) == "MaterialEditorOnlyData"
    {
        var reader = try package.objectData(owner)
        try package.beginObjectProperties(ref reader)
        var property = Property{}
        while try package.readProperty(ref reader, ref property)
        {
            let name = package.name(property.nameIndex)
            switch name
            {
            case "MaterialDomain":
                var value = Archive{bytes: property.data}
                domain = package.name(try value.number!{u32}())

            case "FrontMaterial":
                front = try baker.link(frame, property.data, 0)

            case "MaterialAttributes":
                if settings.attributes
                {
                    let given = try baker.link(frame, property.data, 0)
                    front = front.kind == .Missing ? given : front
                }

            default:
                for rule in PinRules where name == rule.field or (rule.pin == .ShadingModel and name == "ShadingModels")
                {
                    if not settings.attributes and package.name(property.typeIndex) == "StructProperty"
                    {
                        root.pins[cast(u32, rule.pin)] = try baker.link(frame, property.data, 0)
                    }
                }
            }
        }
    }

    // A front material replaces the pins of the surface, and leaves those of the geometry.
    var pins: PinBundle
    let isFront = front.kind != .Missing
    for rule in PinRules
    {
        let index = cast(u32, rule.pin)
        let outer = rule.pin == .OpacityMask or
                    rule.pin == .Occlusion or
                    rule.pin == .Offset or
                    rule.pin == .Depth or
                    rule.pin == .Refraction
        let inner = settings.attributes or not outer
        pins.pins[index] = isFront and inner ? baker.pin(front, rule.pin) : root.pins[index]
        if isFront and (not inner or front.kind == .Attributes)
        {
            pins.pins[index] = baker.connected(pins.pins[index], rule)
        }
    }

    var bake = baker.resolve(ref pins, settings, domain == "MD_DeferredDecal")
    bake.facing = baker.facing
    if domain != "" and domain != "MD_Surface" and domain != "MD_DeferredDecal"
    {
        bake.problems.add(Format.toString("Prism draws no material of the domain %.", domain))
    }

    if front.kind == .Attributes and not baker.bundles[front.bundle].problem.isEmpty()
    {
        bake.problems.add(baker.bundles[front.bundle].problem)
    }
    else if isFront and front.kind != .Attributes
    {
        bake.problems.add(Format.toString("Front material needs %.", front.kind == .Blocked ? front.text.toString() : "a surface"))
    }

    if not baker.defaultCoordinates.isEmpty()
    {
        bake.addSpatialMark()
        bake.problems.add(Format.toString("Texture samples use the default UVs because their coordinates need %.", baker.defaultCoordinates))
    }

    if baker.cameraFade
    {
        bake.addSpatialMark()
        bake.problems.add("The static preview evaluates camera depth fade beyond its fade distance.")
    }

    if baker.unpainted
    {
        bake.addSpatialMark()
        bake.problems.add("The paint of the mesh is missing.")
    }

    if baker.upright
    {
        bake.addSpatialMark()
        bake.problems.add("What the upward faces show is missing.")
    }

    if baker.faceOn
    {
        bake.addSpatialMark()
        bake.problems.add("The static preview evaluates the viewing angle at normal incidence.")
    }

    if baker.depthFade
    {
        bake.problems.add("Depth fade uses the opacity away from surface intersections.")
    }

    return {#move bake, isFront}
}

private impl MaterialBaker
{
    mtd resolve(bundle: *const PinBundle, settings: BakeSettings, decal: bool)->MaterialBake
    {
        var result: MaterialBake
        let model = ref bundle.pins[cast(u32, SurfacePin.ShadingModel)]
        let name  = model.kind == .Model ? model.text.toString() : settings.model.toString()
        result.unlit = name == "MSM_Unlit"
        if model.kind == .Blocked
        {
            result.problems.add(Format.toString("Shading model needs %.", model.text))
        }
        else if not decal and name == "MSM_TwoSidedFoliage"
        {
            .convert(ref result, bundle, .Subsurface, .Subsurface, .Color)
        }
        else if not decal and
                name != "" and
                name != "MSM_DefaultLit" and
                name != "MSM_Unlit" and
                name != LiquidModel and
                name != "MSM_FromMaterialExpression"
        {
            result.problems.add(Format.toString("Prism has no equivalent of the shading model %.", name))
        }

        switch settings.blend.toString()
        {
        case "BLEND_Additive", "BLEND_Modulate", "BLEND_AlphaComposite", "BLEND_AlphaHoldout": result.problems.add(Format.toString("Prism has no equivalent of the blend mode %.", settings.blend))
        default: break
        }

        .convert(ref result, bundle, .Emissive, result.unlit ? .BaseColor : .Emissive, .Emission)
        if not result.unlit
        {
            .convert(ref result, bundle, .BaseColor, .BaseColor, .Color)
            .convert(ref result, bundle, .Metallic, .Metallic, .Scalar)
            .convert(ref result, bundle, .Roughness, .Roughness, .Scalar)
            .convert(ref result, bundle, .Specular, .Specular, .Color)
            .convert(ref result, bundle, .Occlusion, .Occlusion, .Scalar)
            let normal = ref bundle.pins[cast(u32, SurfacePin.Normal)]
            if not settings.tangentNormal and normal.kind != .Missing
            {
                result.problems.add("Normal needs a map in world space.")
            }
            else
            {
                .convert(ref result, bundle, .Normal, .Normal, .Normal)
            }

            .requireConstant(ref result, bundle, .Anisotropy, 0)
        }

        if settings.alphaMode == .Blend or name == LiquidModel
        {
            .convert(ref result, bundle, .Opacity, .Opacity, .Scalar)
            if settings.alphaMode == .Blend and not decal
            {
                .requireConstant(ref result, bundle, .Refraction, 1)
            }
        }

        if settings.alphaMode == .Mask
        {
            .convert(ref result, bundle, .OpacityMask, .OpacityMask, .Scalar)
        }

        .requireConstant(ref result, bundle, .Offset, 0)
        .requireConstant(ref result, bundle, .Depth, 0)
        return #move result
    }

    mtd requireConstant(result: *MaterialBake, bundle: *const PinBundle, pin: SurfacePin, neutral: f32)
    {
        let value = ref bundle.pins[cast(u32, pin)]
        let rule  = pinRule(pin)
        if value.kind == .Missing or
           value.isEvery(neutral) or
           (pin == .Refraction and value.kind == .Constant and value.value.x == neutral)
        {
            return
        }

        if pin == .Offset
        {
            result.problems.add(String.from("The material's world position offset could not be translated for the vertex stage."))
            result.blockedProblem[cast(u32, SurfaceInput.Offset)] = cast(u32, result.problems.count)
            return
        }

        result.problems.add(value.kind == .Blocked ? Format.toString("% needs %.", rule.label, value.text) :
                            Format.toString("Prism has no equivalent of the input '%'.", rule.label))
    }

    mtd convert(result: *MaterialBake, bundle: *const PinBundle, pin: SurfacePin, slot: SurfaceInput, use: BakeUse)
    {
        var value = ref bundle.pins[cast(u32, pin)]
        if value.kind == .Missing
        {
            return
        }

        let label = pinRule(pin).label
        if value.kind == .Blocked
        {
            result.problems.add(Format.toString("% needs %.", label, value.text))
            if slot != .Unknown
            {
                result.blockedProblem[cast(u32, slot)] = cast(u32, result.problems.count)
            }
            if not value.inherited
            {
                return
            }

            value = ref .inherited[value.inherited - 1]
        }

        if not value.isNumber()
        {
            result.problems.add(Format.toString("% is not a number.", label))
            return
        }

        var surface = SurfaceValue{present: true}
        if value.kind == .Constant
        {
            let given = ref value.value
            surface.factor = use == .Scalar ? {given.x, given.x, given.x, given.x} : {given.x, given.y, given.z, 1}
            if pin == .Occlusion and value.value.x != 1
            {
                result.problems.add("Prism has no equivalent of a constant ambient occlusion.")
                return
            }

            if use == .Normal
            {
                // A flat normal is the one of the mesh.
                surface.present = false
                if value.value.x != 0 or value.value.y != 0
                {
                    result.problems.add("Normal is tilted without a map.")
                    return
                }
            }
        }
        else if not .readTexels(value.node, pin, use, ref surface)
        {
            let reason = use == .Emission and not .units[value.node] ? "an emission beyond one" : "textures with different coordinates"
            result.problems.add(Format.toString("% needs %.", label, reason))
            if slot != .Unknown
            {
                result.blockedProblem[cast(u32, slot)] = cast(u32, result.problems.count)
            }
            return
        }

        if pin == .Subsurface
        {
            result.foliage = #move surface
        }
        else if pin == .Specular
        {
            result.specular = #move surface
        }
        else
        {
            result.values[cast(u32, slot)] = #move surface
            result.known |= 1_u32 << cast(u32, slot)
        }
    }

    // Describes the texels of `root` as a texture and a factor, or as an image to compute.
    mtd readTexels(root: u32, pin: SurfacePin, use: BakeUse, result: *SurfaceValue)->bool
    {
        var node = root
        while use != .Normal and pin != .Occlusion and .program.nodes[node].operator == .Multiply
        {
            // A constant stays out of the image, which several materials can then share. The
            // factor of an occlusion map weakens it instead.
            let product  = .program.nodes[node]
            let first    = ref .program.nodes[product.a]
            let second   = ref .program.nodes[product.b]
            let texels   = first.operator == .Constant ? product.b : product.a
            let factor   = first.operator == .Constant ? first.value : second.value
            let known    = first.operator == .Constant or second.operator == .Constant
            let small    = use == .Emission or factor.x <= 1 and factor.y <= 1 and factor.z <= 1
            let positive = factor.x >= 0 and factor.y >= 0 and factor.z >= 0
            let scalar   = use != .Scalar or (factor.x == factor.y and factor.x == factor.z)
            if not known or
               not small or
               not positive or
               not scalar or
               not .units[texels] or
               .program.nodes[texels].width < product.width
            {
                break
            }

            result.factor = result.factor * Vector4{factor.x, factor.y, factor.z, use == .Scalar ? factor.x : 1}
            node = texels
        }

        if use == .Emission and not .units[node]
        {
            return false
        }

        var program = .program.extracted(node)

        // Textures that read one set of coordinates in different ways are composed over the set
        // itself: the image then covers one turn of the coordinates of the mesh.
        if not program.hasOneLayout()
        {
            if not program.hasOneSet()
            {
                return false
            }

            result.texture    = program.images[0].path
            result.coordinate = program.images[0].coordinate
            result.texels     = #move program
            return true
        }

        let image = ref program.images[0]
        result.texture          = image.path
        result.coordinate       = image.coordinate
        result.clamped          = image.clamped
        result.transform.scale  = image.scale
        result.transform.offset = image.offset
        result.transform.rotation = Angle.fromRadians(image.rotation)
        if program.nodes.count == 2 and program.nodes[1].operator == .Swizzle
        {
            let lanes  = program.nodes[1].lanes
            let isMap  = program.nodes[0].b == cast(u32, SampleDecoding.TangentNormal)
            let isFull = lanes[0] == 0 and lanes[1] == 1 and lanes[2] == 2
            if isFull and isMap == (use == .Normal) and use != .Scalar
            {
                return true
            }

            if use == .Scalar and not isMap and not image.color
            {
                result.channel       = lanes[0]
                result.singleChannel = true
                return true
            }
        }

        result.texels = #move program
        return true
    }
}
