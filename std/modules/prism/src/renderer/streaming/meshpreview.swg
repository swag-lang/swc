#global internal

using Core, Core.Math, Swag

private const PreviewGrid = 32_u32
private const PreviewCells = PreviewGrid * PreviewGrid * PreviewGrid
private const PreviewFaces = 128 * 1024_u64

// A temporary first mesh for external decoders or plain static glTF triangles.
// An occupied cell keeps only one source vertex. No preview enters the cache.
func meshPreviewBytes(file: *const PrimitiveFile, grid: u32 = 0)->u64
{
    if not file.decoder.isEmpty()
    {
        if file.ranges.count != 1 or file.bounds.isEmpty() or
           not Swag.makeInterface(null, unwrap file.decoder.selection.type, IPrimitivePreviewDecoder)
        {
            return 0
        }

        let side = cast(u64, grid ? grid : previewSide(file))
        // Charge the mapped input, decoder workspace, the worst case vertex and face
        // streams, their hash tables and both copies of the geometric level series.
        let workspace = file.decoder.previewWorkingBytes ? file.decoder.previewWorkingBytes : file.decoder.workingBytes
        let input = Cook.addWorkingBytes(workspace, file.ranges[0].size, 1)
        let stride = #sizeof(Vertex) + (4 + 2 * file.hlodSets) * #sizeof(f32)
        let indices = 12 * #sizeof(u32)
        let vertices = file.generatesTangents() ? 12_u64 : 1_u64
        return Cook.addWorkingBytes(input, side * side * side, 512 + 6 * (vertices * stride + indices))
    }

    let source = ref file.recipe.primitive
    if file.flagsStreams() or file.bounds.isEmpty() or file.recipe.dracoDecoder.type or
       source.mode != Gltf.TrianglesMode or source.targets.count or source.attributes.joints0 != Gltf.Missing
    {
        return 0
    }

    for range in file.ranges where range.isEncoded()
    {
        return 0
    }
    return Cook.addWorkingBytes(16 * 1024 * 1024, file.vertexCount, #sizeof(u16))
}

#[Swag.NoCopy]
private struct PreviewAccessor
{
    file: File.FileStream
    data: Gltf.AccessorData = {bytes: [], stride: 0, count: 0, components: 0, componentType: 0, normalized: false}
    start: u64
    elements: u64
    elementBytes: u64
    bytes: Array!{u8}
    first: u64 = Swag.U64.Max
    end:   u64
}

private impl PreviewAccessor
{
    mtd open(file: *const PrimitiveFile, accessor: u32) fail
    {
        if accessor >= file.recipe.accessors.count
        {
            fail Errors.UnsupportedFormatError{}
        }

        let entry = ref file.recipe.accessors[accessor]
        if entry.sparse.count or entry.bufferView >= file.recipe.views.count
        {
            fail Errors.UnsupportedFormatError{}
        }
        let view = ref file.recipe.views[entry.bufferView]
        let range = ref file.ranges[file.recipe.viewRanges[entry.bufferView]]
        let offset = file.recipe.viewOffsets[entry.bufferView]
        let components = Gltf.componentCount(entry.kind)
        let width = cast(u64, Gltf.componentSize(entry.componentType)) * components
        let stride = view.byteStride ? view.byteStride : width
        if not width or width > stride or offset > range.size or view.byteLength > range.size - offset or
           entry.byteOffset > view.byteLength or range.offset > Swag.U64.Max - range.size
        {
            fail Errors.InvalidFormatError{}
        }

        let bytes = view.byteLength - entry.byteOffset
        if entry.count and (bytes < width or entry.count - 1 > (bytes - width) / stride)
        {
            fail Errors.InvalidFormatError{}
        }

        .file = try File.openRead(range.path)
        .start = range.offset + offset + entry.byteOffset
        .elements = Math.max(1_u64, 64 * 1024 / stride)
        .elementBytes = width
        .data = {bytes: [], stride: stride, count: entry.count, components, componentType: entry.componentType, normalized: entry.normalized}
    }

    mtd element(index: u64)->Gltf.AccessorData fail
    {
        if index >= .data.count
        {
            fail Errors.InvalidFormatError{}
        }

        if index < .first or index >= .end
        {
            let count = Math.min(.data.count - index, .elements)
            .first = index
            .end = index + count
            .bytes.resizeUninitialized((count - 1) * .data.stride + .elementBytes)
            if not try .file.readExactAt(.start + index * .data.stride, .bytes.toSlice())
            {
                fail Errors.InvalidFormatError{}
            }
        }

        let offset = (index - .first) * .data.stride
        var result = .data
        result.count = 1
        result.bytes = .bytes.toSlice()[offset until offset + .elementBytes]
        return result
    }

    mtd index(at: u64)->u32 fail
    {
        let value = try .element(at)
        switch value.componentType
        {
        case Gltf.ComponentUnsignedByte: return value.bytes[0]
        case Gltf.ComponentUnsignedShort: return Math.readLittleEndian!{u16}(value.bytes, 0)
        case Gltf.ComponentUnsignedInt: return Math.readLittleEndian!{u32}(value.bytes, 0)
        }
        fail Errors.InvalidFormatError{}
    }
}

private func previewCell(position: Vector3, bounds: Bounds)->u32
{
    func coordinate(value, low, high: f32)->u32
    {
        let width = cast(f64, high) - low
        if width <= 0
        {
            return 0
        }
        let unit = (cast(f64, value) - low) / width
        return cast(u32, Math.clamp(unit * PreviewGrid, 0.0, cast(f64, PreviewGrid - 1)))
    }

    let x = coordinate(position.x, bounds.min.x, bounds.max.x)
    let y = coordinate(position.y, bounds.min.y, bounds.max.y)
    let z = coordinate(position.z, bounds.min.z, bounds.max.z)
    return (z * PreviewGrid + y) * PreviewGrid + x
}

// Reduce the grid before giving up on a mesh. The source and decoder charge
// stays intact. The same side must be used for admission and every decode step.
func meshPreviewGrid(file: *const PrimitiveFile, limit: u64)->u32
{
    if file.decoder.isEmpty()
    {
        return 0
    }

    var side = previewSide(file)
    while side > 2 and meshPreviewBytes(file, side) > limit
    {
        side -= 1
    }

    return side
}

func decodeMeshPreview(context: *Streaming.DecodeContext, file: *const PrimitiveFile, cooking: bool, grid: u32) fail
{
    if Swag.jit() and cooking
    {
        fail Errors.UnsupportedFormatError{"asynchronous mesh cooking is unavailable during compile-time execution"}
    }

    let primitive = try buildMeshPreview(context, file, grid)
    let streams = GeometryStreams.build(ref primitive)
    let head = geometryHead(ref primitive, streams)
    let view = streams.view(primitive.indices.toSlice())
    if not cooking
    {
        encodeGeometry(ref context.output, head, view)
        return
    }

    var bytes: Array!{u8}
    encodeGeometry(ref bytes, head, view)
    var delivery: CookedMesh
    delivery.infos.add({bytes.count, cast(u32, primitive.indices.count), 0})
    delivery.levels.add(#move bytes)
    if not file.decoder.isEmpty()
    {
        // A temporary mesh can itself be instanced thousands of times. Deliver its
        // distant cut first, with the measured deviation driving normal refinement.
        var side = grid
        while side > 3 and delivery.levels.count < MeshCook.MaxLevels
        {
            if context.isCancelled()
            {
                fail Swag.SystemError{"the coarse geometry read was cancelled"}
            }

            side = Math.max(3_u32, side / 2)
            let proxy = DistantMesh.build(view, head.center, side)
            let previous = delivery.infos.back()
            if proxy.indices.count and proxy.indices.count * 2 < previous.indexCount
            {
                var coarse: Array!{u8}
                encodeLevel(ref coarse, head, streams, proxy.indices.toSlice())
                delivery.infos.add({coarse.count, cast(u32, proxy.indices.count), Math.max(previous.error, proxy.error)})
                delivery.levels.add(#move coarse)
            }
        }
    }

    appendCookedMesh(ref context.output, delivery, false)
}

// Scale the linear resolution with the fourth root of source complexity. A surface
// then has roughly square-root complexity. Cell indices fit in a 16-bit face key.
private func previewSide(file: *const PrimitiveFile)->u32
{
    var side = 2_u64
    while side * side * side * side < file.vertexCount and (side + 1) * (side + 1) * (side + 1) <= Swag.U16.Max
    {
        side += 1
    }

    return cast(u32, side)
}

private func buildMeshPreview(context: *const Streaming.DecodeContext, file: *const PrimitiveFile, grid: u32)->Primitive fail
{
    if not file.decoder.isEmpty()
    {
        let range = ref file.ranges[0]
        var source = try File.MappedFile.open(range.path, share: .Read | .Delete)
        let region = try source.map(range.offset, range.size)
        return try file.decodePreview(region.bytes(), grid, context.cancellationFlag())
    }

    let source = ref file.recipe.primitive
    let attributes = ref source.attributes
    var positions: PreviewAccessor
    try positions.open(file, attributes.position)
    if positions.data.components != 3 or positions.data.count != file.vertexCount or
       not file.bounds.min.isFinite() or not file.bounds.max.isFinite()
    {
        fail Errors.InvalidFormatError{}
    }

    var result: #returntype
    var cells: Array!{u32}
    cells.resize(PreviewCells)
    var vertexOf: Array!{u16}
    vertexOf.resizeUninitialized(file.vertexCount)
    var representatives: Array!{u64}
    for vertex in file.vertexCount
    {
        if not (vertex % 4096) and context.isCancelled()
        {
            fail Swag.SystemError{"the coarse geometry read was cancelled"}
        }

        let item = try positions.element(vertex)
        let position = item.vector3(0)
        if not position.isFinite()
        {
            fail Errors.InvalidFormatError{}
        }

        let cell = previewCell(position, file.bounds)
        if not cells[cell]
        {
            result.positions.add(position)
            representatives.add(vertex)
            cells[cell] = cast(u32, result.positions.count)
        }
        vertexOf[vertex] = cast(u16, cells[cell] - 1)
    }

    let indexed = source.indices != Gltf.Missing
    var indices: PreviewAccessor
    if indexed
    {
        try indices.open(file, source.indices)
        if indices.data.components != 1 or indices.data.count != file.indexCount
        {
            fail Errors.InvalidFormatError{}
        }
    }

    var emitted: HashTable!{u64, bool}
    for triangle in file.indexCount / 3
    {
        if not (triangle % 4096) and context.isCancelled()
        {
            fail Swag.SystemError{"the coarse geometry read was cancelled"}
        }

        var corners: [3] u32
        for corner in 3_u32
        {
            let at = 3 * triangle + corner
            let vertex = indexed ? try indices.index(at) : cast(u32, at)
            if vertex >= file.vertexCount
            {
                fail Errors.InvalidFormatError{}
            }
            corners[corner] = vertexOf[vertex]
        }

        let a = corners[0]
        let b = corners[1]
        let c = corners[2]
        if a == b or a == c or b == c
        {
            continue
        }

        let low = Math.min(a, Math.min(b, c))
        let high = Math.max(a, Math.max(b, c))
        let mid = a + b + c - low - high
        let key = (cast(u64, low) << 32) | (cast(u64, mid) << 16) | high
        if not emitted.tryFind(key)
        {
            emitted.add(key, true)
            result.indices.add(corners)
            if result.triangleCount() == PreviewFaces
            {
                break
            }
        }
    }

    if result.indices.isEmpty()
    {
        fail Errors.InvalidFormatError{"the coarse mesh has no triangles"}
    }

    try copyPreviewAttributes(file, representatives.toSlice(), ref result)
    return result
}

private func copyPreviewAttributes(file: *const PrimitiveFile, vertices: [..] const u64, primitive: *Primitive) fail
{
    let attributes = ref file.recipe.primitive.attributes
    if attributes.normal != Gltf.Missing
    {
        var normals: PreviewAccessor
        try normals.open(file, attributes.normal)
        if normals.data.components != 3
        {
            fail Errors.InvalidFormatError{}
        }
        for vertex in vertices
        {
            let item = try normals.element(vertex)
            primitive.normals.add(item.vector3(0).normalizedOrZero())
        }
    }

    for set in 4_u32
    {
        let accessor = attributes.texCoord(cast(u32, set))
        if accessor == Gltf.Missing
        {
            continue
        }
        var uv: PreviewAccessor
        try uv.open(file, accessor)
        if uv.data.components != 2
        {
            fail Errors.InvalidFormatError{}
        }

        if primitive.texCoordSets.count <= set
        {
            primitive.texCoordSets.resize(set + 1)
        }
        for vertex in vertices
        {
            let item = try uv.element(vertex)
            primitive.texCoordSets[set].add(item.vector2(0))
        }
    }

    if attributes.color0 != Gltf.Missing
    {
        var colors: PreviewAccessor
        try colors.open(file, attributes.color0)
        if colors.data.components != 3 and colors.data.components != 4
        {
            fail Errors.InvalidFormatError{}
        }
        for vertex in vertices
        {
            let item = try colors.element(vertex)
            let value = item.vector3(0)
            primitive.colors.add({value.x, value.y, value.z, item.components == 4 ? item.float(0, 3) : 1})
        }
    }
}
