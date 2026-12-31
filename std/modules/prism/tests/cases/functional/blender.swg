#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Saved in Blender 4.3 and 5.3 from one concave face with a UV map. Two objects share the
// mesh, and the second is a translated child of the rotated first.
#test
{
    for name in ["concave-4.3.blend", "concave-5.3.blend"]
    {
        let path  = testFixturePath(name)
        let model = expect Scene.load(path)
        requireCounts(model, 2, 1, 0, 0, 6)
        Swag.require(model.roots.count == 1 and model.roots[0] == 0)
        Swag.require(model.nodes[0].name == "Outline" and model.nodes[1].name == "Outline instance")
        Swag.require(model.nodes[0].children.count == 1 and model.nodes[0].children[0] == 1)
        Swag.require(model.nodes[0].mesh == 0 and model.nodes[1].mesh == 0)
        Swag.require(model.meshes[0].name == "Concave outline")

        let part = ref model.meshes[0].primitives[0]
        Swag.require(part.positions.count == 5 and part.texCoords().count == 5)
        var area = 0_f32
        for triangle in part.triangleCount()
        {
            let a      = part.positions[part.indices[triangle * 3]]
            let b      = part.positions[part.indices[triangle * 3 + 1]]
            let c      = part.positions[part.indices[triangle * 3 + 2]]
            let normal = (b - a).cross(c - a)
            Swag.require(normal.z > 0)
            area += normal.z / 2
        }

        Swag.require(Math.abs(area - 4.5) < 1e-5)
        let uv = part.texCoords()
        for point, index in part.positions
        {
            Swag.require(Math.abs(uv[index].x - point.x / 3) < 1e-5)
            Swag.require(Math.abs(uv[index].y - (1 - point.y / 2)) < 1e-5)
        }

        let transforms = model.worldTransforms()
        Swag.require(transforms[0].transformPoint({}).isEqualEpsilon({1, 3, -2}, 1e-5))
        let child = transforms[0].transformPoint({5, 0, 0})
        Swag.require(transforms[1].transformPoint({}).isEqualEpsilon(child, 1e-5))

        let bytes      = expect File.readAllBytes(path)
        let raw        = expect Compress.Zstd.decompress(bytes.toSlice(), 1024 * 1024)
        let recognized = expect Scene.decode(raw.toSlice(), "")
        Swag.require(recognized.triangleCount() == 6)

        var gzip: Compress.Gzip
        let packed     = expect gzip.compress(raw.toSlice())
        let compressed = expect Scene.decode(packed.toSlice(), name)
        Swag.require(compressed.triangleCount() == 6)
        requireError(try Scene.decode(packed.toSlice(), ""), Errors.UnsupportedFormatError)

        requireError(try Scene.decode(raw.toSlice()[until raw.count - 1], ".blend"),
                     Errors.InvalidFormatError)
        requireError(try Scene.load(path, {maxVertices: 4}), Errors.OverflowError)
        requireError(try Scene.load(path, {maxIndices: 8}), Errors.OverflowError)
        requireError(try Scene.load(path, {maxNodes: 1}), Errors.OverflowError)
        requireError(try Scene.decode(raw.toSlice(), "asset.blend", options: {maxInputBytes: raw.count - 1}),
                     Errors.OverflowError)
    }
}

// Both CustomData and AttributeStorage carry the named render colors, with different
// representations for sRGB corner bytes and linear float colors shared by a vertex.
#test
{
    for name in ["attributes-4.3.blend", "attributes-5.3.blend"]
    {
        let path  = testFixturePath(name)
        let model = expect Scene.load(path)
        requireCounts(model, 3, 2, 0, 0, 5)

        let transforms = model.worldTransforms()
        var sawBent, sawPoint: bool
        for ref node, index in model.nodes where node.mesh != NoMesh
        {
            let part = ref model.meshes[node.mesh].primitives[0]
            Swag.require(part.texCoords().count == 0)
            if node.name == "Bent surface"
            {
                sawBent = true
                Swag.require(part.positions.count == 9)
                Swag.require(part.normals.count == 9 and part.colors.count == 9)
                Swag.require(transforms[index].transformPoint({}).isEqualEpsilon({1.25, 2.875, -2.75}, 1e-5))

                let shared = Vector3{0, 1, 1}.normalizedOrZero()
                Swag.require(part.normals[0].isEqualEpsilon(shared, 1e-5))
                Swag.require(part.normals[4].isEqualEpsilon(shared, 1e-5))
                for corner in 6 until 9
                {
                    Swag.require(part.normals[corner] == Vector3.UnitX)
                }

                let first  = Pixel.Color{r: 128, g: 64, b: 0, a: 128}.toLinear()
                let second = Pixel.Color{r: 64, g: 0, b: 128, a: 255}.toLinear()
                Swag.require(part.colors[0].isEqualEpsilon(first, 1e-5))
                Swag.require(part.colors[4].isEqualEpsilon(second, 1e-5))
            }
            else if node.name == "Point colors"
            {
                sawPoint = true
                Swag.require(part.positions.count == 4 and part.colors.count == 4)
                Swag.require(part.colors[0] == Vector4{0.25, 0.125, 0.5, 1})
                Swag.require(part.colors[3] == Vector4{0, 1, 0, 1})
                Swag.require(transforms[index].transformPoint({}).isEqualEpsilon({-5, 0, 0}, 1e-5))
            }
        }

        Swag.require(sawBent and sawPoint)
    }
}

// Compressed Blender files need an extension hint. The reader bounds the inflated stream
// with the same byte budget it applies to the stored input.
#test
{
    let bytes   = expect File.readAllBytes(testFixturePath("concave-4.3.blend"))
    let raw     = expect Compress.Zstd.decompress(bytes.toSlice(), 1024 * 1024)
    var gzip: Compress.Gzip
    let encoded = expect gzip.compress(raw.toSlice())
    let scene   = expect Scene.decode(encoded.toSlice(), "fixture.blend")
    Swag.require(scene.triangleCount() == 6)

    requireError(try Scene.decode(encoded.toSlice(), "unrelated.gz"), Errors.UnsupportedFormatError)
    requireError(try Scene.decode(encoded.toSlice(), "fixture.blend", options: {maxInputBytes: raw.count - 1}),
                 Errors.UnsupportedFormatError)
    requireError(try Scene.decode(bytes.toSlice(), "fixture.blend", options: {maxInputBytes: raw.count - 1}),
                 Errors.UnsupportedFormatError)
}

// A shared Blender mesh can have different bindings on different objects. Both panels keep
// their packed texture and normalized material factors, with a different second slot.
#test
{
    let model = expect Scene.load(testFixturePath("materials-5.3.blend"))
    // The image is tagged sRGB, so Blender reads the normal map decoded: it is a converted copy.
    requireCounts(model, 2, 2, 3, 2, 8)
    Swag.require(model.textures.count == 2 and model.textures[0].image == 0 and model.textures[1].image == 1)
    Swag.require(model.images[0].width == 2 and model.images[0].height == 1)
    for ref node in model.nodes
    {
        let mesh = ref model.meshes[node.mesh]
        Swag.require(mesh.primitives.count == 2)
        Swag.require(mesh.primitives[0].triangleCount() == 2 and mesh.primitives[1].triangleCount() == 2)
        let painted = ref mesh.primitives[0]
        Swag.require(painted.tangents.count == painted.positions.count)
        for tangent in painted.tangents
        {
            Swag.require(tangent.isEqualEpsilon({1, 0, 0, 1}, 1e-5))
        }

        Swag.require(mesh.primitives[1].tangents.isEmpty())
        let paint = ref model.materials[mesh.primitives[0].material]
        Swag.require(paint.name == "Packed paint")
        Swag.require(paint.metallic == 0.625 and paint.roughness == 0.375)
        Swag.require(Math.abs(paint.ior - 1.65) < 1e-5 and Math.abs(paint.transmission - 0.15) < 1e-5)
        Swag.require(Math.abs(paint.clearcoat.factor - 0.35) < 1e-5)
        Swag.require(Math.abs(paint.clearcoat.roughness - 0.2) < 1e-5)
        Swag.require(Math.abs(paint.normalScale - 0.7) < 1e-5)
        Swag.require(paint.texture(.BaseColor).texture == 0 and paint.texture(.Normal).texture == 1)
        Swag.require(paint.alphaMode == .Blend and not paint.doubleSided)
        let backing = ref model.materials[mesh.primitives[1].material]
        if node.name == "Panel"
        {
            Swag.require(backing.name == "Painted backing")
            Swag.require(backing.baseColor == Vector4{0.25, 0.5, 0.75, 1})
            Swag.require(backing.emissive.isEqualEpsilon({0.2, 0.4, 0.6}, 1e-5))
            Swag.require(backing.emissiveStrength == 2.5 and Math.abs(backing.metallic - 0.3) < 1e-5)
        }
        else
        {
            Swag.require(node.name == "Override panel" and backing.name == "Object override")
            Swag.require(backing.baseColor == Vector4{0.75, 0.25, 0.125, 1})
        }
    }
}

// Blender 3.4 puts the same polygon into MVert, MLoop, MPoly, and MLoopUV records.
#test
{
    let model = expect Scene.load(testFixturePath("concave-3.4.blend"))
    requireCounts(model, 1, 1, 1, 0, 3)
    Swag.require(model.meshes[0].name == "Legacy mesh" and model.nodes[0].name == "Legacy object")
    let part     = ref model.meshes[0].primitives[0]
    let material = ref model.materials[part.material]
    Swag.require(material.name == "Viewport green")
    Swag.require(material.baseColor == Vector4{0, 0.5, 0, 1} and
                 material.metallic == 0.25 and
                 material.roughness == 0.75)
    Swag.require(part.positions.count == 5 and part.texCoords().count == 5)
    Swag.require(part.normals.count == 5 and part.normals[0] == Vector3.UnitZ)
    for vertex, index in part.positions
    {
        let uv = part.texCoords()[index]
        Swag.require(uv.isEqualEpsilon({vertex.x / 3, 1 - vertex.y / 2}, 1e-5))
    }
}

// Blender stores linked texture file paths relative to its .blend using the // prefix.
#test
{
    let bytes     = expect File.readAllBytes(testFixturePath("external-5.3.blend"))
    let imagePath = testFixturePath("blender-checker.png")
    let directory = Path.directoryName(imagePath) orelse ""
    let model     = expect Scene.decode(bytes.toSlice(), "external.blend", directory)
    // The second image is the decoded normal map, which the file tags sRGB.
    requireCounts(model, 2, 2, 3, 2, 8)
    Swag.require(model.images[0].width == 2)

    let deferred = expect Scene.decode(bytes.toSlice(), "external.blend", directory, {deferImageFiles: true})
    Swag.require(deferred.textures.count == 2 and deferred.images[0].width == 0 and deferred.images[1].width == 2)
    Swag.require(deferred.imageFiles.count == 1 and deferred.imageFiles[0].size > 0)

    let limited = expect Scene.decode(bytes.toSlice(), "external.blend", directory, {maxImagePixels: 1})
    Swag.require(limited.meshes.count == 2 and limited.images.isEmpty())
}

// Cameras and lights survive on their own, including physical sizes in a scene with scaled units.
// Blender renders in its own units whatever the unit scale says, so lengths halved by this scene's
// scale come with a quarter of the flux. A spot has the intensity of a point light of its power.
#test
{
    let model = expect Scene.load(testFixturePath("views-5.3.blend"))
    requireCounts(model, 5, 0, 0, 0, 0)
    Swag.require(model.cameras.count == 2 and model.lights.count == 3)
    let transforms = model.worldTransforms()
    for ref node, index in model.nodes
    {
        if node.name == "Vertical lens"
        {
            let camera = ref model.cameras[node.camera]
            Swag.require(camera.kind == .Perspective)
            Swag.require(Math.abs(camera.verticalFov.radians - 2 * Math.atan(24_f32 / 70)) < 1e-5)
            Swag.require(camera.nearPlane == 0.125 and camera.farPlane == 50)
            Swag.require(Math.abs(camera.aspect - 8_f32 / 3) < 1e-5)
            Swag.require(Math.abs(camera.xShift - 0.15) < 1e-5 and Math.abs(camera.yShift + 0.2) < 1e-5)
            Swag.require(transforms[index].transformPoint({}).isEqualEpsilon({1.5, 3.5, -2.5}, 1e-5))
        }
        else if node.name == "Ortho lens"
        {
            let camera = ref model.cameras[node.camera]
            Swag.require(camera.kind == .Orthographic)
            Swag.require(camera.xMagnify == 2 and Math.abs(camera.yMagnify - 0.75) < 1e-5)
        }
        else if node.name == "Softbox"
        {
            let light = ref model.lights[node.light]
            Swag.require(light.kind == .Rect and light.width == 1.5 and light.height == 0.75)
            Swag.require(light.color == Vector3{0.25, 0.5, 0.75})
            Swag.require(Math.abs(light.power() - 60 * 683 * 0.25) < 0.01)
        }
        else if node.name == "Spot"
        {
            let light = ref model.lights[node.light]
            Swag.require(light.kind == .Spot and Math.abs(light.radius - 0.2) < 1e-5)
            Swag.require(light.range == 6.5)
            Swag.require(Math.abs(light.outerConeAngle.radians - Math.ConstF32.Pi / 6) < 1e-5)
            Swag.require(Math.abs(light.innerConeAngle.radians - Math.ConstF32.Pi / 8) < 1e-5)
            Swag.require(Math.abs(light.intensity - 18 * 683 * 0.25 / (4 * Math.ConstF32.Pi)) < 0.01)
        }
        else
        {
            Swag.require(node.name == "Sun")
            let light = ref model.lights[node.light]
            Swag.require(light.kind == .Directional and light.intensity == 2 * 683)
            Swag.require(Math.abs(light.angularDiameter.radians - Angle.fromDegrees(1.25).radians) < 1e-5)
        }
    }
}

// Relative shape keys are authored against their own reference key. Offsets and weights stay
// aligned when UV corners and object-specific material slots duplicate the same mesh vertices.
#test
{
    let model = expect Scene.load(testFixturePath("shapes-5.3.blend"))
    requireCounts(model, 3, 3, 3, 2, 9)
    var absolute: bool
    for note in model.ignoredExtensions
    {
        absolute = absolute or deref note == "Blender absolute shape keys"
    }

    Swag.require(absolute)
    for ref node in model.nodes
    {
        let mesh = ref model.meshes[node.mesh]
        if node.name == "Absolute"
        {
            Swag.require(mesh.targetCount() == 0 and node.weights.isEmpty())
            continue
        }

        Swag.require(mesh.primitives.count == 2 and mesh.targetCount() == 4)
        Swag.require(node.weights.count == 4 and mesh.weights.count == 4)
        Swag.require(node.weights[0] == 0.25 and node.weights[1] == -0.5 and node.weights[2] == 0 and node.weights[3] == 0.75)
        for weight, index in node.weights
        {
            Swag.require(mesh.weights[index] == weight)
        }
        for ref part in mesh.primitives
        {
            for vertex, index in part.positions
            {
                Swag.require(part.targets[0].positions[index] == Vector3{0, 0, 1 + vertex.x / 4})
                Swag.require(part.targets[1].positions[index] == Vector3{0, 0.5 + vertex.x / 8, -0.5})
                Swag.require(part.targets[2].positions[index] == Vector3{2, 0, 0})

                // The last key raises only the one vertex of its mask group.
                let masked = vertex.x == 0 and vertex.y == 0 ? Vector3{0, 0, 3} : Vector3{}
                Swag.require(part.targets[3].positions[index] == masked)
            }
        }
    }
}

// Saved by Blender 5.3 with two quads, each parenting the armature that deforms it, one linked
// before and one after its armature. The points are the ones Blender evaluates, turned to Y up.
#test
{
    let scene  = expect Scene.load(testFixturePath("armature-child-5.3.blend"))
    let worlds = scene.worldTransforms()
    requireCounts(scene, 6, 2, 0, 0, 4)
    Swag.require(scene.skins.count == 2)
    for name, sheet in ["Sheet first", "Sheet second"]
    {
        let node = nodeNamed(ref scene, name)
        let rig  = nodeNamed(ref scene, sheet == 0 ? "Rig first" : "Rig second")
        Swag.require(scene.nodes[node].children.count == 1 and scene.nodes[node].children[0] == rig)

        let depth                = -3 * cast(f32, sheet)
        let points: [4] Vector3 = [{2, 0, depth}, {3, 0, depth}, {2.43301, 1.61603, depth}, {1.56699, 1.11603, depth}]
        let skin                 = ref scene.skins[scene.nodes[node].skin]
        let part                 = ref scene.meshes[scene.nodes[node].mesh].primitives[0]
        Swag.require(part.positions.count == 4)
        for point in points
        {
            var found = false
            for position, vertex in part.positions
            {
                var moved: Vector3
                for ref set in part.influences
                {
                    let weights = set.weights[vertex]
                    let amounts = [weights.x, weights.y, weights.z, weights.w]
                    for amount, slot in amounts where amount > 0
                    {
                        let joint = set.joints[vertex * 4 + slot]
                        let pose  = skin.inverseBindMatrices[joint].multiplied(worlds[skin.joints[joint]])
                        moved     += pose.transformPoint(position) * amount
                    }
                }

                found = found or moved.isEqualEpsilon(point, 1e-4)
            }

            Swag.require(found)
        }
    }
}

// Parenting the mesh back to its armature closes a real cycle of transforms.
#test
{
    let bytes = expect File.readAllBytes(testFixturePath("armature-child-5.3.blend"))
    var raw   = expect Compress.Zstd.decompress(bytes.toSlice(), 4 * 1024 * 1024)
    var document = Blender.Document{reader: {bytes: raw.toSlice()}}
    expect document.read()

    var rig: u64
    var sheet: maybe *const Blender.Block
    for ref block in document.blocks where block.code == Blender.blockCode("OB")
    {
        let object = expect document.record(deref block, "Object")
        let name   = expect document.idName(object)
        if name == "Rig first"
        {
            rig = block.address
        }
        else if name == "Sheet first"
        {
            sheet = block
        }
    }

    Swag.require(rig != 0)
    let object = expect document.record(deref unwrap sheet, "Object")
    let parent = object.offset + (expect document.field(object, "parent")).offset
    Math.writeLittleEndian!{u64}(raw.toSlice(), parent, rig)
    requireError(try Scene.decode(raw.toSlice(), "cycle.blend"), Errors.InvalidFormatError)
}
