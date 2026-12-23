#global internal
#global namespace Vulkan.Shader.Glsl

using Core

// Optional operands of an image instruction, in the order their values follow the mask.
#[Swag.EnumFlags]
private enum ImageOperands: u32
{
    None         = 0
    Bias         = 0x0001
    Lod          = 0x0002
    Grad         = 0x0004
    ConstOffset  = 0x0008
    Offset       = 0x0010
    ConstOffsets = 0x0020
    Sample       = 0x0040
    SignExtend   = 0x1000
    ZeroExtend   = 0x2000
}

// An image or a sampler a built-in function works on.
struct ImageArgument
{
    shape:      ImageShape
    scalar:     Scalar     // Type of the texels.
    isCombined: bool       // A texture with its sampler.
}

impl ImageArgument
{
    // Returns the dimensions of the image without its layers.
    mtd const dimensions()->u32
    {
        switch .shape.dim
        {
        case .D1, .Buffer: return 1
        case .D3, .Cube:   return 3
        default:           return 2
        }
    }

    // Returns the components of a coordinate, the layer included.
    mtd const coordinates()->u32 => .dimensions() + (.shape.arrayed ? 1 : 0)

    // Returns the components of the coordinate of a texel. The faces of a cube are layers.
    mtd const texelCoordinates()->u32 => .shape.dim == .Cube ? 3 : .coordinates()

    // Returns whether the texture compares and has more coordinates than the levels of GLSL allowed.
    mtd const isWideShadow()->bool
    {
        return .shape.shadow and (.shape.dim == .Cube or (.shape.dim == .D2 and .shape.arrayed))
    }

    // Returns the components of the size of the image: a cube has that of a face.
    mtd const sizes()->u32 => .coordinates() - (.shape.dim == .Cube ? 1 : 0)

    // Returns whether the image has levels a fetch or a query names.
    mtd const hasLevels()->bool
    {
        return not .shape.multisampled and .shape.dim != .Buffer and .shape.dim != .Rect
    }

    // Returns the operand that tells how the integers of the texels extend to 32 bits.
    mtd const extension()->ImageOperands
    {
        return .scalar == .UInt ? .ZeroExtend : .scalar == .Int ? .SignExtend : .None
    }
}

// The arguments of a texture function, read in order.
private struct ArgumentReader
{
    arguments: [..] Operand
    at:        u64 = 1     // The first one is the sampler.
}

// The arguments of a texture function after the texture. Those the call does not have are [[NoRef]].
private struct TextureArguments
{
    coordinates: Ref = NoRef
    depth:       Ref = NoRef     // The value to compare with, when the coordinates do not hold it.
    lod:         Ref = NoRef
    bias:        Ref = NoRef
    gradientX:   Ref = NoRef
    gradientY:   Ref = NoRef
    offset:      Ref = NoRef     // One offset, or the array of four of `textureGatherOffsets`.
    sample:      Ref = NoRef
    component:   Ref = NoRef     // The component that a gather reads.
}

// The operands of an image instruction.
private struct ImageInstruction
{
    ids:       [12] u32
    count:     u32
    options:   [6] Ref
    optionals: u32
    mask:      ImageOperands
}

impl ImageInstruction
{
    #[Swag.Inline]
    mtd add(id: Ref)
    {
        .ids[.count] = id
        .count       += 1
    }

    // Adds an optional operand. They come in the order of the bits of the mask.
    #[Swag.Inline]
    mtd add(option: ImageOperands, id: Ref)
    {
        .mask      |= option
        .options[.optionals] = id
        .optionals += 1
    }

    // Adds the two gradients, which share one bit of the mask.
    mtd addGradient(x, y: Ref)
    {
        .add(.Grad, x)
        .options[.optionals] = y
        .optionals += 1
    }

    // Returns the operands with the mask in its place.
    mtd complete()->[..] const u32
    {
        if .mask != .None
        {
            .add(cast(u32, .mask))
            for i in .optionals
            {
                .add(.options[i])
            }
        }

        return .ids[0 until .count]
    }
}

impl Body
{
    // Returns what the first argument of a texture or image function is.
    mtd const imageArgument(word: Word, arguments: [..] const Operand, line: u32)->ImageArgument fail
    {
        if arguments.count
        {
            let type = .types.get(arguments[0].type)
            if type.kind == .Image
            {
                return {type.image, type.scalar, false}
            }

            if type.kind == .SampledImage
            {
                let image = .types.get(type.element)
                var shape = image.image
                shape.shadow = type.image.shadow
                return {shape, image.scalar, true}
            }
        }

        fail .callError(word, line, "no matching overloaded function found")
    }

    // Returns the next argument as a value of `type`.
    private mtd read(reader: *ArgumentReader, word: Word, type: TypeId, line: u32)->Ref fail
    {
        if reader.at < reader.arguments.count and canConvert(reader.arguments[reader.at].type, type)
        {
            let argument = try .convert(reader.arguments[reader.at], type)
            reader.at += 1
            return argument.id
        }

        fail .callError(word, line, "no matching overloaded function found")
    }

    private mtd const checkAllRead(reader: ArgumentReader, word: Word, line: u32) fail
    {
        if reader.at != reader.arguments.count
        {
            fail .callError(word, line, "no matching overloaded function found")
        }
    }

    // Returns the image of a combined sampler, which fetches and queries work on.
    private mtd imageOf(argument: Operand)->Ref
    {
        let type = .types.get(argument.type)
        if type.kind != .SampledImage
        {
            return argument.id
        }

        let id = .emit(.Image, type.element, argument.id)
        if argument.access & .NonUniform
        {
            .decorate(id, .NonUniform)
        }

        return id
    }

    // Reads the arguments of a texture function that follow the texture. They stand in the call in
    // another order than in the instruction.
    private mtd readTextureArguments(image: ImageArgument, traits: TextureTraits, word: Word, arguments: [..] Operand, line: u32)->TextureArguments fail
    {
        var values: #returntype
        var reader = ArgumentReader{arguments}

        // The coordinates, with the depth to compare in them when it fits.
        let isShadow = image.shape.shadow
        let isApart  = isShadow and (traits & .Gather or (image.shape.dim == .Cube and image.shape.arrayed))
        let isInside = isShadow and not isApart
        let isFetch  = cast(bool, traits & .Fetch)
        var rows     = image.coordinates()
        if traits & .Projective
        {
            rows = isShadow or (arguments.count > 1 and rowsOf(arguments[1].type) == 4) ? 4 : rows + 1
        }
        else if isInside
        {
            rows = Math.max(rows + 1, 3)
        }

        values.coordinates = try .read(ref reader, word, TypeTable.vectorType(isFetch ? .Int : .Float, rows), line)
        if isApart
        {
            values.depth = try .read(ref reader, word, TypeFloat, line)
        }
        else if isInside
        {
            values.depth = .extract(values.coordinates, TypeTable.vectorType(.Float, rows), traits & .Projective ? 2 : rows - 1)
        }

        if traits & .Lod and image.isWideShadow()
        {
            try .requireExtension(word, line, .TextureShadowLod)
        }

        if traits & .Lod or (isFetch and image.hasLevels())
        {
            values.lod = try .read(ref reader, word, isFetch ? TypeInt : TypeFloat, line)
        }

        if image.shape.multisampled
        {
            values.sample = try .read(ref reader, word, TypeInt, line)
        }

        if traits & .Gradient
        {
            let type = TypeTable.vectorType(.Float, image.dimensions())
            values.gradientX = try .read(ref reader, word, type, line)
            values.gradientY = try .read(ref reader, word, type, line)
        }

        if traits & .Offset
        {
            values.offset = try .read(ref reader, word, TypeTable.vectorType(.Int, image.dimensions()), line)
            if not (traits & .Gather)
            {
                try .checkTexelOffset(values.offset, image.dimensions(), line)
            }
        }
        else if traits & .Offsets
        {
            values.offset = try .read(ref reader, word, .types.array(TypeTable.vectorType(.Int, 2), 4), line)
            if not isConstant(values.offset)
            {
                fail .callError(word, line, "must be a compile-time constant: offsets argument")
            }
        }

        if traits & .Gather and not isShadow
        {
            values.component = .index(0)
            if reader.at < arguments.count
            {
                values.component = try .read(ref reader, word, TypeInt, line)
                try .checkGatherComponent(word, values.component, line)
            }
        }

        if reader.at < arguments.count and
           image.hasLevels() and
           not isFetch and
           not (traits & (.Lod | .Gradient | .Gather))
        {
            if .unit.module.stage != .Fragment
            {
                fail .callError(word, line, "a bias is not supported outside of fragment shaders")
            }

            if image.isWideShadow() and image.shape.arrayed
            {
                try .requireExtension(word, line, .TextureShadowLod)
            }

            values.bias = try .read(ref reader, word, TypeFloat, line)
        }

        try .checkAllRead(reader, word, line)

        if traits & .Projective
        {
            values.coordinates = .placeDivisor(values.coordinates, rows, image.dimensions())
        }

        return values
    }

    // Compiles the functions that read a texture: `texture`, `texelFetch`, `textureGather`, and all their forms.
    private mtd callTexture(function: *const BuiltinFunction, word: Word, arguments: [..] Operand, line: u32)->Operand fail
    {
        let image  = try .imageArgument(word, arguments, line)
        let traits = cast(TextureTraits, function.unsignedCode)
        let shapes = image.shape.shadow ? function.signedCode : function.code
        if shapes & shapeBit(image.shape) == 0 or
           image.shape.sampled == 2 or
           (not image.isCombined and not (traits & .Fetch)) or
           image.shape.dim == .SubpassData
        {
            fail .callError(word, line, "no matching overloaded function found")
        }

        if not image.isCombined and image.shape.dim != .Buffer
        {
            try .requireExtension(word, line, .SamplerlessTextureFunctions)
        }

        var operands: ImageInstruction
        operands.add(traits & .Fetch ? .imageOf(arguments[0]) : arguments[0].id)
        let isShadow = image.shape.shadow
        let values   = try .readTextureArguments(image, traits, word, arguments, line)
        operands.add(values.coordinates)
        if values.depth != NoRef
        {
            operands.add(values.depth)
        }

        if values.component != NoRef
        {
            operands.add(values.component)
        }

        var isExplicit = traits & (.Lod | .Gradient) != .None
        if values.bias != NoRef
        {
            operands.add(.Bias, values.bias)
        }
        else if values.lod != NoRef
        {
            operands.add(.Lod, values.lod)
        }
        else if traits & .Gradient
        {
            operands.addGradient(values.gradientX, values.gradientY)
        }
        else if .unit.module.stage != .Fragment and not (traits & (.Fetch | .Gather))
        {
            // Only fragments have neighbors to choose a level with.
            isExplicit = true
            operands.add(.Lod, .constants.f32Constant(0))
        }

        if traits & .Offsets
        {
            .code.need(.ImageGatherExtended)
            operands.add(.ConstOffsets, values.offset)
        }
        else if traits & .Offset
        {
            if not isConstant(values.offset)
            {
                .code.need(.ImageGatherExtended)
            }

            operands.add(isConstant(values.offset) ? ImageOperands.ConstOffset : .Offset, values.offset)
        }

        if image.shape.multisampled
        {
            operands.add(.Sample, values.sample)
        }

        operands.mask |= image.extension()

        let isScalar = isShadow and not (traits & .Gather)
        let type     = TypeTable.vectorType(image.scalar, isScalar ? 1 : 4)
        let op       = textureOpcode(traits, isShadow, isExplicit)
        return .value(type, .emit(op, type, operands.complete()), line)
    }

    // Fails when the offset of a sample is not constant, or out of what every device takes.
    private mtd checkTexelOffset(offset: Ref, count, line: u32) fail
    {
        if not isConstant(offset)
        {
            fail .error(line, "'texel offset' : argument must be compile-time constant")
        }

        if not .constants.isKnown(offset)
        {
            return
        }

        var value: Folded
        .readConstant(offset, ref value)
        for i in count
        {
            let component = cast #bit (s64, value.bits[i])
            if component < -8 or component > 7
            {
                fail .error(line, "'texel offset' : value is out of range: [gl_MinProgramTexelOffset, gl_MaxProgramTexelOffset]")
            }
        }
    }

    private mtd checkGatherComponent(word: Word, component: Ref, line: u32) fail
    {
        if not .constants.isKnown(component)
        {
            fail .callError(word, line, "must be a compile-time constant: component argument")
        }

        if .constants.get(component).low > 3
        {
            fail .callError(word, line, "must be 0, 1, 2, or 3: component argument")
        }
    }

    // Moves the last of the coordinates, which divides the others, next to the ones in use.
    private mtd placeDivisor(coordinates: Ref, rows, dimensions: u32)->Ref
    {
        if dimensions == 3 or rows == dimensions + 1
        {
            return coordinates
        }

        let type    = TypeTable.vectorType(.Float, rows)
        let divisor = .extract(coordinates, type, rows - 1)
        return .emit(.CompositeInsert, type, divisor, coordinates, dimensions)
    }

    // Compiles `textureSize`, `textureQueryLod`, `textureQueryLevels` and `textureSamples`.
    private mtd callTextureQuery(function: *const BuiltinFunction, word: Word, arguments: [..] Operand, line: u32)->Operand fail
    {
        let image = try .imageArgument(word, arguments, line)
        if function.signedCode & shapeBit(image.shape) == 0 or
           image.shape.sampled == 2 or
           image.shape.dim == .SubpassData or
           (word == .F_textureQueryLod and not image.isCombined)
        {
            fail .callError(word, line, "no matching overloaded function found")
        }

        if not image.isCombined and image.shape.dim != .Buffer
        {
            try .requireExtension(word, line, .SamplerlessTextureFunctions)
        }

        var reader = ArgumentReader{arguments}
        if word == .F_textureQueryLod
        {
            let coordinates = try .read(ref reader, word, TypeTable.vectorType(.Float, image.dimensions()), line)
            let type        = TypeTable.vectorType(.Float, 2)
            try .checkAllRead(reader, word, line)
            return .value(type, .emit(.ImageQueryLod, type, arguments[0].id, coordinates), line)
        }

        if word != .F_textureSize
        {
            try .checkAllRead(reader, word, line)
            let op = cast(SpvOp, function.code)
            return .value(TypeInt, .emit(op, TypeInt, .imageOf(arguments[0])), line)
        }

        let type = TypeTable.vectorType(.Int, image.sizes())
        if not image.hasLevels()
        {
            try .checkAllRead(reader, word, line)
            return .value(type, .emit(.ImageQuerySize, type, .imageOf(arguments[0])), line)
        }

        let lod = try .read(ref reader, word, TypeInt, line)
        try .checkAllRead(reader, word, line)
        return .value(type, .emit(.ImageQuerySizeLod, type, .imageOf(arguments[0]), lod), line)
    }

    // Compiles `imageSize`, `imageSamples`, `imageLoad` and `imageStore`.
    private mtd callImage(function: *const BuiltinFunction, word: Word, arguments: [..] Operand, line: u32)->Operand fail
    {
        let image  = try .storageImage(word, arguments, line)
        var reader = ArgumentReader{arguments}
        switch word
        {
        case .F_imageSize, .F_imageSamples:
            try .checkAllRead(reader, word, line)
            if word == .F_imageSamples and not image.shape.multisampled
            {
                fail .callError(word, line, "no matching overloaded function found")
            }

            let type = word == .F_imageSamples ? TypeInt : TypeTable.vectorType(.Int, image.sizes())
            return .value(type, .emit(cast(SpvOp, function.code), type, arguments[0].id), line)

        default:
            break
        }

        let isStore = word == .F_imageStore
        try .checkImageAccess(arguments[0], not isStore, isStore)
        if image.shape.format == .Unknown
        {
            .code.need(isStore ? SpvCapability.StorageImageWriteWithoutFormat : .StorageImageReadWithoutFormat)
        }

        let type = TypeTable.vectorType(image.scalar, 4)
        var operands: ImageInstruction
        operands.add(arguments[0].id)
        operands.add(try .read(ref reader, word, TypeTable.vectorType(.Int, image.texelCoordinates()), line))
        if image.shape.multisampled
        {
            operands.add(.Sample, try .read(ref reader, word, TypeInt, line))
        }

        operands.mask |= image.extension()
        if isStore
        {
            operands.add(try .read(ref reader, word, type, line))
        }

        try .checkAllRead(reader, word, line)
        if isStore
        {
            .emitVoid(.ImageWrite, operands.complete())
            return .noValue(line)
        }

        return .value(type, .emit(.ImageRead, type, operands.complete()), line)
    }

    // Compiles `subpassLoad`: it reads the attachment where the fragment is.
    private mtd callSubpassLoad(word: Word, arguments: [..] Operand, line: u32)->Operand fail
    {
        let image = try .imageArgument(word, arguments, line)
        if image.shape.dim != .SubpassData
        {
            fail .callError(word, line, "no matching overloaded function found")
        }

        let type   = TypeTable.vectorType(image.scalar, 4)
        var reader = ArgumentReader{arguments}
        var operands: ImageInstruction
        operands.add(arguments[0].id)
        operands.add(.splat(TypeTable.vectorType(.Int, 2), 0))
        if image.shape.multisampled
        {
            operands.add(.Sample, try .read(ref reader, word, TypeInt, line))
        }

        try .checkAllRead(reader, word, line)
        operands.mask |= image.extension()
        return .value(type, .emit(.ImageRead, type, operands.complete()), line)
    }

    private mtd const storageImage(word: Word, arguments: [..] const Operand, line: u32)->ImageArgument fail
    {
        let image = try .imageArgument(word, arguments, line)
        if image.shape.sampled != 2 or image.shape.dim == .SubpassData
        {
            fail .callError(word, line, "no matching overloaded function found")
        }

        return image
    }

    // Fails when an image does not let the shader read or write it.
    private mtd const checkImageAccess(image: Operand, isRead, isWritten: bool) fail
    {
        if isRead and image.access & .WriteOnly
        {
            fail .droppedQualifier(image.line, "writeonly")
        }

        if isWritten and image.access & .ReadOnly
        {
            fail .droppedQualifier(image.line, "readonly")
        }
    }

    mtd const droppedQualifier(line: u32, qualifier: string)->CompileError
    {
        return .error(line,
                      Format.toString("'%' : argument cannot drop memory qualifier when passed to formal parameter", qualifier))
    }

    // Compiles an atomic operation on a texel: a pointer to it, then the instruction for memory.
    private mtd callImageAtomic(function: *const BuiltinFunction, word: Word, arguments: [..] Operand, line: u32)->Operand fail
    {
        let image = try .storageImage(word, arguments, line)
        try .checkImageAccess(arguments[0], true, true)
        if not isInteger(image.scalar)
        {
            // An exchange moves bits whatever they mean.
            if image.scalar != .Float or word != .F_imageAtomicExchange
            {
                fail .callError(word, line, "only supported on integer images: the extension GL_EXT_shader_atomic_float is not implemented")
            }
        }
        else if image.shape.format != .R32i and
                image.shape.format != .R32ui and
                image.shape.format != .R64i and
                image.shape.format != .R64ui
        {
            fail .callError(word, line, "only supported on image with format r32i or r32ui")
        }

        let type        = TypeTable.scalarType(image.scalar)
        var reader      = ArgumentReader{arguments}
        let coordinates = try .read(ref reader, word, TypeTable.vectorType(.Int, image.texelCoordinates()), line)
        let sample      = image.shape.multisampled
                          ? try .read(ref reader, word, TypeInt, line)
                          : .constants.u32Constant(0)

        // The data, then the scope and the semantics.
        var ids: [8] Ref
        let dataCount = word == .F_imageAtomicLoad ? 0_u64 : word == .F_imageAtomicCompSwap ? 2_u64 : 1_u64
        var count     = 1_u64
        while count <= dataCount
        {
            ids[count] = try .read(ref reader, word, type, line)
            count      += 1
        }

        while reader.at < arguments.count and count < ids.count
        {
            ids[count] = try .read(ref reader, word, TypeInt, line)
            count      += 1
        }

        try .checkAllRead(reader, word, line)

        let image0  = try .pointerTo(arguments[0])
        let pointer = .emit(.ImageTexelPointer, .types.pointer(.Image, type), image0, coordinates, sample)
        if arguments[0].access & .NonUniform
        {
            .decorate(pointer, .NonUniform)
        }

        ids[0] = pointer
        return try .emitAtomic(function, word, image.scalar, ids[0 until count], dataCount, line)
    }
}

private func textureOpcode(traits: TextureTraits, isShadow, isExplicit: bool)->SpvOp
{
    if traits & .Fetch
    {
        return .ImageFetch
    }

    if traits & .Gather
    {
        return isShadow ? .ImageDrefGather : .ImageGather
    }

    // By projection, comparison, then explicit level.
    const Samples: [8] SpvOp = [
        .ImageSampleImplicitLod, .ImageSampleExplicitLod,
        .ImageSampleDrefImplicitLod, .ImageSampleDrefExplicitLod,
        .ImageSampleProjImplicitLod, .ImageSampleProjExplicitLod,
        .ImageSampleProjDrefImplicitLod, .ImageSampleProjDrefExplicitLod]

    return Samples[(traits & .Projective ? 4 : 0) + (isShadow ? 2 : 0) + (isExplicit ? 1 : 0)]
}
