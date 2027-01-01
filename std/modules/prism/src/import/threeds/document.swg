#global namespace ThreeDs

using Core, Core.Math, Prism.Usd

const NoIndex = Swag.U32.Max

// One texture of a material.
struct MapEntry
{
    name:     String
    amount:   f32     = 1     // Share of the texture, from 0 to 1.
    scale:    Vector2 = {1, 1}
    offset:   Vector2     // V points up.
    rotation: f32         // Degrees, around the center of the image.
    clamps:   bool        // Whether the image shows once.
    mirrors:  bool        // Whether every other repetition is mirrored.
    isInverted: bool      // Whether the image shows as its negative.
    isTinted:   bool      // Whether two colors replace those of the image.
}

struct MaterialEntry
{
    name:         String
    diffuse:      Vector3 = {0.8, 0.8, 0.8}
    specular:     Vector3
    shininess:    f32     // Width of the highlight, from 0 to 1 for a sharp one.
    strength:     f32     // Strength of the highlight.
    transparency: f32
    glow:         f32     // Share of the diffuse color emitted.
    isMetal:      bool
    isTwoSided:   bool
    isDecal:      bool
    isAdditive:   bool
    isWire:       bool
    isFlat:       bool
    isFaceMapped: bool
    diffuseMap:   MapEntry
    secondMap:    MapEntry     // Drawn over `diffuseMap`.
    opacityMap:   MapEntry
    bumpMap:      MapEntry
    specularMap:  MapEntry
    shininessMap: MapEntry
    glowMap:      MapEntry
    reflection:   MapEntry
}

// The faces of a mesh drawn with one material.
struct FaceGroup
{
    material: String
    faces:    Array!{u16}
}

struct MeshEntry
{
    name:      String
    positions: Array!{Vector3}     // In the space of the file, whatever moves the object.
    texCoords: Array!{Vector2}     // V points up. One per position, or none.
    corners:   Array!{u32}         // Three per face.
    masks:     Array!{u32}         // Smoothing groups of each face, one bit each, or none.
    groups:    Array!{FaceGroup}
    axes:      Matrix4x4     // From the space of the object to that of the file, for row vectors.
    hasAxes:   bool
    isHidden:  bool
}

struct LightEntry
{
    name:      String
    position:  Vector3
    target:    Vector3
    color:     Vector3 = {1, 1, 1}
    intensity: f32     = 1
    range:     f32     // Distance where the light ends, or zero.
    isSpot:    bool
    isOff:     bool
    hotspot:   f32     // Full angles, in degrees.
    falloff:   f32
}

struct CameraEntry
{
    name:     String
    position: Vector3
    target:   Vector3
    roll:     f32     // Degrees.
    lens:     f32     // Focal length in millimeters.
    near:     f32
    far:      f32
}

// What a node of the keyframer moves.
enum NodeKind: u8
{
    Object
    Camera
    CameraTarget
    Light     // A light, with a target or not.
    LightTarget
}

// One key of a track.
struct Key
{
    frame:      s32
    tension:    f32
    continuity: f32
    bias:       f32
    easeTo:     f32
    easeFrom:   f32
    value:      [4] f32
}

struct Track
{
    keys:    Array!{Key}     // By increasing frame.
    repeats: bool            // Whether the keys play again after the last one.
}

struct NodeEntry
{
    kind:     NodeKind
    name:     String     // Name of the object that the node places.
    instance: String     // Name of this copy, or empty.
    id:       u32
    parent:   u32 = NoIndex     // `id` of another node.
    pivot:    Vector3
    position: Track
    rotation: Track     // Axis, then angle in radians from the previous key.
    scale:    Track
    fov:      Track
    roll:     Track
    color:    Track
    hotspot:  Track
    falloff:  Track
    hide:     Track     // Each key shows or hides the node in turn.
}

// What a file holds, before it becomes a scene.
struct Document
{
    meshes:    Array!{MeshEntry}
    lights:    Array!{LightEntry}
    cameras:   Array!{CameraEntry}
    materials: Array!{MaterialEntry}
    nodes:     Array!{NodeEntry}
    start:     s32     // Frames of the animation.
    end:       s32
    ignored:   Array!{String}
}

private const NoParent = 0xFFFF_u16

// Keys over all the tracks of a file.
private const MinKeys = 16_u64 * 1024 * 1024
private func maxKeys()->u64 => hostLimit(MinKeys, 64)

impl Document
{
    mtd read(bytes: [..] const u8) fail
        where ends .ignored
        where ends .materials
    {
        var file = ChunkReader{bytes: bytes}
        if bytes.count < 6 or try file.readU16() != 0x4D4D
        {
            fail invalidError("3DS file has no main chunk")
        }

        // Tools disagree on the length of the main chunk, which is the whole file.
        discard try file.readU32()
        var chunk: Chunk
        while try file.next(ref chunk)
        {
            switch chunk.id
            {
            case 0x3D3D: try .readEditor(ref chunk.body)
            case 0xB000: try .readKeyframer(ref chunk.body)
            default:     break
            }
        }
    }

    mtd ignore(name: string)
        where ends .ignored
    {
        for known in .ignored where known.toString() == name
        {
            return
        }

        .ignored.add(String.from(name))
    }

    private mtd readEditor(body: *ChunkReader) fail
    {
        var chunk: Chunk
        while try body.next(ref chunk)
        {
            switch chunk.id
            {
            case 0xAFFF: try .readMaterial(ref chunk.body)
            case 0x4000: try .readObject(ref chunk.body)
            case 0x1101: .ignore("3DS background image")
            case 0x1201: .ignore("3DS background color")
            case 0x1301: .ignore("3DS background gradient")
            case 0x2201: .ignore("3DS fog")
            case 0x2301: .ignore("3DS distance cue")
            case 0x2303: .ignore("3DS layered fog")

            case 0x0100:
                let scale = try chunk.body.readF32()
                if scale != 1 and scale != 0
                {
                    .ignore(Format.toString("3DS master scale %", scale).toString())
                }

            case 0x2100:
                let ambient = try readColor(ref chunk.body, {})
                if ambient.x or ambient.y or ambient.z
                {
                    .ignore("3DS ambient light")
                }

            default:
                break
            }
        }
    }

    private mtd readMaterial(body: *ChunkReader) fail
    {
        var result: MaterialEntry
        var chunk:  Chunk
        while try body.next(ref chunk)
        {
            let data = ref chunk.body
            switch chunk.id
            {
            case 0xA000: result.name = try data.readText()
            case 0xA020: result.diffuse = try readColor(data, result.diffuse)
            case 0xA030: result.specular = try readColor(data, result.specular)
            case 0xA040: result.shininess = try readShare(data)
            case 0xA041: result.strength = try readShare(data)
            case 0xA050: result.transparency = try readShare(data)
            case 0xA080: result.glow = 1
            case 0xA081: result.isTwoSided = true
            case 0xA084: result.glow = try readShare(data)

            // The last of the shading modes: wire, flat, Gouraud, Phong, metal.
            case 0xA100:
                let shading = try data.readU16()
                result.isMetal = shading == 4
                result.isWire  = result.isWire or shading == 0
                result.isFlat  = shading == 1

            case 0xA082: result.isDecal = true
            case 0xA083: result.isAdditive = true
            case 0xA085: result.isWire = true
            case 0xA088: result.isFaceMapped = true
            case 0xA200: result.diffuseMap = try readMap(data)
            case 0xA204: result.specularMap = try readMap(data)
            case 0xA210: result.opacityMap = try readMap(data)
            case 0xA230: result.bumpMap = try readMap(data)
            case 0xA33D: result.glowMap = try readMap(data)
            case 0xA33A: result.secondMap = try readMap(data)
            case 0xA33C: result.shininessMap = try readMap(data)
            case 0xA220: result.reflection = try readMap(data)
            case 0xA310: .ignore("3DS automatic reflection map")

            // The masks of the maps, from the texture to the reflection.
            case 0xA33E, 0xA340, 0xA342, 0xA344, 0xA346, 0xA348, 0xA34A, 0xA34C: try .ignoreMap(data, "3DS map mask")
            default: break
            }
        }

        .materials.add(#move result)
    }

    // Lists a map the scene cannot hold, unless it names no image.
    private mtd ignoreMap(body: *ChunkReader, name: string) fail
    {
        let map = try readMap(body)
        if not map.name.isEmpty()
        {
            .ignore(name)
        }
    }

    private func readColor(body: *ChunkReader, fallback: Vector3)->Vector3 fail
    {
        // Linear colors, which some files add, are the same color again.
        var result = fallback
        var chunk: Chunk
        while try body.next(ref chunk)
        {
            switch chunk.id
            {
            case 0x0010, 0x0013:
                result = try chunk.body.readVector()

            case 0x0011, 0x0012:
                let r = try chunk.body.readU8()
                let g = try chunk.body.readU8()
                result = {cast(f32, r) / 255, cast(f32, g) / 255, cast(f32, try chunk.body.readU8()) / 255}

            default:
                break
            }
        }

        return {Math.max(result.x, 0), Math.max(result.y, 0), Math.max(result.z, 0)}
    }

    // Reads a percentage, as a share from 0 to 1.
    private func readShare(body: *ChunkReader)->f32 fail
    {
        var result: f32
        var chunk:  Chunk
        while try body.next(ref chunk)
        {
            switch chunk.id
            {
            case 0x0030: result = cast(f32, cast #bit(s16, try chunk.body.readU16())) / 100
            case 0x0031: result = try chunk.body.readF32()
            default:     break
            }
        }

        return Math.saturate(result)
    }

    private func readMap(body: *ChunkReader)->MapEntry fail
    {
        var result: #returntype
        var chunk:  Chunk
        while try body.next(ref chunk)
        {
            let data = ref chunk.body
            switch chunk.id
            {
            case 0x0030:
                result.amount = Math.saturate(cast(f32, cast #bit(s16, try data.readU16())) / 100)

            case 0x0031:
                result.amount = Math.saturate(try data.readF32())

            case 0xA300:
                result.name = try data.readText()

            case 0xA354:
                result.scale.x = try data.readF32()

            case 0xA356:
                result.scale.y = try data.readF32()

            case 0xA358:
                result.offset.x = try data.readF32()

            case 0xA35A:
                result.offset.y = try data.readF32()

            case 0xA35C:
                result.rotation = try data.readF32()

            case 0xA351:
                let flags = try data.readU16()
                result.mirrors = (flags & 0x02) != 0
                result.clamps  = (flags & 0x10) != 0
                result.isInverted = (flags & 0x08) != 0
                result.isTinted   = (flags & 0x280) != 0

            default:
                break
            }
        }

        return result
    }

    private mtd readObject(body: *ChunkReader) fail
    {
        let name     = try body.readText()
        var isHidden = false
        var mesh     = NoIndex
        var chunk: Chunk
        while try body.next(ref chunk)
        {
            switch chunk.id
            {
            case 0x4010:
                isHidden = true

            case 0x4013:
                .ignore(Format.toString("3DS matte object '%'", name).toString())

            case 0x4600:
                try .readLight(name, ref chunk.body)

            case 0x4700:
                try .readCamera(name, ref chunk.body)

            case 0x4100:
                mesh = cast(u32, .meshes.count)
                .meshes.add({name: name})
                try .readMesh(.meshes.backPtr(), ref chunk.body)

            default:
                break
            }
        }

        if mesh != NoIndex
        {
            .meshes[mesh].isHidden = isHidden
        }
    }

    private mtd readMesh(mesh: *MeshEntry, body: *ChunkReader) fail
    {
        var chunk: Chunk
        while try body.next(ref chunk)
        {
            let data = ref chunk.body
            switch chunk.id
            {
            case 0x4110:
                mesh.positions.clear()
                for _ in try data.readCount(12)
                {
                    mesh.positions.add(try data.readVector())
                }

            case 0x4140:
                mesh.texCoords.clear()
                for _ in try data.readCount(8)
                {
                    let u = try data.readF32()
                    mesh.texCoords.add({u, try data.readF32()})
                }

            case 0x4160:
                mesh.axes = Matrix4x4.createIdentity()
                for row in 4
                {
                    let axis = try data.readVector()
                    mesh.axes.m[row, 0] = axis.x
                    mesh.axes.m[row, 1] = axis.y
                    mesh.axes.m[row, 2] = axis.z
                }

                mesh.hasAxes = true

            case 0x4120:
                try readFaces(mesh, data)

            case 0x4181:
                .ignore(Format.toString("3DS procedural data of mesh '%'", mesh.name).toString())

            default:
                break
            }
        }

        for corner in mesh.corners where corner >= mesh.positions.count
        {
            fail invalidError("3DS mesh \"%\" refers to vertex % of %", mesh.name, corner, mesh.positions.count)
        }

        if mesh.texCoords.count != mesh.positions.count
        {
            if not mesh.texCoords.isEmpty()
            {
                .ignore(Format.toString("3DS texture coordinates of mesh '%' that differ from its vertices in count", mesh.name).toString())
            }

            mesh.texCoords.clear()
        }
    }

    private func readFaces(mesh: *MeshEntry, body: *ChunkReader) fail
    {
        mesh.corners.clear()
        mesh.groups.clear()
        mesh.masks.clear()
        let count = try body.readCount(8)
        for _ in count
        {
            for _ in 3
            {
                mesh.corners.add(try body.readU16())
            }

            // Which edges show.
            discard try body.readU16()
        }

        var chunk: Chunk
        while try body.next(ref chunk)
        {
            let data = ref chunk.body
            switch chunk.id
            {
            case 0x4130:
                var group: FaceGroup
                group.material = try data.readText()
                for _ in try data.readCount(2)
                {
                    let face = try data.readU16()
                    if face >= count
                    {
                        fail invalidError("3DS mesh \"%\" gives a material to face % of %", mesh.name, face, count)
                    }

                    group.faces.add(face)
                }

                mesh.groups.add(#move group)

            case 0x4150:
                if data.left() >= count * 4
                {
                    for _ in count
                    {
                        mesh.masks.add(try data.readU32())
                    }
                }

            default:
                break
            }
        }
    }

    private mtd readLight(name: String, body: *ChunkReader) fail
    {
        var result = LightEntry{name: name, position: try body.readVector()}
        var fades  = false
        var chunk: Chunk
        while try body.next(ref chunk)
        {
            let data = ref chunk.body
            switch chunk.id
            {
            case 0x0010:
                result.color = try data.readVector()

            case 0x0011:
                let r = try data.readU8()
                let g = try data.readU8()
                result.color = {cast(f32, r) / 255, cast(f32, g) / 255, cast(f32, try data.readU8()) / 255}

            case 0x4610:
                result.isSpot  = true
                result.target  = try data.readVector()
                result.hotspot = try data.readF32()
                result.falloff = try data.readF32()

                // What refines the cone follows it. A damaged record only ends the list.
                var option: Chunk
                while catch data.next(ref option) orelse false
                {
                    .noteLightOption(name, option.id)
                }

            case 0x4654:
                .noteLightOption(name, chunk.id)

            case 0x4620:
                result.isOff = data.left() == 0 or try data.readU8() != 0

            case 0x4625:
                fades = true

            case 0x465A:
                result.range = Math.max(try data.readF32(), 0)

            case 0x465B:
                result.intensity = Math.max(try data.readF32(), 0)

            default:
                break
            }
        }

        result.range = fades ? result.range : 0
        result.color = {Math.max(result.color.x, 0), Math.max(result.color.y, 0), Math.max(result.color.z, 0)}
        .lights.add(#move result)
    }

    private mtd noteLightOption(name: String, id: u16)
    {
        var option = ""
        switch id
        {
        case 0x4651: option = "rectangular cone"
        case 0x4652: option = "overshoot"
        case 0x4653: option = "projector image"
        case 0x4654: option = "excluded objects"
        default:     return
        }

        .ignore(Format.toString("3DS % of light '%'", option, name).toString())
    }

    private mtd readCamera(name: String, body: *ChunkReader) fail
    {
        var result = CameraEntry{name: name}
        result.position = try body.readVector()
        result.target   = try body.readVector()
        result.roll     = try body.readF32()
        result.lens     = try body.readF32()
        var chunk: Chunk
        while try body.next(ref chunk)
        {
            if chunk.id == 0x4720
            {
                result.near = try chunk.body.readF32()
                result.far  = try chunk.body.readF32()
            }
        }

        .cameras.add(#move result)
    }

    private mtd readKeyframer(body: *ChunkReader) fail
    {
        var keys:  u64
        var chunk: Chunk
        while try body.next(ref chunk)
        {
            switch chunk.id
            {
            case 0xB008:
                .start = cast #bit(s32, try chunk.body.readU32())
                .end   = cast #bit(s32, try chunk.body.readU32())

            case 0xB002:
                try .readNode(.Object, ref chunk.body, ref keys)

            case 0xB003:
                try .readNode(.Camera, ref chunk.body, ref keys)

            case 0xB004:
                try .readNode(.CameraTarget, ref chunk.body, ref keys)

            case 0xB005, 0xB007:
                try .readNode(.Light, ref chunk.body, ref keys)

            case 0xB006:
                try .readNode(.LightTarget, ref chunk.body, ref keys)

            default:
                break
            }
        }
    }

    private mtd readNode(kind: NodeKind, body: *ChunkReader, keys: *u64) fail
    {
        // Files without identifiers number their nodes in order.
        var result = NodeEntry{kind: kind, id: cast(u32, .nodes.count)}
        var chunk: Chunk
        while try body.next(ref chunk)
        {
            let data = ref chunk.body
            switch chunk.id
            {
            case 0xB030:
                result.id = try data.readU16()

            case 0xB010:
                result.name = try data.readText()
                discard try data.readU32()
                let parent = try data.readU16()
                result.parent = parent == NoParent ? NoIndex : parent

            case 0xB011:
                result.instance = try data.readText()

            case 0xB013:
                result.pivot = try data.readVector()

            case 0xB020:
                result.position = try readTrack(data, 3, keys)

            case 0xB021:
                result.rotation = try readTrack(data, 4, keys)

            case 0xB022:
                result.scale = try readTrack(data, 3, keys)

            case 0xB023:
                result.fov = try readTrack(data, 1, keys)

            case 0xB024:
                result.roll = try readTrack(data, 1, keys)

            case 0xB025:
                result.color = try readTrack(data, 3, keys)

            case 0xB026:
                .ignore("3DS morph animation")

            case 0xB027:
                result.hotspot = try readTrack(data, 1, keys)

            case 0xB028:
                result.falloff = try readTrack(data, 1, keys)

            case 0xB029:
                result.hide = try readTrack(data, 0, keys)

            default:
                break
            }
        }

        .nodes.add(#move result)
    }

    // Reads a track whose keys hold `width` numbers.
    private func readTrack(body: *ChunkReader, width: u32, total: *u64)->Track fail
    {
        var result: #returntype
        let flags = try body.readU16()
        discard try body.readU32()
        discard try body.readU32()
        let count = try body.readU32()
        result.repeats = (flags & 3) >= 2
        for _ in count
        {
            deref total += 1
            if deref total > maxKeys()
            {
                fail limitError("3DS file exceeds the limit of % keys", maxKeys())
            }

            var key: Key
            // Frames before zero are negative numbers.
            key.frame = cast #bit(s32, try body.readU32())
            let spline = try body.readU16()
            for field, bit in [ref key.tension, ref key.continuity, ref key.bias, ref key.easeTo, ref key.easeFrom] where spline & (1 << cast(u32, bit))
            {
                deref field = Math.clamp(try body.readF32(), -1, 1)
            }

            // A rotation has its angle first.
            for slot in width
            {
                key.value[width == 4 ? (slot + 3) % 4 : slot] = try body.readF32()
            }

            if not result.keys.isEmpty() and key.frame <= result.keys.back().frame
            {
                // Files repeat the last key: a rotation still turns from the one before.
                continue
            }

            result.keys.add(key)
        }

        return result
    }
}
