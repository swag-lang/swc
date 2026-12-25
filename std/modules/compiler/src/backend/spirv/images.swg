#global internal

using Core

// Declares the images and the samplers of a shader, and reads and writes them.
struct SpirvImages
{
    private
    {
        module: maybe *const IrModule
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
    {
        .module = module
        .words  = words
        .views.clear()
        .loaded.clear()
    }

    // Forgets what the code before has loaded: it does not always run.
    mtd startBlock() { .loaded.clear(); }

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
    {
        return .words!.compute(.ImageSampleExplicitLod, .texelType(), [.combine(texture, sampler), at, SpvLodOperand, level])
    }

    // Reads one channel of four texels.
    mtd gather(texture, sampler: SpirvPlace, at, channel: u32)->u32
    {
        return .words!.compute(.ImageGather, .texelType(), [.combine(texture, sampler), at, channel])
    }

    // Reads a texel of a texture.
    mtd fetch(texture: SpirvPlace, at, level: u32)->u32
    {
        return .words!.compute(.ImageFetch, .texelType(), [.load(texture), at, SpvLodOperand, level])
    }

    // Returns the size of a mip level of a texture, as a value of type `type`.
    mtd extent(texture: SpirvPlace, level, type: u32)->u32
    {
        .words!.use(.ImageQuery)
        return .words.compute(.ImageQuerySizeLod, type, [.load(texture), level])
    }

    // Reads a texel of an image.
    mtd read(image: SpirvPlace, at: u32)->u32
    {
        let view = .viewOf(image.index)
        .views[view].isRead = true
        return .words!.compute(.ImageRead, .texelType(), [.load(image), at])
    }

    // Writes a texel of an image.
    mtd write(image: SpirvPlace, at, value: u32)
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

        const Plane    = 1_u32     // Dimension of an image
        const Sampled  = 1_u32     // Read with or without a sampler, and never written
        const Storage  = 2_u32
        const NoFormat = 0_u32

        // The other operands tell that it is not a depth image, that it has one layer and one sample.
        let words    = unwrap .words
        let resource = .module!.device.resources[table]
        let float    = words.floatType()
        let type     = resource.kind == .Sampler
                       ? words.typeOf(.TypeSampler)
                       : resource.kind == .Texture
                       ? words.typeOf(.TypeImage, [float, Plane, 0, 0, 0, Sampled, NoFormat])
                       : words.typeOf(.TypeImage, [float, Plane, 0, 0, 0, Storage, .formatOf(resource.format)])
        words.use(.RuntimeDescriptorArray)
        let id = words.newGlobal(.UniformConstant, words.typeOf(.TypeRuntimeArray, [type]))
        words.decorate(id, .DescriptorSet, [resource.set])
        words.decorate(id, .Binding, [resource.binding])
        .views.add(ImageView{table: table, id: id, type: type})
        return cast(u32, .views.count - 1)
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
