#global namespace Usd

using Core, Core.Math

// A read index that names no texture: the signal is a constant.
const NoRead = Swag.U32.Max

// Evaluations one material can ask for, so that a network whose nodes share their inputs cannot
// take exponential time.
private const MaxSteps = 4096_u32

// Nodes and interfaces a connection can go through.
private const MaxDepth = 64_u32

// How the texels of a file become numbers.
enum SourceColorSpace: u8
{
    Auto     // Whatever the material input expects: sRGB for a color, linear data for the rest.
    Raw      // Used as they are.
    Srgb     // Decoded to linear.
}

// Texture coordinates computed from a primvar, in USD's orientation: V goes up.
//
// `u' = uu * u + uv * v + u0` and `v' = vu * u + vv * v + v0`.
struct CoordinateMap
{
    primvar: String
    uu:      f64 = 1
    uv:      f64
    u0:      f64
    vu:      f64
    vv:      f64 = 1
    v0:      f64
}

// One texture node of a material: the file, how it is addressed and what stands in for it.
struct TextureRead
{
    path:        String
    colorSpace:  SourceColorSpace
    wrapS:       TextureWrap
    wrapT:       TextureWrap
    coordinates: CoordinateMap
    fallback:    [4] f32     // Value of the node when the file cannot be read, if `hasFallback`.
    hasFallback: bool
}

// The value of a material input: up to four numbers, constant or read from one texture.
//
// Component `i` is `texel[channels[i]] * scale[i] + offset[i]`, on texels decoded to linear.
// A constant has its value in `offset`.
struct Signal
{
    read:       u32     = NoRead     // Index in `ShaderGraph.reads`.
    channels:   [4] u8  = [0, 1, 2, 3]
    scale:      [4] f32
    offset:     [4] f32 = [0, 0, 0, 1]
    isAuthored: bool     // Whether the material gives this input a value.
}

impl Signal
{
    func constant(x, y, z: f32, w = 1_f32)->Signal => {offset: [x, y, z, w], isAuthored: true}
    func scalar(value: f32)->Signal => constant(value, value, value, value)

    mtd const isTextured()->bool => .read != NoRead
    mtd const color()->Vector3 => {.offset[0], .offset[1], .offset[2]}

    // Returns the signal whose every component is component `index` of this one.
    mtd const component(index: u32)->Signal
    {
        var result = Signal{read: .read, isAuthored: .isAuthored}
        for i in 4
        {
            result.channels[i] = .channels[index]
            result.scale[i]    = .scale[index]
            result.offset[i]   = .offset[index]
        }

        return result
    }

    // Returns the signal multiplied, then offset, component by component.
    mtd const mapped(factor, added: [4] f32)->Signal
    {
        var result: #returntype = deref me
        for i in 4
        {
            result.scale[i]  *= factor[i]
            result.offset[i] = result.offset[i] * factor[i] + added[i]
        }

        return result
    }

    mtd const scaled(factor: f32)->Signal => .mapped([factor, factor, factor, factor], [0, 0, 0, 0])
}

// Evaluates the inputs of the shader network of one material.
struct ShaderGraph
{
    builder: *SceneBuilder
    reads:   Array!{TextureRead}
    readsDisplayColor: bool
    steps:   u32
    factors: bool                     // Whether a product of two textures leaves the second one in `other`.
    other:   Signal                   // The second texture of the last such product, not authored without one.
    cutoff:  f32                      // Opacity below which a comparison node hides the surface, zero without one.
    unknown: Array!{String}           // Nodes that were not understood: what they feed is wrong.
    lost:    Array!{String}           // Features understood that a scene cannot hold.
    code:    f64                      // Time code the inputs are read at.
    sampled: Array!{SampledInput}     // Inputs with time samples met so far.
}

// An input whose attribute has time samples.
struct SampledInput
{
    property: *const Property
    varies:   bool     // Whether its samples differ.
}

impl TextureRead
{
    mtd const matches(other: TextureRead)->bool
    {
        return .path == other.path and
               .colorSpace == other.colorSpace and
               .wrapS == other.wrapS and
               .wrapT == other.wrapT and
               .hasFallback == other.hasFallback and
               .fallback == other.fallback and
               .coordinates.matches(other.coordinates)
    }
}

impl CoordinateMap
{
    mtd const matches(other: CoordinateMap)->bool
    {
        return .primvar == other.primvar and
               .uu == other.uu and
               .uv == other.uv and
               .u0 == other.u0 and
               .vu == other.vu and
               .vv == other.vv and
               .v0 == other.v0
    }

    // Applies this map after `first`.
    mtd const after(first: CoordinateMap)->CoordinateMap
    {
        return {
            first.primvar,
            .uu * first.uu + .uv * first.vu,
            .uu * first.uv + .uv * first.vv,
            .uu * first.u0 + .uv * first.v0 + .u0,
            .vu * first.uu + .vv * first.vu,
            .vu * first.uv + .vv * first.vv,
            .vu * first.u0 + .vv * first.v0 + .v0}
    }

    // Makes the map that scales, rotates counter-clockwise by `degrees`, then translates.
    func fromParts(scaleU, scaleV, degrees, u0, v0: f64)->CoordinateMap
    {
        // The usual quarter turns stay exact.
        let turns  = degrees / 90
        let exact  = turns == Math.floor(turns)
        let sine   = Math.sin(Math.toRadians(degrees))
        let cosine = Math.cos(Math.toRadians(degrees))
        let s      = exact ? Math.round(sine) : sine
        let c      = exact ? Math.round(cosine) : cosine
        return {"", c * scaleU, -s * scaleV, u0, s * scaleU, c * scaleV, v0}
    }

    // Returns the same map for coordinates whose V goes down, before and after it.
    //
    // With `v = 1 - w`, the linear part keeps its diagonal and changes the sign of the rest.
    mtd const toTextureTransform()->TextureTransform
    {
        var result = TextureTransform.ofAxes(.uu, -.uv, -.vu, .vv)
        result.offset = {cast(f32, .u0 + .uv), cast(f32, 1 - .vv - .v0)}
        return result
    }
}

impl ShaderGraph
{
    // Forgets the surface read so far, to read it as it is at `code`. The inputs with time samples
    // stay known.
    mtd restart(code: f64)
        where ends .lost
        where ends .reads
        where ends .unknown
    {
        .code   = code
        .steps  = 0
        .cutoff = 0
        .other  = {}
        .readsDisplayColor = false
        .reads.clear()
        .unknown.clear()
        .lost.clear()
    }

    // Reports whether an input met so far changes in time.
    mtd const isMoving()->bool
    {
        for input in .sampled where input.varies
        {
            return true
        }

        return false
    }

    // Reports whether the value of input `name` of shader `prim` changes in time.
    mtd varies(prim: u32, name: string)->bool
        where ends .sampled
    {
        if let property = .inputAttribute(prim, name)
        {
            return .isAnimated(property)
        }

        return false
    }

    // Returns the time codes, increasing, where an animated input has a sample.
    mtd const sampleCodes()->Array!{f64}
    {
        var samples: Array!{f64}
        for input in .sampled where input.varies
        {
            samples.add(input.property.samples.times[0 until input.property.sampleCount()])
        }

        samples.sort()
        var result: #returntype
        for code in samples where Math.isFinite(code) and (result.isEmpty() or code > result.back())
        {
            result.add(code)
        }

        return result
    }

    // Records that a node of the network was not understood.
    mtd ignore(node: string)
        where ends .unknown
    {
        .unknown.add(node)
    }

    // Records that a feature of the surface has no place in a scene.
    mtd lose(feature: string)
        where ends .lost
    {
        .lost.add(feature)
    }

    // Lists what the network lost in the scene.
    mtd report()
    {
        for list in [ref .unknown, ref .lost]
        {
            for feature in deref list
            {
                .builder.ignore(deref feature)
            }
        }
    }

    // Returns the material that holds the shader `prim`, or `prim` itself without one.
    mtd const materialOf(prim: u32)->u32
    {
        var current = prim
        while current != NoPrim
        {
            if .builder.stage.prims[current].typeName == "Material"
            {
                return current
            }

            current = .builder.stage.prims[current].parent
        }

        return prim
    }

    // Returns the value of input `name` of shader `prim`, not authored when it has none.
    mtd input(prim: u32, name: string)->Signal
        where ends .sampled
    {
        let attribute = Format.toString("inputs:%", name)
        return .evaluate(prim, attribute, 0)
    }

    // Returns input `name` of shader `prim`, or a constant of `fallback` in every component.
    mtd scalarInput(prim: u32, name: string, fallback: f32)->Signal
        where ends .sampled
    {
        let signal = .input(prim, name)
        return signal.isAuthored ? signal.component(0) : defaultScalar(fallback)
    }

    // Returns input `name` of shader `prim`, or the constant color `fallback`.
    mtd colorInput(prim: u32, name: string, fallback: Vector3)->Signal
        where ends .sampled
    {
        let signal = .input(prim, name)
        return signal.isAuthored ? signal : Signal{offset: [fallback.x, fallback.y, fallback.z, 1]}
    }

    // Returns the attribute that gives input `name` of shader `prim` its constant value, through
    // the interfaces of the enclosing networks.
    mtd const inputAttribute(prim: u32, name: string)->maybe *const Property
    {
        return .sourceAttribute(prim, Format.toString("inputs:%", name))
    }

    // Returns the constant text of input `name` of shader `prim`, or `fallback`.
    mtd inputText(prim: u32, name, fallback: string)->string
    {
        if let property = .inputAttribute(prim, name)
        {
            if let value = constantValue(property) where value.text().count > 0
            {
                if .isAnimated(property)
                {
                    .builder.ignore(Format.toString("UsdShade.%.timeSamples", property.name))
                }

                return value.text()
            }
        }

        return fallback
    }

    // Returns the first number of the constant value of input `name`, or `fallback`.
    mtd inputNumber(prim: u32, name: string, fallback: f64, index: u64 = 0)->f64
        where ends .sampled
    {
        if let property = .inputAttribute(prim, name)
        {
            if .isAnimated(property)
            {
                let numbers = property.numbersAt(.code)
                return index < numbers.count and Math.isFinite(numbers[index]) ? numbers[index] : fallback
            }

            if let value = constantValue(property) where index < value.count() * elementLayout(value.type).count
            {
                let number = value.number(index)
                return Math.isFinite(number) ? number : fallback
            }
        }

        return fallback
    }

    // Returns the shader connected to the output `name` of material or network `prim`, or `NoPrim`.
    mtd const outputShader(prim: u32, name: string)->u32
    {
        var owner    = prim
        var property = String.from(name)
        for MaxDepth
        {
            let next = .connection(owner, property)
            if next.prim == NoPrim
            {
                return NoPrim
            }

            if .isShader(next.prim)
            {
                return next.prim
            }

            owner    = next.prim
            property = next.property
        }

        return NoPrim
    }
}

impl ShaderGraph
{
    func defaultScalar(value: f32)->Signal => {offset: [value, value, value, value]}

    mtd const isShader(prim: u32)->bool => .builder.stage.prims[prim].typeName == "Shader"

    // Returns what attribute `name` of `prim` is connected to; its prim is `NoPrim` when nothing.
    mtd const connection(prim: u32, name: string)->{ prim: u32, property: String }
    {
        let property = .builder.stage.prims[prim].property(name)
        if property == null or property.isRelationship
        {
            return {NoPrim, {}}
        }

        let split  = splitPropertyPath(targetAt(property, 0))
        let source = split.property.count ? .builder.findPrim(split.prim) : NoPrim
        return {source, String.from(split.property)}
    }

    // Follows the connections of attribute `name` through interfaces, up to one that has a value
    // of its own.
    mtd const sourceAttribute(prim: u32, name: string)->maybe *const Property
    {
        var owner   = prim
        var current = String.from(name)
        var found: maybe *const Property = null
        for MaxDepth
        {
            if let property = .builder.stage.prims[owner].property(current) where constantValue(property) != null
            {
                found = property
            }

            let next = .connection(owner, current)
            if next.prim == NoPrim
            {
                break
            }

            owner   = next.prim
            current = next.property
        }

        return found
    }

    // Evaluates attribute `name` of `prim`: what it is connected to, else its own value.
    mtd evaluate(prim: u32, name: string, depth: u32)->Signal
        where ends .sampled
    {
        .steps += 1
        if depth > MaxDepth or .steps > MaxSteps
        {
            return {}
        }

        let source = .connection(prim, name)
        if source.prim != NoPrim
        {
            let isOutput = source.property.startsWith("outputs:")
            let value    = isOutput and .isShader(source.prim) ?
                           .evaluateNode(source.prim, source.property[8 to], depth + 1) :
                           .evaluate(source.prim, source.property, depth + 1)
            if value.isAuthored
            {
                return value
            }
        }

        let property = .builder.stage.prims[prim].property(name)
        if property == null
        {
            return {}
        }

        if .isAnimated(property)
        {
            return constantSignal(property, property.numbersAt(.code))
        }

        let value = constantValue(property)
        return value == null ? Signal{} : constantSignal(property, value)
    }

    // Reports whether the value of an attribute changes in time, and keeps the answer.
    mtd isAnimated(property: *const Property)->bool
        where .sampled keeps property
        where ends .sampled
    {
        if property.sampleCount() < 2
        {
            return false
        }

        for input in .sampled where input.property == property
        {
            return input.varies
        }

        let varies = property.varies()
        .sampled.add({property, varies})
        return varies
    }

    // Evaluates output `output` of shader `prim`.
    mtd evaluateNode(prim: u32, output: string, depth: u32)->Signal
    {
        let id = shaderId(ref .builder.stage.prims[prim])
        if id == "UsdUVTexture" or id.startsWith("ND_UsdUVTexture")
        {
            return .evaluateTexture(prim, output)
        }

        if id.startsWith("UsdPrimvarReader_") or id.startsWith("ND_UsdPrimvarReader_")
        {
            let primvar = .inputText(prim, "varname", "")
            return .evaluatePrimvar(prim, primvar, "fallback", depth)
        }

        if id.startsWith("ND_")
        {
            return .evaluateMaterialX(prim, id[3 to], output, depth)
        }

        .ignore(id.isEmpty() ? "USD shader without an id" : id.toString())
        return {}
    }

    // The vertices carry the display color, which multiplies the base color, so reading it is
    // white here. Other primvars have no place in a scene and give their fallback.
    mtd evaluatePrimvar(prim: u32, primvar, fallback: string, depth: u32)->Signal
        where ends .sampled
    {
        if primvar == "displayColor"
        {
            .readsDisplayColor = true
            return Signal.constant(1, 1, 1)
        }

        if primvar == "displayOpacity"
        {
            .readsDisplayColor = true
            return Signal.scalar(1)
        }

        return .evaluate(prim, Format.toString("inputs:%", fallback), depth)
    }

    // Records a texture read, reusing an equal one, and returns a signal of its raw channels.
    //
    // Two reads can be equal at one time and not at another, so an animated network keeps each: its
    // reads are the same ones in the same order at every time.
    mtd addRead(read: TextureRead)->Signal
        where ends .reads
    {
        var result = Signal{scale: [1, 1, 1, 1], offset: [0, 0, 0, 0], isAuthored: true}
        result.read = cast(u32, .reads.count)
        let isShared = not .isMoving()
        for ref known, index in .reads where isShared and known.matches(read)
        {
            result.read = cast(u32, index)
            return result
        }

        .reads.add(read)
        return result
    }

    mtd evaluateTexture(prim: u32, output: string)->Signal
        where ends .reads
        where ends .sampled
    {
        var read: TextureRead
        read.path        = .inputText(prim, "file", "")
        read.colorSpace  = .colorSpaceOf(prim, .inputText(prim, "sourceColorSpace", "auto"))
        read.wrapS       = wrapOf(.inputText(prim, "wrapS", ""))
        read.wrapT       = wrapOf(.inputText(prim, "wrapT", ""))
        read.coordinates = .coordinatesOf(prim, "st", 0)
        read.hasFallback = .inputAttribute(prim, "fallback") != null

        var scale:  [4] f32
        var offset: [4] f32
        for i in 4
        {
            read.fallback[i] = cast(f32, .inputNumber(prim, "fallback", i == 3 ? 1.0 : 0.0, i))
            scale[i]         = cast(f32, .inputNumber(prim, "scale", 1, i))
            offset[i]        = cast(f32, .inputNumber(prim, "bias", 0, i))
        }

        let texel = .addRead(read).mapped(scale, offset)
        switch output
        {
        case "r": return texel.component(0)
        case "g": return texel.component(1)
        case "b": return texel.component(2)
        case "a": return texel.component(3)
        default:  return texel
        }
    }

    // Returns the color space of the file of texture node `prim`: the one the node names, else
    // the one its asset attribute does.
    mtd colorSpaceOf(prim: u32, name: string)->SourceColorSpace
    {
        switch name
        {
        case "raw":  return .Raw
        case "sRGB": return .Srgb
        }

        if let file = .inputAttribute(prim, "file")
        {
            return colorSpaceNamed(file)
        }

        return .Auto
    }

    // Returns the coordinates that input `name` of texture node `prim` reads.
    mtd coordinatesOf(prim: u32, name: string, depth: u32)->CoordinateMap
    {
        var owner    = prim
        var property = Format.toString("inputs:%", name)
        for MaxDepth
        {
            let next = .connection(owner, property)
            if next.prim == NoPrim
            {
                break
            }

            if .isShader(next.prim)
            {
                return .evaluateCoordinates(next.prim, depth + 1)
            }

            owner    = next.prim
            property = next.property
        }

        // Unconnected coordinates are one constant point in USD. Files that leave them out mean
        // the usual primvar.
        return {primvar: "st"}
    }

    mtd evaluateCoordinates(prim: u32, depth: u32)->CoordinateMap
    {
        let id = shaderId(ref .builder.stage.prims[prim])
        if depth > MaxDepth
        {
            return {primvar: "st"}
        }

        if id.startsWith("UsdPrimvarReader_") or id.startsWith("ND_UsdPrimvarReader_")
        {
            return {primvar: primvarName(.inputText(prim, "varname", "st"))}
        }

        if id == "UsdTransform2d" or id.startsWith("ND_UsdTransform2d")
        {
            let map = CoordinateMap.fromParts(.inputNumber(prim, "scale", 1, 0),
                                              .inputNumber(prim, "scale", 1, 1),
                                              .inputNumber(prim, "rotation", 0),
                                              .inputNumber(prim, "translation", 0, 0),
                                              .inputNumber(prim, "translation", 0, 1))
            return map.after(.coordinatesOf(prim, "in", depth))
        }

        if id.startsWith("ND_geompropvalue_")
        {
            return {primvar: primvarName(.inputText(prim, "geomprop", "st"))}
        }

        if id.startsWith("ND_texcoord_")
        {
            let set = .inputNumber(prim, "index", 0)
            return {primvar: set > 0 ? Format.toString("st%", cast(u32, Math.min(set, 255.0))) : String.from("st")}
        }

        if id.startsWith("ND_place2d_")
        {
            return .placeCoordinates(prim, "texcoord", false, depth)
        }

        if id.startsWith("ND_multiply_vector2")
        {
            let u = .inputNumber(prim, "in2", 1, 0)
            let v = id.endsWith("FA") ? u : .inputNumber(prim, "in2", 1, 1)
            return CoordinateMap{uu: u, vv: v}.after(.coordinatesOf(prim, "in1", depth))
        }

        if id.startsWith("ND_add_vector2")
        {
            let u = .inputNumber(prim, "in2", 0, 0)
            let v = id.endsWith("FA") ? u : .inputNumber(prim, "in2", 0, 1)
            return CoordinateMap{u0: u, v0: v}.after(.coordinatesOf(prim, "in1", depth))
        }

        .ignore(id)
        return {primvar: "st"}
    }

    // Reads the placement inputs of MaterialX node `prim`: coordinates move to the pivot, are
    // divided by the scale, turned clockwise, moved back by the offset, then leave the pivot. The
    // glTF nodes take the transform of glTF: their pivot is its top left corner, where V goes
    // down, and they scale, turn and move the other way.
    mtd placeCoordinates(prim: u32, name: string, isGltf: bool, depth: u32)->CoordinateMap
        where ends .sampled
    {
        func inverse(value: f64)->f64 => value != 0 ? 1 / value : 0

        let direction = isGltf ? -1_f64 : 1_f64
        let pivotU    = .inputNumber(prim, "pivot", 0, 0)
        let pivotV    = .inputNumber(prim, "pivot", isGltf ? 1 : 0, 1)
        let offsetU   = .inputNumber(prim, "offset", 0, 0) * direction
        let offsetV   = .inputNumber(prim, "offset", 0, 1)
        let turn      = .inputNumber(prim, "rotate", 0) * -direction
        var scaleU    = .inputNumber(prim, "scale", 1, 0)
        var scaleV    = .inputNumber(prim, "scale", 1, 1)
        if not isGltf
        {
            scaleU = inverse(scaleU)
            scaleV = inverse(scaleV)
        }

        let centered = CoordinateMap{u0: -pivotU, v0: -pivotV}
        var placed: CoordinateMap
        if .inputNumber(prim, "operationorder", 0) != 0
        {
            // Translate, rotate, then scale.
            let moved  = CoordinateMap{u0: -offsetU, v0: -offsetV}.after(centered)
            let turned = CoordinateMap.fromParts(1, 1, turn, 0, 0).after(moved)
            placed = CoordinateMap.fromParts(scaleU, scaleV, 0, pivotU, pivotV).after(turned)
        }
        else
        {
            let map = CoordinateMap.fromParts(scaleU, scaleV, turn, pivotU - offsetU, pivotV - offsetV)
            placed = map.after(centered)
        }

        return placed.after(.coordinatesOf(prim, name, depth))
    }
}

// Returns the value an attribute has without time: its default, else its first sample.
func constantValue(property: *const Property)->maybe *const Value
{
    if property.value.isValid()
    {
        return ref property.value
    }

    for ref sample in property.samples.values where sample.isValid()
    {
        return sample
    }

    return null
}

// Returns the identifier of the implementation of shader `prim`, empty when it has none.
func shaderId(prim: *const Prim)->String
{
    let id = prim.property("info:id")
    return id == null ? String{} : String.from(id.value.text())
}

// Makes a signal of the constant `value` of `property`, empty for a value of another kind.
private func constantSignal(property: *const Property, value: *const Value)->Signal
{
    let count = elementLayout(value.type).count
    if count > 4 or value.count() == 0
    {
        return {}
    }

    var numbers: Array!{f64}
    for index in count
    {
        numbers.add(value.number(index))
    }

    return constantSignal(property, numbers)
}

// Makes a signal of the one to four `numbers` of `property`: one number fills every component.
private func constantSignal(property: *const Property, numbers: Array!{f64})->Signal
{
    let count = numbers.count
    if count == 0 or count > 4
    {
        return {}
    }

    var result = Signal{offset: [0, 0, 0, 1], isAuthored: true}
    for i in 4 where count == 1 or i < count
    {
        let number = numbers[count == 1 ? 0 : i]
        result.offset[i] = Math.isFinite(number) ? cast(f32, number) : 0
    }

    if count >= 3 and colorSpaceNamed(property) == .Srgb
    {
        for i in 3
        {
            result.offset[i] = srgbToLinear(result.offset[i])
        }
    }

    return result
}

// Returns the color space the metadata of an attribute names.
private func colorSpaceNamed(property: *const Property)->SourceColorSpace
{
    let field = findField(property.metadata.toSlice(), "colorSpace")
    if field == null or field.text().count == 0
    {
        return .Auto
    }

    let name = String.toLower(field.text())
    if name.startsWith("srgb") or name == "g22_rec709"
    {
        return .Srgb
    }

    return name == "auto" ? .Auto : .Raw
}

func wrapOf(name: string)->TextureWrap
{
    // Without wrapping metadata, which images do not give, a texture repeats.
    switch name
    {
    case "clamp", "black", "constant": return .ClampToEdge
    case "mirror": return .MirroredRepeat
    default:       return .Repeat
    }
}

private func primvarName(name: string)->string => Utf8.startsWith(name, "primvars:") ? name[9 to] : name

// Decodes one sRGB component to linear light.
func srgbToLinear(value: f32)->f32
{
    return value <= 0.04045 ? value / 12.92 : Math.pow((value + 0.055) / 1.055, 2.4)
}

// Encodes one linear component as sRGB.
func linearToSrgb(value: f32)->f32
{
    return value <= 0.0031308 ? value * 12.92 : 1.055 * Math.pow(value, 1.0 / 2.4) - 0.055
}
