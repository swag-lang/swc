#global internal

using Core, Core.Math

// Entries of the acceleration structure table of a [[Gpu.CpuDevice]] with ray queries.
const CpuStructureEntries = 1024_u32

// First device address of the acceleration structures, above those of the buffers. The address of a
// structure is this base plus its handle id, times the alignment.
const CpuStructureBase      = 0x0000_4000_0000_0000_u64
const CpuStructureAlignment = 256_u64

// The hierarchies of SoftGpu come from the builder of the traced scene, which the shaders walk too.
#assert(BvhMaxDepth < SoftGpu.Ray.MaxLevels)

// An acceleration structure of a [[Gpu.CpuDevice]].
struct CpuStructure
{
    live:           bool
    generation:     u32
    slot:           u32
    level:          AccelerationLevel
    geometries:     Array!{AccelerationGeometry}
    instanceBuffer: BufferHandle
    instanceOffset: u64
    maxInstances:   u32
    allowUpdate:    bool
    built:          bool
    bottom:         SoftGpu.Ray.BottomLevel
    top:            SoftGpu.Ray.TopLevel
}

// Builds a hierarchy of SoftGpu with [[buildBvh]].
func buildCpuHierarchy(boxes: [..] const SoftGpu.Ray.Box, nodes: *Array!{SoftGpu.Ray.Node}, order: *Array!{u32})
    where ends nodes
    where ends order
{
    var bounds: Array!{Bounds}
    bounds.reserve(boxes.count)
    for box in boxes
    {
        bounds.add(Bounds{{box.lo[0], box.lo[1], box.lo[2]}, {box.hi[0], box.hi[1], box.hi[2]}})
    }

    var built: Array!{BvhNode}
    discard buildBvh(bounds.toSlice(), 0, ref built, order)
    nodes.reserve(built.count)
    for node in built
    {
        nodes.add(SoftGpu.Ray.Node{{[node.lo.x, node.lo.y, node.lo.z], [node.hi.x, node.hi.y, node.hi.z]}, node.first, node.count})
    }
}

impl CpuDevice
{
    // Returns the acceleration structure `handle` names.
    mtd structure(handle: AccelerationStructureHandle)->*CpuStructure fail
    {
        let result = .structures.find(handle.id)
        if not result
        {
            fail Errors.BadParameterError{"the acceleration structure handle names no acceleration structure of this device"}
        }

        return result
    }

    // Returns the structure at a device address, or null.
    mtd structureAt(address: u64)->maybe *CpuStructure
    {
        if address < CpuStructureBase or address % CpuStructureAlignment
        {
            return null
        }

        let id = (address - CpuStructureBase) / CpuStructureAlignment
        return id <= Swag.U32.Max ? .structures.find(cast(u32, id)) : null
    }

    // Returns what rays trace in a structure, null unless it is a top level that was built.
    func sceneOf(structure: maybe *const CpuStructure)->maybe *const SoftGpu.Ray.TopLevel
    {
        return structure and structure.level == .Top and structure.built ? ref structure.top : null
    }

    // Returns the scene of an entry of the acceleration structure table, or null.
    mtd entryScene(index: u32)->maybe *const SoftGpu.Ray.TopLevel
    {
        let entry = .entry(.AccelerationStructure, index)
        if not entry or entry.source != .AccelerationStructure
        {
            return null
        }

        return sceneOf(.structures.find(entry.id))
    }

    // Returns the bytes of a buffer created with `AccelerationInput`, from `offset`.
    mtd inputBytes(handle: BufferHandle, offset: u64)->[..] const u8 fail
    {
        let buffer = try .buffer(handle)
        if not buffer.desc.usage.has(.AccelerationInput) or offset >= buffer.desc.size
        {
            fail Errors.BadParameterError{"an acceleration structure reads a buffer without the usage AccelerationInput, or past its end"}
        }

        return Swag.makeSlice(buffer.data.storage() + offset, buffer.desc.size - offset)
    }

    // Creates an acceleration structure, which holds nothing until it is built.
    mtd makeStructure(desc: AccelerationStructureDesc)->AccelerationStructureHandle fail
    {
        if not .caps.rayQuery
        {
            fail Swag.SystemError{"the CPU device has no ray queries"}
        }

        if desc.level == .Top
        {
            if not desc.maxInstances or desc.instanceOffset % 16
            {
                fail Errors.BadParameterError{"a top level holds at least one instance, from an offset that is a multiple of 16"}
            }

            discard try .inputBytes(desc.instanceBuffer, desc.instanceOffset)
        }
        else
        {
            if not desc.geometries.count
            {
                fail Errors.BadParameterError{"a bottom level holds at least one geometry"}
            }

            for part in desc.geometries
            {
                if part.vertexFormat == .Unorm8x4 or part.vertexFormat == .Float1
                {
                    fail Errors.BadParameterError{"acceleration structures require floating-point positions"}
                }

                discard try .inputBytes(part.vertexBuffer, part.vertexOffset)
                if part.indexBuffer.isValid()
                {
                    discard try .inputBytes(part.indexBuffer, part.indexOffset)
                }
            }
        }

        let result = .structures.take()
        result.level          = desc.level
        result.allowUpdate    = desc.allowUpdate
        result.instanceBuffer = desc.instanceBuffer
        result.instanceOffset = desc.instanceOffset
        result.maxInstances   = desc.maxInstances
        result.geometries.add(desc.geometries)
        return {.structures.idOf(result)}
    }

    // Builds a structure from the content of its buffers, or refits it when `update` is set.
    mtd buildStructure(handle: AccelerationStructureHandle, instanceCount: u32, update: bool) fail
    {
        let structure = try .structure(handle)
        if update and (not structure.allowUpdate or not structure.built)
        {
            fail Errors.BadParameterError{"an update names an acceleration structure that was not created with allowUpdate, or never built"}
        }

        // A build that fails leaves nothing to trace.
        structure.built = false
        if structure.level == .Top
        {
            try .readInstances(structure, instanceCount)
            if update
            {
                structure.top.update(ref buildCpuHierarchy)
            }
            else
            {
                structure.top.build(ref buildCpuHierarchy)
            }
        }
        else
        {
            structure.bottom.clear()
            for part in structure.geometries
            {
                try .readGeometry(ref structure.bottom, deref part)
            }

            if update
            {
                structure.bottom.update(ref buildCpuHierarchy)
            }
            else
            {
                structure.bottom.build(ref buildCpuHierarchy)
            }
        }

        structure.built = true
    }

    // Reads the triangles of a geometry into a bottom level.
    private mtd readGeometry(bottom: *SoftGpu.Ray.BottomLevel, part: AccelerationGeometry) fail
    {
        let vertices   = try .inputBytes(part.vertexBuffer, part.vertexOffset)
        let components = part.vertexFormat == .Float2 ? 2_u64 : 3
        let indexed    = part.indexBuffer.isValid()
        let indexBytes = part.indexFormat == .U16 ? 2_u64 : 4
        let count      = indexed ? part.indexCount : part.vertexCount
        var indices: [..] const u8 = []
        if indexed
        {
            indices = try .inputBytes(part.indexBuffer, part.indexOffset)
            if cast(u64, count) * indexBytes > indices.count
            {
                fail Errors.BadParameterError{"the indices of an acceleration structure leave their buffer"}
            }
        }

        bottom.addGeometry(part.opaque)
        for triangle in count / 3
        {
            var corners: [3] [3] f32
            for corner in 3
            {
                var vertex = triangle * 3 + corner
                if indexed
                {
                    let at = indices.buffer + vertex * indexBytes
                    vertex = 0
                    Memory.copy(ref vertex, at, indexBytes)
                }

                let first = cast(u64, vertex) * part.vertexStride
                if first + components * 4 > vertices.count
                {
                    fail Errors.BadParameterError{"a vertex of an acceleration structure leaves its buffer"}
                }

                Memory.copy(ref corners[corner], vertices.buffer + first, components * 4)
            }

            bottom.addTriangle(corners[0], corners[1], corners[2])
        }
    }

    // Reads the instances of a top level. An instance whose address is zero is inactive.
    private mtd readInstances(structure: *CpuStructure, instanceCount: u32) fail
    {
        let count = instanceCount ? instanceCount : structure.maxInstances
        if count > structure.maxInstances
        {
            fail Errors.BadParameterError{"a build of a top level holds more instances than the structure was created for"}
        }

        let bytes = try .inputBytes(structure.instanceBuffer, structure.instanceOffset)
        if cast(u64, count) * #sizeof(AccelerationInstance) > bytes.count
        {
            fail Errors.BadParameterError{"the instances of a top level leave their buffer"}
        }

        structure.top.clear()
        for index in cast(u64, count)
        {
            var record: AccelerationInstance
            Memory.copy(ref record, bytes.buffer + index * #sizeof(AccelerationInstance), #sizeof(AccelerationInstance))
            with var instance: SoftGpu.Ray.Instance
            {
                .toWorld     = record.transform
                .customIndex = record.customIndexMask & AccelerationInstance.MaxCustomIndex
                .mask        = record.customIndexMask >> 24
                .hitOffset   = record.offsetFlags & 0xFF_FFFF
                .flags       = record.offsetFlags >> 24
            }

            if record.structure
            {
                let bottom = .structureAt(record.structure)
                if not bottom or bottom.level != .Bottom or not bottom.built
                {
                    fail Errors.BadParameterError{"an instance of a top level names no bottom level that was built"}
                }

                instance.level = ref bottom.bottom
            }

            structure.top.addInstance(instance)
        }
    }
}
