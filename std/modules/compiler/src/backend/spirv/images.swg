#global #[Swag.StrictSafety]
#global internal

using Core

// Declares the images and the samplers of a shader, and reads and writes them.
struct SpirvImages
{
    private
    {
        #[Swag.View]
        module: maybe *const IrModule
        #[Swag.View]
        words:  maybe *SpirvWords
        views:  Array!{ImageView}
        loaded: Array!{LoadedImage}
    }
}

// Holds a variable for a table of images or of samplers.
private struct ImageView
{
    table:     u32     // Its place in [[Compiler.IrDevice.resources]]
    id:        u32
    type:      u32     // Type of what a descriptor gives
    isRead:    bool
    isWritten: bool
}

// Remembers what the current block took out of a table.
private struct LoadedImage
{
    table, descriptor: u32
    id: u32
}

impl SpirvImages
{
    // Starts a shader.
    mtd start(module: *const IrModule, words: *SpirvWords)
        where .module keeps module
        where .words keeps words
        where ends .views
    {
        .module = module
        .words  = words
        .views.clear()
        .loaded.clear()
    }

    // Forgets what the code before has loaded: it does not always run.
    mtd startBlock() { .loaded.clear() }

    // Says what the shader never does with each image that it could write.
    mtd finish()
    {
        for ref view in .views where .module!.device.resources[view.table].kind == .Image
        {
            if not view.isRead
            {
                .words!.decorate(view.id, .NonReadable)
            }

            if not view.isWritten
            {
                .words!.decorate(view.id, .NonWritable)
            }
        }
    }

    // Reads the four channels of a texture between its texels, in the mip level that the coordinates of the neighbor
    // fragments give, plus `bias` unless it is zero.
    mtd sample(texture, sampler: SpirvPlace, at, bias: u32)->u32
        where ends .words.code
        where ends .views
    {
        var given: Array!{u32} = [.combine(texture, sampler), at]
        if bias != 0
        {
            given.add([SpvBiasOperand, bias])
        }

        return .words!.compute(.ImageSampleImplicitLod, .texelType(), given.toSlice())
    }

    // Does the same in the mip level `level`.
    mtd sampleLevel(texture, sampler: SpirvPlace, at, level: u32)->u32
        where ends .words.code
        where ends .views
    {
        return .words!.compute(.ImageSampleExplicitLod, .texelType(), [.combine(texture, sampler), at, SpvLodOperand, level])
    }

    // Does the same in the mip level that the changes `dx` and `dy` of the coordinates give.
    mtd sampleGradient(texture, sampler: SpirvPlace, at, dx, dy: u32)->u32
        where ends .words.code
        where ends .views
    {
        return .words!.compute(.ImageSampleExplicitLod, .texelType(), [.combine(texture, sampler), at, SpvGradOperand, dx, dy])
    }

    // Compares the texels around some coordinates with `reference`, in the mip level `level`.
    mtd sampleCompare(texture, sampler: SpirvPlace, at, reference, level: u32)->u32
        where ends .words.code
        where ends .views
    {
        return .words!.compute(.ImageSampleDrefExplicitLod, .words.floatType(), [.combine(texture, sampler), at, reference, SpvLodOperand, level])
    }

    // Reads one channel of four texels.
    mtd gather(texture, sampler: SpirvPlace, at, channel: u32)->u32
        where ends .words.code
        where ends .views
    {
        return .words!.compute(.ImageGather, .texelType(), [.combine(texture, sampler), at, channel])
    }

    // Reads a texel of a texture. `part` is its mip level, or its sample when it has several.
    mtd fetch(texture: SpirvPlace, at, part: u32)->u32
        where ends .words.code
        where ends .views
    {
        let resource = ref .module!.device.resources[texture.index]
        let type     = resource.isInteger ? .words!.vectorType(.words.uintType(), 4) : .texelType()
        let which    = resource.shape == .Samples ? SpvSampleOperand : SpvLodOperand
        return .words!.compute(.ImageFetch, type, [.load(texture), at, which, part])
    }

    // Returns the size of a texture or of an image, as a value of type `type`. `level` is zero for one without mip levels.
    mtd extent(texture: SpirvPlace, level, type: u32)->u32
        where ends .words.code
        where ends .views
    {
        .words!.use(.ImageQuery)
        return level == 0
               ? .words.compute(.ImageQuerySize, type, [.load(texture)])
               : .words.compute(.ImageQuerySizeLod, type, [.load(texture), level])
    }

    // Returns the number that `op` gives of a texture.
    mtd count(op: SpvOp, texture: SpirvPlace)->u32
        where ends .words.code
        where ends .views
    {
        .words!.use(.ImageQuery)
        return .words.compute(op, .words.uintType(), [.load(texture)])
    }

    // Reads a texel of an image.
    mtd read(image: SpirvPlace, at: u32)->u32
        where ends .words.code
        where ends .views
    {
        let view = .viewOf(image.index)
        .views[view].isRead = true
        return .words!.compute(.ImageRead, .texelType(), [.load(image), at])
    }

    // Writes a texel of an image.
    mtd write(image: SpirvPlace, at, value: u32)
        where ends .words.code
        where ends .views
    {
        let view = .viewOf(image.index)
        .views[view].isWritten = true
        .words!.emit(.ImageWrite, [.load(image), at, value])
    }
}

private impl SpirvImages
{
    mtd texelType()->u32 => .words!.vectorType(.words.floatType(), 4)

    // Returns the variable of a table.
    mtd viewOf(table: u32)->u32
    {
        for view, i in .views where view.table == table
        {
            return cast(u32, i)
        }

        let words    = unwrap .words
        let resource = ref .module!.device.resources[table]
        let type     = resource.kind == .Sampler ? words.typeOf(.TypeSampler) : .imageTypeOf(resource)
        words.use(.RuntimeDescriptorArray)
        let id = words.newGlobal(.UniformConstant, words.typeOf(.TypeRuntimeArray, [type]))
        words.decorate(id, .DescriptorSet, [resource.set])
        words.decorate(id, .Binding, [resource.binding])
        return addIndexed(ref .views, ImageView{table: table, id: id, type: type})
    }

    mtd imageTypeOf(resource: *const IrResource)->u32
    {
        const Sampled = 1_u32     // Read with or without a sampler, and never written
        const Storage = 2_u32
        const Dimensions: [#typeof(IrImageShape).values.count] u32 = [1, 1, 2, 3, 1]

        // The zero tells that nothing is known of a depth.
        let words     = unwrap .words
        let texel     = resource.isInteger ? words.uintType() : words.floatType()
        let dimension = Dimensions[cast(u8, resource.shape)]
        let hasPlanes = resource.shape == .Planes ? 1_u32 : 0
        let isSampled = resource.shape == .Samples ? 1_u32 : 0
        let isImage   = resource.kind == .Image
        return words.typeOf(.TypeImage, [texel,
                                         dimension,
                                         0,
                                         hasPlanes,
                                         isSampled,
                                         isImage ? Storage : Sampled,
                                         isImage ? .formatOf(resource.format) : 0_u32])
    }

    // Returns the number that SPIR-V gives to a format.
    mtd formatOf(format: IrImageFormat)->u32
    {
        const Codes = [1_u32, 2, 3, 4, 6, 7, 9]
        if format > .Rgba8
        {
            .words!.use(.StorageImageExtendedFormats)
        }

        return Codes[cast(u8, format)]
    }

    // Takes an image or a sampler out of its table, once in a block.
    mtd load(place: SpirvPlace)->u32
    {
        for item in .loaded where item.table == place.index and item.descriptor == place.descriptor
        {
            return item.id
        }

        let words   = unwrap .words
        let view    = .views[.viewOf(place.index)]
        let pointer = words.compute(.AccessChain, words.pointerType(.UniformConstant, view.type), [view.id, place.descriptor])
        let id      = words.compute(.Load, view.type, [pointer])
        if not place.isUniform
        {
            words.use(.ShaderNonUniform)
            words.use(.module!.device.resources[place.index].kind == .Image ? .StorageImageArrayNonUniformIndexing : .SampledImageArrayNonUniformIndexing)
            words.decorate(pointer, .NonUniform)
            words.decorate(id, .NonUniform)
        }

        .loaded.add(LoadedImage{place.index, place.descriptor, id})
        return id
    }

    // Gives its sampler to a texture. A device wants it in the block that uses it.
    mtd combine(texture, sampler: SpirvPlace)->u32
    {
        let words = unwrap .words
        let image = .load(texture)
        let how   = .load(sampler)
        let type  = words.typeOf(.TypeSampledImage, [.views[.viewOf(texture.index)].type])
        let id    = words.compute(.SampledImage, type, [image, how])
        if not texture.isUniform or not sampler.isUniform
        {
            words.decorate(id, .NonUniform)
        }

        return id
    }
}
