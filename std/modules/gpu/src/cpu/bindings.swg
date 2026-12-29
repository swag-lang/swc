#global #[Swag.StrictSafety]
#global internal

using Core

// Set of the bindless tables in the SPIR-V of the shaders.
const CpuTableSet = 0_u32

// Binding of each bindless table in the SPIR-V of the shaders.
const CpuTextureBinding        = 0_u32
const CpuSamplerBinding        = 1_u32
const CpuBufferBinding         = 2_u32
const CpuStorageTextureBinding = 3_u32
const CpuStructureBinding      = 4_u32

// Resolves the descriptor slots of a shader to the resources of a [[Gpu.CpuDevice]].
//
// The index a lookup carries is the index of a bindless table entry: shaders read it from their
// push constants and index the runtime array of their binding with it. The push constants are
// those of the command list at the draw or dispatch, zero-padded to the block of the pipeline.
struct CpuBindings
{
    #[Swag.View]
    device:   *CpuDevice
    push:     [MaxPushConstantBytes] u8
    pushSize: u32
}

internal impl CpuDevice
{
    // Returns the entry `index` of a table, or null when it names none.
    mtd entry(kind: DescriptorKind, index: u32)->maybe *const CpuEntry
    {
        let table = cast(u32, kind)
        if index >= .tables[table].count
        {
            return null
        }

        return ref .tables[table][index]
    }

    // Returns the texture an entry of the texture table names: the null texture for the null entry
    // and for a resource that no longer lives.
    mtd entryTexture(index: u32)->*SoftGpu.Image.Texture
    {
        let entry = .entry(.Texture, index)
        if not entry
        {
            return ref .nullTexture
        }

        var result: maybe *SoftGpu.Image.Texture = null
        switch entry.source
        {
        case .Texture:
            let texture = .textures.find(entry.id)
            if texture
            {
                result = ref texture.texture
            }

        case .TargetColor:
            let target = .targets.find(entry.id)
            if target and entry.index < target.desc.colorCount
            {
                result = ref target.colors[entry.index]
            }

        case .TargetDepth:
            let target = .targets.find(entry.id)
            if target
            {
                result = ref target.depth
            }

        case .TargetSamples:
            let target = .targets.find(entry.id)
            if target
            {
                result = ref target.samples[0]
            }

        default:
            break
        }

        return result ? result : ref .nullTexture
    }

    // Returns the texture of an entry of the storage texture table, or null.
    mtd entryStorage(index: u32)->maybe *SoftGpu.Image.Texture
    {
        let entry = .entry(.StorageTexture, index)
        if not entry or entry.source != .StorageTexture
        {
            return null
        }

        let texture = .textures.find(entry.id)
        return texture ? ref texture.texture : null
    }

    // Returns the bytes an entry of the buffer table names: the null buffer for the null entry and
    // for a resource that no longer lives.
    mtd entryBuffer(index: u32)->[..] u8
    {
        let entry = .entry(.Buffer, index)
        if not entry
        {
            return []
        }

        let buffer = entry.source == .Buffer ? .buffers.find(entry.id) : null
        if not buffer
        {
            return .nullBuffer.toSlice()
        }

        let size  = buffer.desc.size
        let first = Math.min(entry.offset, size)
        let count = entry.size ? Math.min(entry.size, size - first) : size - first
        return buffer.data.toSlice()[first until first + count]
    }

    // Returns the sampler an entry of the sampler table names: the null sampler for the null
    // entry and for a resource that no longer lives.
    mtd entrySampler(index: u32)->*SoftGpu.Image.Sampler
    {
        let entry = .entry(.Sampler, index)
        if not entry
        {
            return ref .nullSampler
        }

        let sampler = entry.source == .Sampler ? .samplers.find(entry.id) : null
        return sampler ? ref sampler.sampler : ref .nullSampler
    }
}

impl SoftGpu.Spirv.IStorageImageBindings for CpuBindings
{
    mtd impl storageImage(set, binding, index: u32)->SoftGpu.Spirv.StorageImageView
    {
        if set != CpuTableSet or binding != CpuStorageTextureBinding
        {
            return {}
        }

        let entry = .device.entry(.StorageTexture, index)
        if entry == null or entry.source != .StorageTexture
        {
            return {}
        }

        let texture = .device.textures.find(entry.id)
        return texture ? {ref texture.texture, entry.index, entry.firstLayer, entry.layerCount} : {}
    }
}

impl SoftGpu.Spirv.IBindings for CpuBindings
{
    mtd impl bufferBytes(set, binding, index: u32)->[..] u8
    {
        if set != CpuTableSet or binding != CpuBufferBinding
        {
            return []
        }

        return .device.entryBuffer(index)
    }

    mtd impl texture(set, binding, index: u32)->maybe *SoftGpu.Image.Texture
    {
        if set != CpuTableSet
        {
            return null
        }

        switch binding
        {
        case CpuTextureBinding:        return .device.entryTexture(index)
        case CpuStorageTextureBinding: return .device.entryStorage(index)
        default: return null
        }
    }

    mtd impl level(set, binding, index: u32)->u32
    {
        if set != CpuTableSet or binding != CpuStorageTextureBinding
        {
            return 0
        }

        let entry = .device.entry(.StorageTexture, index)
        return entry ? entry.index : 0
    }

    mtd impl sampler(set, binding, index: u32)->maybe *SoftGpu.Image.Sampler
    {
        if set != CpuTableSet or binding != CpuSamplerBinding
        {
            return null
        }

        return .device.entrySampler(index)
    }

    mtd impl accelerationStructure(set, binding, index: u32)->maybe *const SoftGpu.Ray.TopLevel
    {
        if set != CpuTableSet or binding != CpuStructureBinding
        {
            return null
        }

        return .device.entryScene(index)
    }

    mtd impl accelerationStructureAt(address: u64)->maybe *const SoftGpu.Ray.TopLevel => CpuDevice.sceneOf(.device.structureAt(address))

    mtd impl memory(address: u64, first: *u64)->[..] u8 => .device.addressedBuffer(address, first)
    mtd impl pushConstants()->[..] const u8 => .push[0 until .pushSize]
}
