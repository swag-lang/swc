#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors

private enum TextureStep: u8
{
    Source         // Pixels stored in a package.
    Prepare        // The material operations on one image.
    Channel        // One channel copied to all colors.
    RoughMetal     // Two images packed as roughness and metalness.
    Blend          // The weighted sum of two tinted colors.
    Texels         // The graph of a material over its textures.
}

enum ImageUsage
{
    Color           // The sRGB color of a surface, whose coverage is read from another image.
    Data
    Normal
    LinearColor
    ShaderColor     // An sRGB color with its alpha, which a material shader reads too.
}

// How a material texture is built from the pixels its packages store.
//
// The steps are written as bytes, inputs after the step that reads them, so that Prism can run
// them when it cooks the image. Prism reads the first source; the parameters of the decoder
// name the files of the others.
struct TextureProgram
{
    width:   u32
    height:  u32
    steps:   Array!{u8}
    sources: Array!{PayloadLocation}     // In the order the steps read them; never empty.
}

struct TextureProgramDecoder {}

impl Prism.IImagePreviewDecoder for TextureProgramDecoder
{
    mtd impl decodePreview(source, parameters: [..] const u8, side: s32, options: Pixel.DecodeOptions)->Pixel.Image fail
    {
        return try runProgram(source, parameters, options, side)
    }
}

impl Prism.IImageDecoder for TextureProgramDecoder
{
    mtd impl decodeImage(source, parameters: [..] const u8, options: Pixel.DecodeOptions)->Pixel.Image fail
    {
        return try runProgram(source, parameters, options)
    }
}

impl TextureProgram
{
    // Change it with the pixels any step produces.
    private const Version = 3_u64

    func fromSource(stored: *const StoredTexture)->TextureProgram
    {
        var result = TextureProgram{width: stored.source.width, height: stored.source.height}
        result.sources.add(stored.payload)
        result.put(cast(u8, TextureStep.Source))
        result.put(stored.source.width)
        result.put(stored.source.height)
        result.putText(stored.source.format)
        result.putText(stored.source.compression)
        result.put(cast(u8, stored.srgb ? 1 : 0))
        result.put(cast(u8, stored.flipGreen ? 1 : 0))
        result.put(cast(u8, stored.payload.storage))
        result.put(stored.payload.rawSize)
        return #move result
    }

    func prepared(input: *const TextureProgram, usage: ImageUsage, value: *const SurfaceValue)->TextureProgram
    {
        var result = TextureProgram{width: input.width, height: input.height, sources: input.sources}
        result.put(cast(u8, TextureStep.Prepare))
        result.put(cast(u32, usage))
        result.put(cast(u8, value.heightNormal ? 1 : 0))
        result.put(cast(u8, value.singleChannel ? 1 : 0))
        result.put(value.channel)
        result.put(value.flatten)
        result.put(cast(u32, value.operations.count))
        for operation in value.operations
        {
            result.put(cast(u32, operation.kind))
            result.put(operation.amount)
        }

        result.steps.add(input.steps.toSlice())
        return #move result
    }

    func channel(input: *const TextureProgram, channel: u32)->TextureProgram
    {
        var result = TextureProgram{width: input.width, height: input.height, sources: input.sources}
        result.put(cast(u8, TextureStep.Channel))
        result.put(channel)
        result.steps.add(input.steps.toSlice())
        return #move result
    }

    func roughMetal(rough, metal: maybe *const TextureProgram, roughChannel, metalChannel: u32)->TextureProgram
    {
        var result = pair(rough, metal, .RoughMetal)
        result.put(roughChannel)
        result.put(metalChannel)
        result.putInputs(rough, metal)
        return #move result
    }

    func blend(first, second: maybe *const TextureProgram, value: *const SurfaceValue)->TextureProgram
    {
        var result = pair(first, second, .Blend)
        result.put(value.blend[0].factor)
        result.put(value.blend[1].factor)
        result.put(value.blendWeight)
        result.putInputs(first, second)
        return #move result
    }

    func texels(inputs: [..] const TextureProgram, graph: *const TexelProgram, usage: ImageUsage)->TextureProgram
    {
        var result = TextureProgram{width: 1, height: 1}
        result.put(cast(u8, TextureStep.Texels))
        result.put(cast(u32, usage))
        result.put(cast(u32, inputs.count))
        for ref image in graph.images
        {
            result.put(image.coordinate)
            result.put(cast(u8, image.clamped ? 1 : 0))
            result.put(Math.Vector4{image.scale.x, image.scale.y, image.offset.x, image.offset.y})
            result.put(Math.Vector4{image.rotation, 0, 0, 0})
        }

        result.put(graph.result)
        result.put(cast(u32, graph.nodes.count))
        for ref node in graph.nodes
        {
            result.put(cast(u8, node.operator))
            result.put(node.width)
            result.put(node.offset)
            result.put(node.lanes)
            result.put(node.a)
            result.put(node.b)
            result.put(node.c)
            result.put(node.value)
        }

        for ref input in inputs
        {
            result.width  = Math.max(result.width, input.width)
            result.height = Math.max(result.height, input.height)
            result.steps.add(input.steps.toSlice())
            result.sources.add(input.sources.toSlice())
        }

        if not graph.hasOneLayout()
        {
            result.width  = composedSide(graph, result.width)
            result.height = composedSide(graph, result.height)
        }

        return #move result
    }

    // Returns the image file Prism streams, for a program whose packages are files.
    mtd const toImageFile(name: string)->Prism.ImageFile fail
    {
        let primary = ref .sources[0]
        let info    = try File.info(primary.path)
        var decoder = Prism.ImageDecoder.create!{TextureProgramDecoder}(Version, .width, .height, (try .parameters()).toSlice())
        // The reader takes the unpacked source. Allow one further copy for
        // joined image chunks and a full decode with scratch for fallback.
        var largest = 0_u64
        for source in .sources
        {
            largest = Math.max(largest, source.rawSize)
        }

        let pixels = cast(u64, .width) * .height
        if largest <= Swag.U64.Max / 8 and pixels <= Swag.U64.Max / 32
        {
            decoder.previewBytes = largest * 2 + pixels * 8
        }

        return {path: primary.path, offset: primary.offset, size: primary.size, modified: info.lastWriteTime,
                name: String.from(name), decoder: #move decoder}
    }

    // Runs the program at once on the stored bytes of its first source.
    mtd const run(source: [..] const u8)->Pixel.Image fail
    {
        let parameters = try .parameters()
        return try runProgram(source, parameters.toSlice(), {maxPixels: Swag.U64.Max})
    }

    // Writes the steps, then where the sources after the first are stored. The first one has no
    // place here, so that a project keeps its cooked images when it moves.
    private mtd const parameters()->Array!{u8} fail
    {
        var result: TextureProgram
        result.put(cast(u32, .steps.count))
        result.steps.add(.steps.toSlice())
        let primary = ref .sources[0]
        for ref source in .sources.toSlice()[1 to]
        {
            // A combination of two channels of one texture reads its bytes once.
            let same = source.path == primary.path and source.offset == primary.offset
            result.put(cast(u8, same ? 1 : 0))
            if not same
            {
                // The version of the file separates the images cooked from two of its contents.
                let info = try File.info(source.path)
                result.putText(source.path)
                result.put(source.offset)
                result.put(source.size)
                result.put(Time.Timestamp.fromDateTime(info.lastWriteTime).ticks)
            }
        }

        return #move result.steps
    }

    private func pair(first, second: maybe *const TextureProgram, step: TextureStep)->TextureProgram
    {
        var result = TextureProgram{width:   Math.max(first ? first.width : 1, second ? second.width : 1),
                                    height:  Math.max(first ? first.height : 1, second ? second.height : 1)}
        result.put(cast(u8, step))
        result.put(cast(u8, (first ? 1 : 0) | (second ? 2 : 0)))
        return #move result
    }

    private mtd putInputs(first, second: maybe *const TextureProgram)
    {
        if first
        {
            .steps.add(first.steps.toSlice())
            .sources.add(first.sources.toSlice())
        }

        if second
        {
            .steps.add(second.steps.toSlice())
            .sources.add(second.sources.toSlice())
        }
    }

    private mtd put!{T}(value: T)
    {
        .steps.add(Swag.makeSlice(cast([*] const u8, ref value), #sizeof(T)))
    }

    private mtd putText(value: string)
    {
        .put(cast(u32, value.count))
        .steps.add(cast([..] const u8, value))
    }
}

private struct ProgramRun
{
    steps:       Archive
    others:      Archive     // Where the sources after the first are stored.
    primary:     [..] const u8 = []
    previewSide: s32
    options:     Pixel.DecodeOptions
    primaryRead: bool
}

private impl ProgramRun
{
    mtd next()->SourceTexture fail
    {
        try checkCancellation()
        let step = try .steps.number!{u8}()
        switch step
        {
        case cast(u8, TextureStep.Source):     return try .source()
        case cast(u8, TextureStep.Prepare):    return try .prepare()
        case cast(u8, TextureStep.Channel):    return try .channel()
        case cast(u8, TextureStep.RoughMetal): return try .roughMetal()
        case cast(u8, TextureStep.Blend):      return try .blend()
        case cast(u8, TextureStep.Texels):     return try .texels()
        default:                               fail InvalidFormatError{"Unknown Unreal texture step."}
        }
    }

    mtd vector()->Vector4 fail
        => {try .steps.float32(), try .steps.float32(), try .steps.float32(), try .steps.float32()}

    mtd source()->SourceTexture fail
    {
        var source: TextureSource
        source.width       = try .steps.number!{u32}()
        source.height      = try .steps.number!{u32}()
        source.format      = try readProgramText(ref .steps)
        source.compression = try readProgramText(ref .steps)
        let srgb      = (try .steps.number!{u8}()) != 0
        let flipGreen = (try .steps.number!{u8}()) != 0
        let storage   = try .steps.number!{u8}()
        let rawSize   = try .steps.number!{u64}()
        if storage > cast(u8, PayloadStorage.ZLib)
        {
            fail InvalidFormatError{"Unknown Unreal payload storage."}
        }

        try .options.checkImage(cast(s32, source.width), cast(s32, source.height), .RGBA8)
        var region: File.MappedRegion
        var stored = .primary
        if .primaryRead and not (try .others.number!{u8}())
        {
            let path   = try readProgramText(ref .others)
            let offset = try .others.number!{u64}()
            let size   = try .others.number!{u64}()
            try .others.skip(8)     // Modification time, which only identifies the file.
            var file = try File.MappedFile.open(path, share: .Read | .Delete)
            region = try file.map(offset, size)
            stored = region.bytes()
        }

        .primaryRead = true
        var bytes = try decodePayload(stored, cast #bit(PayloadStorage, storage), rawSize)
        return {image: try decodeProgramTexture(ref source, #move bytes, .previewSide), srgb: srgb, flipGreen: flipGreen}
    }

    mtd prepare()->SourceTexture fail
    {
        let usage = try .steps.count(cast(u32, ImageUsage.ShaderColor))
        var value: SurfaceValue
        value.heightNormal  = (try .steps.number!{u8}()) != 0
        value.singleChannel = (try .steps.number!{u8}()) != 0
        value.channel       = try .steps.count(3)
        value.flatten       = try .steps.float32()
        let operations      = try .steps.number!{u32}()
        for _ in operations
        {
            let kind = try .steps.count(cast(u32, SurfaceOperator.Clamp))
            value.operations.add({kind: cast #bit(SurfaceOperator, kind), amount: try .vector()})
        }

        var texture = try .next()
        try prepareTexture(ref texture, cast #bit(ImageUsage, usage), ref value)
        return #move texture
    }

    mtd channel()->SourceTexture fail
    {
        let channel = try .steps.count(3)
        var texture = try .next()
        for index in texture.image.pixels.count / 4
        {
            let pixel  = index * 4
            let sample = texture.image.pixels[pixel + channel]
            texture.image.pixels[pixel]     = sample
            texture.image.pixels[pixel + 1] = sample
            texture.image.pixels[pixel + 2] = sample
            texture.image.pixels[pixel + 3] = 255
        }

        return #move texture
    }

    mtd roughMetal()->SourceTexture fail
    {
        let present      = try .steps.number!{u8}()
        let roughChannel = try .steps.count(3)
        let metalChannel = try .steps.count(3)
        var rough, metal: SourceTexture
        if present & 1
        {
            rough = try .next()
        }

        if present & 2
        {
            metal = try .next()
        }

        return {image: try packRoughMetal(present & 1 ? ref rough.image : null, present & 2 ? ref metal.image : null, roughChannel, metalChannel)}
    }

    mtd texels()->SourceTexture fail
    {
        let usage  = try .steps.count(cast(u32, ImageUsage.Normal))
        let images = try .steps.number!{u32}()
        var graph: TexelProgram
        for _ in images
        {
            var image: TexelImage
            image.coordinate = try .steps.number!{u32}()
            image.clamped    = (try .steps.number!{u8}()) != 0
            let place        = try .vector()
            image.scale      = {place.x, place.y}
            image.offset     = {place.z, place.w}
            image.rotation   = (try .vector()).x
            graph.images.add(#move image)
        }

        graph.result = try .steps.number!{u32}()
        for index in try .steps.number!{u32}()
        {
            var node: TexelNode
            let operator = try .steps.number!{u8}()
            if operator > cast(u8, TexelOperator.Coordinate)
            {
                fail InvalidFormatError{"Unknown Unreal texel operation."}
            }

            node.operator = cast #bit(TexelOperator, operator)
            node.width    = try .steps.number!{u8}()
            node.offset   = try .steps.number!{u8}()
            for lane in 4
            {
                node.lanes[lane] = try .steps.number!{u8}()
                if node.lanes[lane] > NoTexelLane
                {
                    fail InvalidFormatError{"Unknown Unreal texel lane."}
                }
            }

            node.a     = try .steps.number!{u32}()
            node.b     = try .steps.number!{u32}()
            node.c     = try .steps.number!{u32}()
            node.value = try .vector()
            let isLeaf = texelOperandCount(node.operator) == 0
            if node.width > 4 or
               node.offset > 4 or
               (node.operator == .Sample and node.a >= images) or
               (not isLeaf and Math.max(node.a, Math.max(node.b, node.c)) >= index)
            {
                fail InvalidFormatError{"Invalid Unreal texel graph."}
            }

            graph.nodes.add(node)
        }

        if graph.result >= graph.nodes.count
        {
            fail InvalidFormatError{"Invalid Unreal texel graph."}
        }

        var textures: Array!{SourceTexture}
        for _ in images
        {
            var texture = try .next()
            if texture.image.pixelFormat != .RGBA8
            {
                texture.image = texture.image.convertedSamplesTo(.RGBA8)
            }

            textures.add(#move texture)
        }

        let kind = cast #bit(ImageUsage, usage)
        return {image: try computeTexels(ref graph, textures.toSlice(), kind, .previewSide), srgb: kind == .Color}
    }

    mtd blend()->SourceTexture fail
    {
        let present = try .steps.number!{u8}()
        var value: SurfaceValue
        value.blend.resize(2)
        value.blend[0].factor = try .vector()
        value.blend[1].factor = try .vector()
        value.blendWeight     = try .vector()
        var first, second: SourceTexture
        if present & 1
        {
            first = try .next()
        }

        if present & 2
        {
            second = try .next()
        }

        return {image: try blendColorImages(present & 1 ? ref first.image : null, present & 2 ? ref second.image : null, ref value), srgb: true}
    }
}

private func readProgramText(reader: *Archive)->String fail
{
    let size = try reader.number!{u32}()
    return String.from(cast(string, try reader.read(size)))
}

private func runProgram(source, parameters: [..] const u8, options: Pixel.DecodeOptions, previewSide = 0_s32)->Pixel.Image fail
{
    var reader = Archive{bytes: parameters}
    let steps  = try reader.read(try reader.number!{u32}())
    var run    = ProgramRun{steps: {bytes: steps}, others: reader, primary: source, options: options, previewSide: previewSide}
    return (try run.next()).image
}
