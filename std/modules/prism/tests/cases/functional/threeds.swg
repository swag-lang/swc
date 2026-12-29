#global private

using Core, Core.Math

// Writes the chunks of a file, inner ones first.
struct Writer
{
    bytes: Array!{u8}
}

impl Writer
{
    mtd put!{T}(value: T)->*Writer
    {
        let little = Math.nativeToLittleEndian(value)
        .bytes.add(Swag.makeSlice(cast(*const u8, ref little), #sizeof(T)))
        return me
    }

    mtd real(values: f32...)->*Writer
    {
        for value in values
        {
            discard .put(cast #bit(u32, value))
        }

        return me
    }

    mtd text(value: string)->*Writer
    {
        .bytes.add(value)
        .bytes.add(0)
        return me
    }

    mtd chunk(id: u16, body: Writer)->*Writer
    {
        discard .put(id)
        discard .put(cast(u32, body.bytes.count + 6))
        .bytes.add(body.bytes.toSlice())
        return me
    }
}

func colorOf(r, g, b: u8)->Writer
{
    var color, result: Writer
    color.bytes.add([r, g, b])
    discard result.chunk(0x0011, color)
    return result
}

func shareOf(percent: u16)->Writer
{
    var share, result: Writer
    discard share.put(percent)
    discard result.chunk(0x0030, share)
    return result
}

// The mesh `positions`, whose faces have the smoothing groups `masks`, one material each when it is not
// empty. `axes` are three vectors and an origin.
func meshOf(positions: [..] const Vector3, faces: [..] const u16, masks: [..] const u32, material: string = "", axes: [..] const f32 = [], texCoords: [..] const Vector2 = [])->Writer
{
    var points, corners, body: Writer
    discard points.put(cast(u16, positions.count))
    for position in positions
    {
        discard points.real(position.x, position.y, position.z)
    }

    discard body.chunk(0x4110, points)
    if texCoords.count
    {
        var coordinates: Writer
        discard coordinates.put(cast(u16, texCoords.count))
        for value in texCoords
        {
            discard coordinates.real(value.x, value.y)
        }

        discard body.chunk(0x4140, coordinates)
    }

    if axes.count
    {
        var frame: Writer
        for value in axes
        {
            discard frame.real(value)
        }

        discard body.chunk(0x4160, frame)
    }

    discard corners.put(cast(u16, faces.count / 3))
    for face in faces.count / 3
    {
        discard corners.put(faces[face * 3]).put(faces[face * 3 + 1]).put(faces[face * 3 + 2]).put(7_u16)
    }

    if material.count
    {
        var group: Writer
        discard group.text(material).put(cast(u16, faces.count / 3))
        for index in faces.count / 3
        {
            discard group.put(cast(u16, index))
        }

        discard corners.chunk(0x4130, group)
    }

    if masks.count
    {
        var groups: Writer
        for mask in masks
        {
            discard groups.put(mask)
        }

        discard corners.chunk(0x4150, groups)
    }

    discard body.chunk(0x4120, corners)
    var result: Writer
    discard result.chunk(0x4100, body)
    return result
}

func object(name: string, content: Writer)->Writer
{
    var body, result: Writer
    discard body.text(name)
    body.bytes.add(content.bytes.toSlice())
    discard result.chunk(0x4000, body)
    return result
}

// A key of a track: its frame, then its numbers.
struct KeyValue
{
    frame:  u32
    values: [..] const f32 = []
}

func track(id: u16, keys: [..] const KeyValue)->Writer
{
    var body, result: Writer
    discard body.put(0_u16).put(0_u32).put(0_u32).put(cast(u32, keys.count))
    for ref key in keys
    {
        discard body.put(key.frame).put(0_u16)
        for value in key.values
        {
            discard body.real(value)
        }
    }

    discard result.chunk(id, body)
    return result
}

// A node of the keyframer, with the chunks `content` after its header.
func nodeOf(kind, id: u16, name: string, parent: u16, content: Writer)->Writer
{
    var number, header, body, result: Writer
    discard number.put(id)
    discard header.text(name).put(0_u32).put(parent)
    discard body.chunk(0xB030, number).chunk(0xB010, header)
    body.bytes.add(content.bytes.toSlice())
    discard result.chunk(kind, body)
    return result
}

func join(parts: [..] const Writer)->Writer
{
    var result: #returntype
    for ref part in parts
    {
        result.bytes.add(part.bytes.toSlice())
    }

    return result
}

// The file with the chunks `editor` and `keyframer`.
func fileOf(editor: Writer, keyframer: Writer = {})->Array!{u8}
{
    var body, result: Writer
    discard body.chunk(0x3D3D, editor)
    if not keyframer.bytes.isEmpty()
    {
        discard body.chunk(0xB000, keyframer)
    }

    discard result.chunk(0x4D4D, body)
    return result.bytes
}

func load(bytes: Array!{u8}, options: ImportOptions = {}, directory: maybe string = null)->Scene fail
    => try Scene.decode(bytes.toSlice(), "scene.3ds", directory, options)

func requireFailure!{T}(bytes: Array!{u8}, reason: string, options: ImportOptions = {}, location = #callerlocation)
{
    var error: Swag.Error
    discard catch load(bytes, options) into error
    Swag.require(error.value() is T, reason, location)
    let message = Errors.message(error.value())
    Swag.require(Utf8.contains(message, reason), message, location)
}

func isNear(a, b: Vector3, tolerance: f32 = 1e-4)->bool => a.isEqualEpsilon(b, tolerance)

const Triangle: [3] Vector3 = [{0, 0, 0}, {1, 0, 0}, {0, 0, 1}]
const OneFace:  [3] u16     = [0, 1, 2]

// Meshes turn from Z up to Y up, faces of a smoothing group share their normals, the others are flat,
// and the V of the file points up.
#test
{
    // Two faces at a right angle along X.
    const Corner: [4] Vector3 = [{0, 0, 0}, {1, 0, 0}, {0, 1, 0}, {0, 0, 1}]
    const Faces:  [6] u16     = [0, 1, 2, 0, 3, 1]
    const Places: [4] Vector2 = [{0, 0}, {1, 0}, {0, 0.25}, {0, 1}]
    let smooth = expect load(fileOf(object("Corner", meshOf(Corner, Faces, [1, 3], texCoords: Places))))
    let sharp  = expect load(fileOf(object("Corner", meshOf(Corner, Faces, [1, 2]))))
    let flat   = expect load(fileOf(object("Corner", meshOf(Corner, Faces, []))))
    let part   = ref smooth.meshes[0].primitives[0]
    Swag.require(part.positions.count == 4 and
                 sharp.meshes[0].primitives[0].positions.count == 6 and
                 flat.meshes[0].primitives[0].positions.count == 6)
    for position, index in part.positions where position.x == 1
    {
        Swag.require(isNear(part.normals[index], Vector3{0, 1, 1}.normalized()))
    }

    Swag.require(part.texCoords()[2] == Vector2{0, 0.75})
    let world = smooth.worldTransforms()
    let node  = smooth.nodes[1]
    Swag.require(node.name == "Corner" and
                 node.mesh == 0 and
                 isNear(world[1].transformPoint({0, 0, 1}), {0, 1, 0}) and
                 isNear(world[1].transformPoint({0, 1, 0}), {0, 0, -1}))
}

// A face of half a millimetre keeps its area and its normals, flat or smoothed.
#test
{
    const Corner: [4] Vector3 = [{0, 0, 0}, {0.0005, 0, 0}, {0, 0.0005, 0}, {0, 0, 0.0005}]
    const Faces:  [6] u16     = [0, 1, 2, 0, 3, 1]
    let smooth = expect load(fileOf(object("Corner", meshOf(Corner, Faces, [1, 3]))))
    let flat   = expect load(fileOf(object("Corner", meshOf(Corner, Faces, []))))
    Swag.require(smooth.triangleCount() == 2 and flat.triangleCount() == 2)
    let part = ref smooth.meshes[0].primitives[0]
    Swag.require(part.positions.count == 4)
    for position, index in part.positions where position.x > 0
    {
        Swag.require(isNear(part.normals[index], Vector3{0, 1, 1}.normalized()))
    }

    for normal in flat.meshes[0].primitives[0].normals
    {
        Swag.require(Math.abs(normal.length() - 1) < 1e-4)
    }
}

// Colors, highlights, transparency and maps become those of a scene material.
#test
{
    var name, kind, tiling, scale, offset, body: Writer
    discard name.text("Glass")
    discard kind.put(3_u16)
    discard tiling.put(0x10_u16)
    discard scale.real(2)
    discard offset.real(0.25)
    discard body.chunk(0xA000, name).chunk(0xA020, colorOf(255, 0, 51)).chunk(0xA030, colorOf(255, 255, 255))
    discard body.chunk(0xA040, shareOf(50)).chunk(0xA041, shareOf(40)).chunk(0xA050, shareOf(25)).chunk(0xA081, {}).chunk(0xA100, kind)
    var plain: Writer
    discard plain.chunk(0xAFFF, body)
    let mesh  = object("Pane", meshOf(Triangle, OneFace, [], "Glass", texCoords: [{0, 0}, {1, 0}, {0, 1}]))
    let scene = expect load(fileOf(join([plain, mesh])))
    let glass = ref scene.materials[scene.meshes[0].primitives[0].material]
    Swag.require(glass.name == "Glass" and isNear({glass.baseColor.x, glass.baseColor.y, glass.baseColor.z}, {1, 0, 0.2}))
    Swag.require(glass.baseColor.w == 0.75 and
                 glass.alphaMode == .Blend and
                 glass.doubleSided and
                 glass.metallic == 0)
    Swag.require(Math.abs(Math.pow(glass.roughness, 4) - 2.0 / 34) < 1e-4 and Math.abs(glass.specular.color.x - 0.4) < 1e-5)

    // The map is found next to the file whatever its case, and covers the color.
    let folder = CookDirectory.create("prism-3ds-maps")
    let image  = Pixel.Image.create(1, 1, .RGB8, [10_u8, 20, 30])
    expect File.writeAllBytes(folder.file("wood.png"), expect image.encode(".png"))
    var map, file, shine, glow: Writer
    discard file.text("WOOD.PNG")
    map = shareOf(100)
    discard map.chunk(0xA300, file).chunk(0xA351, tiling).chunk(0xA354, scale).chunk(0xA35A, offset)
    discard body.chunk(0xA200, map).chunk(0xA220, map)
    var textured: Writer
    discard textured.chunk(0xAFFF, body)
    let mapped = expect load(fileOf(join([textured, mesh])), directory: folder.path)
    let base   = mapped.materials[0].texture(.BaseColor)
    Swag.require(base.isPresent() and mapped.materials[0].baseColor == Vector4{1, 1, 1, 0.75})
    Swag.require(mapped.samplerOf(base).wrapS == .ClampToEdge and
                 base.transform.scale == Vector2{2, 1} and
                 base.transform.offset == Vector2{0, -0.25})
    Swag.require(mapped.images[mapped.imageOf(base)].pixelColor(0, 0) == Pixel.Color.fromArgb(255, 10, 20, 30))
    let mirror = mapped.materials[0].texture(.Reflection)
    Swag.require(mirror.isPresent() and mapped.imageOf(mirror) == mapped.imageOf(base))
    Swag.require(mirror.transform == base.transform and mapped.materials[0].reflectionSphereMap)
    Swag.require(mapped.materials[0].reflectionStrength == 1 and mapped.ignoredExtensions.isEmpty())
}

// Returns a map chunk that shows `percent` of the image `name`, repeated `scale` times.
func mapChunk(id: u16, name: string, percent: u16, scale: f32 = 1)->Writer
{
    var file, repeat, result: Writer
    discard file.text(name)
    discard repeat.real(scale)
    var map = shareOf(percent)
    discard map.chunk(0xA300, file).chunk(0xA354, repeat)
    discard result.chunk(id, map)
    return result
}

// Loads the material of a white, dull surface that has `maps`.
func loadMaps(maps: Writer, directory: string)->Scene fail
{
    var name, body, material: Writer
    discard name.text("Maps")
    discard body.chunk(0xA000, name).chunk(0xA020, colorOf(255, 255, 255))
    body.bytes.add(maps.bytes.toSlice())
    discard material.chunk(0xAFFF, body)
    return try load(fileOf(join([material, object("Pane", meshOf(Triangle, OneFace, [], "Maps", texCoords: [{0, 0}, {1, 0}, {0, 1}]))])), directory: directory)
}

func texelOf(scene: *const Scene, slot: TextureSlot, x: s32 = 0)->Pixel.Color
    => scene.images[scene.imageOf(scene.materials[0].texture(slot))].pixelColor(x, 0)

// A second texture covers the first one, which covers the color, each by its share.
#test
{
    const Texels: [8] u8 = [31, 41, 51, 255, 31, 41, 51, 0]
    let folder = CookDirectory.create("prism-3ds-layers")
    let first  = Pixel.Image.create(1, 1, .RGB8, [11_u8, 21, 31])
    let second = Pixel.Image.create(2, 1, .RGBA8, Texels)
    expect File.writeAllBytes(folder.file("first.png"), expect first.encode(".png"))
    expect File.writeAllBytes(folder.file("second.png"), expect second.encode(".png"))

    let half = expect loadMaps(mapChunk(0xA200, "first.png", 50), folder.path)
    Swag.require(texelOf(half, .BaseColor) == Pixel.Color.fromArgb(255, 133, 138, 143))

    let both = expect loadMaps(join([mapChunk(0xA200, "first.png", 100), mapChunk(0xA33A, "second.png", 50)]), folder.path)
    Swag.require(both.images.count == 1 and both.ignoredExtensions.isEmpty())
    Swag.require(texelOf(both, .BaseColor) == Pixel.Color.fromArgb(255, 21, 31, 41))
    Swag.require(texelOf(both, .BaseColor, 1) == Pixel.Color.fromArgb(255, 11, 21, 31))

    // The second texture alone covers the color, and a missing one changes nothing.
    let alone = expect loadMaps(mapChunk(0xA33A, "second.png", 100, 3), folder.path)
    Swag.require(texelOf(alone, .BaseColor) == Pixel.Color.fromArgb(255, 31, 41, 51) and
                 texelOf(alone, .BaseColor, 1) == Pixel.Color.fromArgb(255, 255, 255, 255))
    Swag.require(alone.materials[0].texture(.BaseColor).transform.scale.x == 3)
    let missing = expect loadMaps(join([mapChunk(0xA200, "first.png", 100), mapChunk(0xA33A, "none.png", 50)]), folder.path)
    Swag.require(texelOf(missing, .BaseColor) == Pixel.Color.fromArgb(255, 11, 21, 31))

    // One image cannot hold two textures repeated apart.
    let apart = expect loadMaps(join([mapChunk(0xA200, "first.png", 100), mapChunk(0xA33A, "second.png", 50, 2), mapChunk(0xA33E, "first.png", 100)]), folder.path)
    Swag.require(texelOf(apart, .BaseColor) == Pixel.Color.fromArgb(255, 11, 21, 31))
    Swag.require(apart.ignoredExtensions.count == 2)
}

// A shininess map gives the roughness of highlights whose exponent is `2^(10 * shininess)`.
#test
{
    let folder = CookDirectory.create("prism-3ds-shine")
    let image  = Pixel.Image.create(2, 1, .Gray8, [255_u8, 0])
    expect File.writeAllBytes(folder.file("shine.png"), expect image.encode(".png"))
    let full = expect loadMaps(mapChunk(0xA33C, "shine.png", 100), folder.path)
    Swag.require(full.materials[0].roughness == 1 and full.materials[0].metallic == 0)
    Swag.require(texelOf(full, .MetallicRoughness).g == 54 and texelOf(full, .MetallicRoughness, 1).g == 230)

    // Half of the map, and half of the dull surface.
    let half = expect loadMaps(mapChunk(0xA33C, "shine.png", 50), folder.path)
    Swag.require(texelOf(half, .MetallicRoughness).g == 126 and texelOf(half, .MetallicRoughness, 1).g == 230)
}

// A node of the keyframer places its object from the pivot, under the node that carries it, and
// leaves it where it was saved.
#test
{
    // The object was saved turned by 90 degrees around Z, at (5, 0, 0), then under a parent at (3, 0, 0).
    const Axes:  [12] f32    = [0, 1, 0, -1, 0, 0, 0, 0, 1, 5, 0, 0]
    const Saved: [3] Vector3 = [{5, 1, 0}, {5, 2, 0}, {5, 1, 1}]
    let half = Math.ConstF32.Pi / 2
    var pivot: Writer
    discard pivot.real(1, 0, 0)
    var place: Writer
    discard place.chunk(0xB013, pivot)
    place = join([place, track(0xB020, [KeyValue{0, [2, 1, 0]}]), track(0xB021, [KeyValue{0, [-half, 0, 0, 1]}]), track(0xB022, [KeyValue{0, [1, 1, 1]}])])
    let nodes = join([nodeOf(0xB002, 7, "Child", 3, place), nodeOf(0xB002, 3, "$$$DUMMY", 0xFFFF, track(0xB020, [KeyValue{0, [3, 0, 0]}]))])
    let scene = expect load(fileOf(object("Child", meshOf(Saved, OneFace, [], axes: Axes)), nodes))
    let world = scene.worldTransforms()
    for ref node, index in scene.nodes where node.mesh != NoMesh
    {
        // Back from Y up to Z up.
        let positions = scene.meshes[node.mesh].primitives[0].positions
        for saved, vertex in Saved
        {
            let shown = world[index].transformPoint(positions[vertex])
            Swag.require(isNear({shown.x, -shown.z, shown.y}, saved), Format.toString("% %", vertex, shown))
        }

        Swag.require(positions[0] == Vector3{})
    }

    Swag.require(scene.nodes.count == 3 and
                 scene.nodes[1].name == "$$$DUMMY" and
                 scene.nodes[1].children.count == 1)
}

// Returns the values of the channel of `path` at `time`.
func valueAt(scene: *const Scene, path: AnimationPath, time: f32)->Array!{f32}
{
    var result: #returntype
    for channel in scene.animations[0].channels where channel.path == path
    {
        let sampler = ref scene.animations[0].samplers[channel.sampler]
        for key, index in sampler.times where Math.abs(key - time) < 1e-4
        {
            let width = cast(u64, sampler.components)
            result.add(sampler.values[index * width until (index + 1) * width])
            return result
        }
    }

    return result
}

// Keyframes turn from one key to the next, over more than one turn, and splines go through their keys.
#test
{
    let turn  = Math.ConstF32.Pi * 2
    let moves = join([track(0xB020, [KeyValue{0, [0, 0, 0]}, KeyValue{30, [10, 0, 0]}, KeyValue{60, [10, 10, 0]}]),
                      track(0xB021, [KeyValue{0, [0, 0, 0, 1]}, KeyValue{60, [-turn, 0, 0, 1]}]), track(0xB022, [KeyValue{0, [1, 1, 1]}, KeyValue{60, [3, 1, 1]}]), track(0xB029, [KeyValue{15, []}, KeyValue{30, []}])])
    var span, segment: Writer
    discard span.put(0_u32).put(60_u32)
    discard segment.chunk(0xB008, span)
    let scene = expect load(fileOf(object("Part", meshOf(Triangle, OneFace, [])), join([segment, nodeOf(0xB002, 0, "Part", 0xFFFF, moves)])))
    let clip  = ref scene.animations[0]
    Swag.require(clip.channels.count == 4 and Math.abs(clip.duration() - 2) < 1e-5)
    Swag.require(isNear({valueAt(scene, .Translation, 1)[0], valueAt(scene, .Translation, 1)[1], 0}, {10, 0, 0}))

    // An even spline leaves its middle key along the chord of its neighbors.
    let before = valueAt(scene, .Translation, 29.0 / 30)
    let after  = valueAt(scene, .Translation, 31.0 / 30)
    Swag.require(after[0] > 10 and
                 before[1] < 0 and
                 Math.abs((after[0] - before[0]) - (after[1] - before[1])) < 0.02)
    let half = valueAt(scene, .Rotation, 1)
    Swag.require(Math.abs(Math.abs(half[2]) - 1) < 1e-4)
    let quarter = valueAt(scene, .Rotation, 0.5)
    Swag.require(isNear(Quaternion{quarter[0], quarter[1], quarter[2], quarter[3]}.rotate(Vector3.UnitX), {0, 1, 0}))
    Swag.require(Math.abs(valueAt(scene, .Scale, 1)[0] - 2) < 1e-4)
    Swag.require(valueAt(scene, .Visibility, 0)[0] == 1 and
                 valueAt(scene, .Visibility, 0.5)[0] == 0 and
                 valueAt(scene, .Visibility, 1)[0] == 1)
}

// A clip starts on the pose of the first frame of its segment, whatever keys come before, and a
// frame before zero is a negative number.
#test
{
    var span, segment: Writer
    discard span.put(100_u32).put(200_u32)
    discard segment.chunk(0xB008, span)
    let moves = join([track(0xB020, [KeyValue{0, [0, 0, 0]}, KeyValue{200, [20, 0, 0]}]), track(0xB029, [KeyValue{50, []}, KeyValue{150, []}])])
    let mesh  = object("Part", meshOf(Triangle, OneFace, []))
    let scene = expect load(fileOf(mesh, join([segment, nodeOf(0xB002, 0, "Part", 0xFFFF, moves)])))
    let start = valueAt(scene, .Translation, 0)
    Swag.require(Math.abs(scene.animations[0].duration() - 100.0 / 30) < 1e-4)
    Swag.require(Math.abs(start[0] - 10) < 1e-3 and Math.abs(valueAt(scene, .Translation, 100.0 / 30)[0] - 20) < 1e-3)
    Swag.require(valueAt(scene, .Visibility, 0)[0] == 0 and valueAt(scene, .Visibility, 50.0 / 30)[0] == 1)
    Swag.require(Math.abs(scene.nodes[1].translation.x - start[0]) < 1e-5 and not scene.nodes[1].visible)

    // Frame -30, which a node takes at no time of the clip, does not hide the keys after it.
    let early = track(0xB020, [KeyValue{0xFFFFFFE2, [0, 0, 0]}, KeyValue{0, [5, 0, 0]}, KeyValue{30, [10, 0, 0]}])
    let kept  = expect load(fileOf(mesh, nodeOf(0xB002, 0, "Part", 0xFFFF, early)))
    Swag.require(Math.abs(valueAt(kept, .Translation, 0)[0] - 5) < 1e-4 and Math.abs(valueAt(kept, .Translation, 1)[0] - 10) < 1e-4)
}

// Cameras and spots look at their target, still or moving.
#test
{
    var camera, range, lamp, spot: Writer
    discard camera.real(0, -10, 0, 0, 0, 0, 0, 48).chunk(0x4720, {})
    discard range.real(1, 100)
    camera = {}
    discard camera.real(0, -10, 0, 0, 0, 0, 0, 48).chunk(0x4720, range)
    discard spot.real(0, 0, 0, 40, 60)
    discard lamp.real(0, 0, 10)
    lamp.bytes.add(colorOf(255, 128, 0).bytes.toSlice())
    discard lamp.chunk(0x4610, spot)
    var eye, bulb: Writer
    discard eye.chunk(0x4700, camera)
    discard bulb.chunk(0x4600, lamp)
    let objects = join([object("Eye", eye), object("Lamp", bulb)])
    let still   = expect load(fileOf(objects))
    let world   = still.worldTransforms()
    for ref node, index in still.nodes where node.camera != NoCamera or node.light != NoLight
    {
        Swag.require(isNear(world[index].transformPoint({0, 0, -10}), {}))
    }

    Swag.require(Math.abs(Math.tan(still.cameras[0].verticalFov.radians / 2) - Math.tan(Math.toRadians(25_f32)) * 0.75) < 1e-4 and still.cameras[0].nearPlane == 1)
    Swag.require(still.lights[0].kind == .Spot and
                 Math.abs(Math.toDegrees(still.lights[0].outerConeAngle.radians) - 30) < 1e-3 and
                 Math.abs(Math.toDegrees(still.lights[0].innerConeAngle.radians) - 20) < 1e-3)

    let keys = join([nodeOf(0xB003, 0, "Eye", 0xFFFF, track(0xB020, [KeyValue{0, [0, -10, 0]}])),
                     nodeOf(0xB004, 1, "Eye", 0xFFFF, track(0xB020, [KeyValue{0, [0, 0, 0]}, KeyValue{30, [10, -10, 0]}]))])
    let moving = expect load(fileOf(objects, keys))
    let last   = valueAt(moving, .Rotation, 1)
    Swag.require(isNear(Quaternion{last[0], last[1], last[2], last[3]}.rotate(-Vector3.UnitZ), {1, 0, 0}))
}

// A damaged file is refused, and never gives a scene with an index out of range.
#test
{
    let mesh = object("Part", meshOf(Triangle, OneFace, [1], "Paint"))
    let good = fileOf(mesh, nodeOf(0xB002, 0, "Part", 0xFFFF, track(0xB020, [KeyValue{0, [0, 0, 0]}, KeyValue{30, [10, 0, 0]}])))
    requireFailure!{Errors.InvalidFormatError}({}, "main chunk")
    requireFailure!{Errors.InvalidFormatError}(fileOf({}), "no object")
    requireFailure!{Errors.InvalidFormatError}(fileOf(object("Part", meshOf(Triangle, [0, 1, 3], []))), "vertex 3 of 3")
    requireFailure!{Errors.OverflowError}(good, "output vertices", {maxVertices: 2})
    requireFailure!{Errors.OverflowError}(good, "indices", {maxIndices: 2})
    requireFailure!{Errors.OverflowError}(good, "nodes", {maxNodes: 1})
    let loop = join([nodeOf(0xB002, 0, "Part", 1, {}), nodeOf(0xB002, 1, "Part", 0, {})])
    requireFailure!{Errors.InvalidFormatError}(fileOf(mesh, loop), "cycle")
    let far = nodeOf(0xB002, 0, "Part", 0xFFFF, track(0xB020, [KeyValue{0, [0, 0, 0]}, KeyValue{0x7FFFFFFF, [10, 0, 0]}]))
    Swag.require((expect load(fileOf(mesh, far))).animations[0].samplers[0].times.count < 5000)

    for index in good.count
    {
        for value in [0_u8, 1, 0x7F, 0xFF]
        {
            var damaged = good
            damaged[index] = value
            let scene = catch load(damaged) { continue }
            for ref shown in scene.meshes
            {
                for ref part in shown.primitives
                {
                    for vertex in part.indices
                    {
                        Swag.require(vertex < part.positions.count)
                    }
                }
            }
        }

        var cut = good
        cut.resize(index)
        discard catch load(cut) orelse {}
    }
}

// What a file asks for and the scene cannot show is listed, with the object or material it is on.
#test
{
    let folder = CookDirectory.create("prism-3ds-omissions")
    var name, shading, flags, mapName, map, material, empty: Writer
    discard name.text("Glass")
    discard shading.put(0_u16)
    discard mapName.text("absent.png")
    discard flags.put(0x208_u16)
    discard map.chunk(0xA300, mapName).chunk(0xA351, flags)
    discard material.chunk(0xA000, name).chunk(0xA100, shading).chunk(0xA083, empty).chunk(0xA200, map)

    var scale, ambient, matte, spot, rectangle, light: Writer
    discard scale.real(2.5)
    discard ambient.chunk(0x0011, Writer{bytes: [10_u8, 10, 10]})
    discard rectangle.chunk(0x4651, empty)
    discard spot.real(0, 0, 0, 30, 40)
    spot.bytes.add(rectangle.bytes.toSlice())
    discard light.real(0, 0, 5).chunk(0x4610, spot).chunk(0x4654, empty)

    let corners: [..] const Vector3 = [{0, 0, 0}, {1, 0, 0}, {0, 1, 0}]
    var glass = meshOf(corners, [0, 1, 2], [], "Glass")
    discard glass.chunk(0x4013, empty)

    var editor: Writer
    discard editor.chunk(0x0100, scale).chunk(0x2100, ambient).chunk(0x2201, empty).chunk(0x1101, empty)
    discard editor.chunk(0xAFFF, material)
    editor.bytes.add(object("Pane", glass).bytes.toSlice())
    editor.bytes.add(object("Stray", meshOf(corners, [0, 1, 2], [], "Missing", texCoords: [{0, 0}])).bytes.toSlice())
    editor.bytes.add(object("Dot", meshOf(corners, [0, 0, 0], [])).bytes.toSlice())
    var lamp: Writer
    discard lamp.chunk(0x4600, light)
    editor.bytes.add(object("Lamp", lamp).bytes.toSlice())

    let bytes = fileOf(editor)
    let scene = expect Scene.decode(bytes.toSlice(), "omissions.3ds", folder.path)
    for feature in ["3DS master scale 2.5",
                    "3DS ambient light",
                    "3DS fog",
                    "3DS background image",
                    "3DS additive transparency of material 'Glass'",
                    "3DS wireframe of material 'Glass'",
                    "3DS negative of texture 'absent.png'",
                    "3DS tint of texture 'absent.png'",
                    "3DS texture 'absent.png' that cannot be read",
                    "3DS matte object 'Pane'",
                    "3DS material 'Missing' that the file does not define",
                    "3DS texture coordinates of mesh 'Stray' that differ from its vertices in count",
                    "3DS mesh 'Dot' without a face that has an area",
                    "3DS rectangular cone of light 'Lamp'",
                    "3DS excluded objects of light 'Lamp'"]
    {
        Swag.require(scene.ignoredExtensions.contains(String.from(feature)), feature)
    }

    let unlocated = expect Scene.decode(bytes.toSlice(), "omissions.3ds")
    Swag.require(unlocated.ignoredExtensions.contains(String.from("3DS texture 'absent.png' that needs a model directory")))
}

// A textured mesh without coordinates, and an object hidden behind the name of another, are listed.
#test
{
    let folder = CookDirectory.create("prism-3ds-omitted-objects")
    let image  = Pixel.Image.create(1, 1, .RGB8, [10_u8, 20, 30])
    let png    = expect image.encodeToBytes(".png")
    expect File.writeAllBytes(folder.file("skin.png"), png.toSlice())

    var name, mapName, map, material: Writer
    discard name.text("Skin")
    discard mapName.text("skin.png")
    discard map.chunk(0xA300, mapName)
    discard material.chunk(0xA000, name).chunk(0xA200, map)

    let corners: [..] const Vector3 = [{0, 0, 0}, {1, 0, 0}, {0, 1, 0}]
    var editor: Writer
    discard editor.chunk(0xAFFF, material)
    editor.bytes.add(object("Body", meshOf(corners, [0, 1, 2], [], "Skin")).bytes.toSlice())
    editor.bytes.add(object("Body", meshOf(corners, [0, 1, 2], [])).bytes.toSlice())

    let keyframer = nodeOf(0xB002, 0, "Body", 0xFFFF, {})
    let bytes     = fileOf(editor, keyframer)
    let scene     = expect Scene.decode(bytes.toSlice(), "body.3ds", folder.path)
    Swag.require(scene.ignoredExtensions.contains(String.from("3DS textures of mesh 'Body', which has no texture coordinates")))
    Swag.require(scene.ignoredExtensions.contains(String.from("3DS object 'Body' that shares its name with another")))
}
