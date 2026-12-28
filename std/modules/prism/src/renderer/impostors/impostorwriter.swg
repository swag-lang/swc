using Core, Core.Math

internal struct ImpostorWriter
{
    views:     ConcatBuffer
    accessors: ConcatBuffer
    binary:    ConcatBuffer
    count:     u32
}

impl ImpostorWriter
{
    mtd begin()
    {
        let uv:      [4] Vector2 = [{0, 1}, {1, 1}, {1, 0}, {0, 0}]
        let indices: [6] u16     = [0, 1, 2, 0, 2, 3]
        let uvView               = .writeView(Swag.makeSlice(cast([*] const u8, uv), #sizeof(uv)), 0)
        let indexView            = .writeView(Slice.asBytes!{u16}(indices), 1)
        Format.append(ref .accessors,
                      """{"bufferView":%,"componentType":5126,"count":4,"type":"VEC2"},{"bufferView":%,"componentType":5123,"count":6,"type":"SCALAR"}""",
                      uvView,
                      indexView)
    }

    mtd add(quad: [4] Vector3, imageOrUv: [..] const u8, atlas = false)
    {
        var bounds: Bounds
        for point in quad
        {
            bounds.add(point)
        }

        let positionView = .writeView(Swag.makeSlice(cast([*] const u8, quad), #sizeof(quad)), 2 + .count * 2)
        let payloadView  = .writeView(imageOrUv, positionView + 1)
        Format.append(ref .accessors,
                      """,{"bufferView":%,"componentType":5126,"count":4,"type":"VEC3","min":[%,%,%],"max":[%,%,%]}""",
                      positionView,
                      bounds.min.x,
                      bounds.min.y,
                      bounds.min.z,
                      bounds.max.x,
                      bounds.max.y,
                      bounds.max.z)
        if atlas
        {
            Format.append(ref .accessors,
                          """,{"bufferView":%,"componentType":5126,"count":4,"type":"VEC2"}""",
                          payloadView)
        }

        .count += 1
    }

    mtd writeView(bytes: [..] const u8, index: u32)->u32
    {
        if index
        {
            .views.addNative(','_u8)
        }

        Format.append(ref .views, """{"buffer":0,"byteOffset":%,"byteLength":%}""", .binary.count(), bytes.count)
        .binary.addBytes(bytes, false)
        for _ in (4 - bytes.count % 4) % 4
        {
            .binary.addNative(0_u8)
        }

        return index
    }

    mtd save(path: string, layout: ImpostorLayout, atlas: [..] const u8 = []) fail
    {
        let atlasView = 2 + .count * 2
        if atlas.count
        {
            discard .writeView(atlas, atlasView)
        }

        var json: ConcatBuffer
        Format.append(ref json,
                      """{"asset":{"version":"2.0"},"extensionsUsed":["KHR_materials_unlit"],"buffers":[{"byteLength":%}],"bufferViews":[""",
                      .binary.count())
        .views.makeLinear()
        .accessors.makeLinear()
        json.addBytes(.views.toSlice())
        Format.append(ref json, """],"accessors":[""")
        json.addBytes(.accessors.toSlice())

        let sections: [4] string = ["images", "textures", "materials", "meshes"]
        for section in sections
        {
            Format.append(ref json, """],"%":[""", section)
            let entries = atlas.count and section != "meshes" ? 1_u32 : .count
            for view in entries
            {
                if view
                {
                    json.addNative(','_u8)
                }

                switch section
                {
                case "images":   Format.append(ref json, """{"bufferView":%,"mimeType":"%"}""", atlas.count ? atlasView : 3 + view * 2, atlas.count ? "image/ktx2" : "image/png")
                case "textures": Format.append(ref json, """{"sampler":0,"source":%}""", view)

                case "materials": Format.append(ref json,
                                                """{"alphaMode":"MASK","doubleSided":true,"extensions":{"KHR_materials_unlit":{}},"pbrMetallicRoughness":{"baseColorTexture":{"index":%}}}""",
                                                view)

                case "meshes": Format.append(ref json,
                                             """{"primitives":[{"attributes":{"POSITION":%,"TEXCOORD_0":%},"indices":1,"material":%}]}""",
                                             2 + view * (atlas.count ? 2 : 1),
                                             atlas.count ? 3 + view * 2 : 0,
                                             atlas.count ? 0 : view)
                }
            }
        }

        Format.append(ref json, """],"samplers":[{"wrapS":33071,"wrapT":33071,"minFilter":9987,"magFilter":9729}],"scenes":[{}],"scene":0}""")
        try .writePack(path, layout, ref json)
    }

    mtd addRelief(relief: *const ImpostorRelief)
    {
        let start = .count * 5
        var bounds: Bounds
        for position in relief.positions
        {
            bounds.add(position)
        }

        let positions = .writeView(Swag.makeSlice(cast([*] const u8, relief.positions.storage()), relief.positions.count * #sizeof(Vector3)), start)
        let normals   = .writeView(Swag.makeSlice(cast([*] const u8, relief.normals.storage()), relief.normals.count * #sizeof(Vector3)), start + 1)
        let tangents  = .writeView(Swag.makeSlice(cast([*] const u8, relief.tangents.storage()), relief.tangents.count * #sizeof(Vector4)), start + 2)
        let uv        = .writeView(Swag.makeSlice(cast([*] const u8, relief.uv.storage()), relief.uv.count * #sizeof(Vector2)), start + 3)
        let indices   = .writeView(Slice.asBytes!{u16}(relief.indices.toSlice()), start + 4)
        if .count
        {
            .accessors.addNative(','_u8)
        }

        Format.append(ref .accessors,
                      """{"bufferView":%,"componentType":5126,"count":%,"type":"VEC3","min":[%,%,%],"max":[%,%,%]}""",
                      positions,
                      relief.positions.count,
                      bounds.min.x,
                      bounds.min.y,
                      bounds.min.z,
                      bounds.max.x,
                      bounds.max.y,
                      bounds.max.z)
        Format.append(ref .accessors,
                      """,{"bufferView":%,"componentType":5126,"count":%,"type":"VEC3"},{"bufferView":%,"componentType":5126,"count":%,"type":"VEC4"},{"bufferView":%,"componentType":5126,"count":%,"type":"VEC2"},{"bufferView":%,"componentType":5123,"count":%,"type":"SCALAR"}""",
                      normals,
                      relief.normals.count,
                      tangents,
                      relief.tangents.count,
                      uv,
                      relief.uv.count,
                      indices,
                      relief.indices.count)
        .count += 1
    }

    mtd saveRelief(path: string, layout: ImpostorLayout, color, normal: [..] const u8, wind: MeshWind) fail
    {
        let base = .writeView(color, .count * 5)
        let map  = .writeView(normal, base + 1)
        var json: ConcatBuffer
        Format.append(ref json,
                      """{"asset":{"version":"2.0"},"extensionsUsed":["PRISM_mesh_wind"],"buffers":[{"byteLength":%}],"bufferViews":[""",
                      .binary.count())
        .views.makeLinear()
        .accessors.makeLinear()
        json.addBytes(.views.toSlice())
        Format.append(ref json, """],"accessors":[""")
        json.addBytes(.accessors.toSlice())
        Format.append(ref json,
                      """],"images":[{"bufferView":%,"mimeType":"image/ktx2"},{"bufferView":%,"mimeType":"image/ktx2"}],"textures":[{"source":0,"sampler":0},{"source":1,"sampler":0}],"materials":[{"alphaMode":"MASK","doubleSided":true,"normalTexture":{"index":1},"pbrMetallicRoughness":{"metallicFactor":0,"roughnessFactor":0.86,"baseColorTexture":{"index":0}}}],"meshes":[""",
                      base,
                      map)

        for view in .count
        {
            if view
            {
                json.addNative(','_u8)
            }

            let start = view * 5
            Format.append(ref json,
                          """{"extensions":{"PRISM_mesh_wind":{"branchBend":%,"leafFlutter":%}},"primitives":[{"attributes":{"POSITION":%,"NORMAL":%,"TANGENT":%,"TEXCOORD_0":%},"indices":%,"material":0}]}""",
                          wind.branchBend,
                          wind.leafFlutter,
                          start,
                          start + 1,
                          start + 2,
                          start + 3,
                          start + 4)
        }

        Format.append(ref json, """],"samplers":[{"wrapS":33071,"wrapT":33071,"minFilter":9987,"magFilter":9729}],"scenes":[{}],"scene":0}""")
        try .writePack(path, layout, ref json)
    }

    mtd writePack(path: string, layout: ImpostorLayout, json: *ConcatBuffer) fail
    {
        for _ in (4 - json.count() % 4) % 4
        {
            json.addNative(' '_u8)
        }

        let header: [5] u32 = [0x46546C67, 2, cast(u32, 28 + json.count() + .binary.count()),
                               cast(u32, json.count()), 0x4E4F534A]
        let bin: [2] u32 = [cast(u32, .binary.count()), 0x004E4942]
        json.makeLinear()
        .binary.makeLinear()
        let parts: [4] [..] const u8 = [Slice.asBytes!{u32}(header), json.toSlice() orelse [],
                                        Slice.asBytes!{u32}(bin), .binary.toSlice() orelse []]
        let descriptor = Swag.makeSlice(cast([*] const u8, ref layout), #sizeof(ImpostorLayout))
        var key        = Hash.xxHash64(descriptor)
        for part in parts
        {
            key = Hash.xxHash64(part, key)
        }

        var pack = Streaming.Pack.Writer.create(WorldPack.Producer, key)
        pack.add(0, WorldPack.Resource, parts, descriptor)
        try pack.save(path)
    }
}

internal struct ImpostorRegion
{
    left, right, bottom, top: s32
}

internal func impostorRegion(image: *const Pixel.Image)->ImpostorRegion
{
    var left   = image.width
    var right  = 0_s32
    var bottom = image.height
    var top    = 0_s32
    for y in 0 until image.height
    {
        for x in 0 until image.width where image.pixels[cast(u64, y * image.rowStride + x * 4 + 3)]
        {
            left   = Math.min(left, x)
            right  = Math.max(right, x + 1)
            bottom = Math.min(bottom, y)
            top    = Math.max(top, y + 1)
        }
    }

    if right == 0
    {
        // A one-sided mesh can have a fully transparent view.
        left   = image.width / 2
        right  = left + 1
        bottom = image.height / 2
        top    = bottom + 1
    }

    left   = Math.max(0, left - 2)
    right  = Math.min(image.width, right + 2)
    bottom = Math.max(0, bottom - 2)
    top    = Math.min(image.height, top + 2)
    return {left, right, bottom, top}
}

// Crop in texel space and move the four quad vertices to the same pixel boundaries.
internal func cropImpostor(image: *Pixel.Image, camera: OrbitCamera)->[4] Vector3
{
    let region = impostorRegion(image)
    let left   = region.left
    let right  = region.right
    let bottom = region.bottom
    let top    = region.top
    let axes   = camera.axes()
    let x      = axes.right * camera.halfHeight
    let y      = axes.up * camera.halfHeight
    let low    = camera.target - x - y + x * (2 * cast(f32, left) / cast(f32, image.width)) +
                 y * (2 * cast(f32, bottom) / cast(f32, image.height))
    let width  = x * (2 * cast(f32, right - left) / cast(f32, image.width))
    let height = y * (2 * cast(f32, top - bottom) / cast(f32, image.height))
    image.crop(left, image.height - top, right - left, top - bottom)
    return [low, low + width, low + width + height, low + height]
}

// Fill the hidden RGB nearest a silhouette to keep bilinear filtering from adding dark fringes.
// A small fixed radius leaves the mask byte untouched and works for both PNG and cooked mips.
internal func padImpostorColor(image: *Pixel.Image)
{
    let pixels = image.pixels.toSlice()
    let width  = image.width
    let height = image.height
    let stride = image.rowStride
    for y in 0 until height
    {
        for x in 0 until width
        {
            let at = cast(u64, y * stride + x * 4)
            if pixels[at + 3]
            {
                continue
            }

            var best = 5_s32
            var from = at
            for dy in Math.max(-2, -y) until Math.min(3, height - y)
            {
                for dx in Math.max(-2, -x) until Math.min(3, width - x)
                {
                    let distance = dx * dx + dy * dy
                    let neighbor = cast(u64, (y + dy) * stride + (x + dx) * 4)
                    if distance < best and pixels[neighbor + 3]
                    {
                        best = distance
                        from = neighbor
                    }
                }
            }

            Slice.copy(pixels[at until at + 3], pixels[from until from + 3])
        }
    }
}
