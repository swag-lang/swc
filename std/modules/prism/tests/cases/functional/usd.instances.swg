#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// A point instancer repeats the meshes of its prototypes where its arrays say, hidden ones
// excepted, and a prototype alone draws nothing.
#test
{
    let scene  = expect sceneOfUsda("""
        def PointInstancer "Forest"
        {
           rel prototypes = [</Forest/Kinds/Tree>, </Forest/Kinds/Rock>]
           int[] protoIndices = [0, 1, 0, 0]
           point3f[] positions = [(0, 0, 0), (1, 0, 0), (2, 0, 0), (3, 0, 0)]
           quath[] orientations = [(1, 0, 0, 0), (1, 0, 0, 0), (0.7071, 0, 0, 0.7071), (1, 0, 0, 0)]
           float3[] scales = [(1, 1, 1), (2, 2, 2), (3, 3, 3), (1, 1, 1)]
           int64[] ids = [10, 11, 12, 13]
           int64[] invisibleIds = [13]

           def Scope "Kinds"
           {
               def Xform "Tree"
               {
                   def Cube "Trunk" {}
                   def Sphere "Leaves"
                   {
                       double3 xformOp:translate = (0, 0, 5)
                       uniform token[] xformOpOrder = ["xformOp:translate"]
                   }
               }
               def Cube "Rock" {}
           }
        }
        """)
    let forest = ref scene.nodes[nodeNamed(ref scene, "Forest")]
    Swag.require(scene.meshes.count == 3 and scene.nodes.count == 4 and forest.children.count == 3)

    let leaves = ref scene.nodes[nodeNamed(ref scene, "Leaves")]
    Swag.require(leaves.instances.count == 2 and leaves.visible)
    Swag.require(isNear(leaves.instances[0].position, {0, 0, 5}) and isNear(leaves.instances[1].position, {2, 0, 15}))
    Swag.require(isNear(leaves.instances[1].transformPoint({1, 0, 0}), {2, 3, 15}, 1e-3))
    let rock = ref scene.nodes[nodeNamed(ref scene, "Rock")]
    Swag.require(rock.instances.count == 1 and rock.instances[0].scale == Vector3{2, 2, 2})
}

// One mesh stays on the node of the instancer. A prototype whose own scale the turn of an instance
// shears gets a node with a matrix.
#test
{
    func instancer(scale: string)->Scene
    {
        return expect sceneOfUsda(Format.toString("""
            def PointInstancer "Set"
            {
                rel prototypes = </Set/Box>
                int[] protoIndices = [0, 0]
                point3f[] positions = [(0, 0, 0), (1, 0, 0)]
                quatf[] orientationsf = [(1, 0, 0, 0), (1, 0, 0, 0)]
                float3[] scales = [(1, 1, 1), (4, 1, 1)]
                def Cube "Box"
                {
                    float xformOp:rotateZ = 45
                    float3 xformOp:scale = %
                    uniform token[] xformOpOrder = ["xformOp:rotateZ", "xformOp:scale"]
                }
            }
            """, scale))
    }

    let scene = instancer("(1, 1, 1)")
    Swag.require(scene.nodes.count == 3 and scene.nodes[2].hasMatrix and scene.nodes[1].instances.count == 1)

    let nested = expect sceneOfUsda("""
        def PointInstancer "Outer"
        {
            rel prototypes = </Outer/Inner>
            int[] protoIndices = [0, 0]
            point3f[] positions = [(0, 0, 0), (10, 0, 0)]
            def PointInstancer "Inner"
            {
                rel prototypes = </Outer/Inner/Box>
                int[] protoIndices = [0, 0, 0]
                point3f[] positions = [(0, 0, 0), (0, 1, 0), (0, 2, 0)]
                def Cube "Box" {}
            }
        }
        """)
    Swag.require(nested.nodes.count == 1 and nested.nodes[0].mesh == 0 and nested.nodes[0].instances.count == 6)
    var reached = 0_u32
    for instance in nested.nodes[0].instances where isNear(instance.position, {10, 2, 0})
    {
        reached += 1
    }

    Swag.require(reached == 1)
}

// Instances beyond the prototypes, arrays that do not match, too many instances and an instancer
// that repeats itself are refused.
#test
{
    func failureOf(prototype, indices: string, options: ImportOptions = {})->String
    {
        return failureOfUsda(Format.toString("""
            def PointInstancer "Set"
            {
                rel prototypes = %
                int[] protoIndices = [%]
                point3f[] positions = [(0, 0, 0), (1, 0, 0)]
                def Cube "Box" {}
            }
            """, prototype, indices), options)
    }

    Swag.require(failureOf("</Set/Box>", "0, 0").count == 0)
    Swag.require(failureOf("</Set/Missing>", "0, 0").count == 0)
    Swag.require(failureOf("</Set/Box>", "0, 1").startsWith("USD instancer /Set has an instance 1 of prototype 1 beyond its 1 prototypes"))
    Swag.require(failureOf("</Set/Box>", "0, 0, 0").startsWith("USD instancer /Set does not have one position for each of its 3 instances"))
    Swag.require(failureOf("</Set/Box>", "0, 0", {maxInstances: 1}).startsWith("USD scene exceeds the limit of 1 instances at /Set"))
    Swag.require(failureOf("</Set>", "0, 0").startsWith("USD prim /Set nests or repeats too many instances"))
}

// Instances of a composed stage share the meshes of their prototype, unless what surrounds them
// changes the mesh, and the keyframes of its animation.
#test
{
    var layer     = expect Usd.readText("""
        #usda 1.0
        ( metersPerUnit = 1 )
        def Xform "A"
        {
        def Xform "Arm"
        {
            float xformOp:rotateZ.timeSamples = { 0: 0, 24: 45 }
            uniform token[] xformOpOrder = ["xformOp:rotateZ"]
            def Cube "Box" {}
        }
        }
        def Xform "B" {}
        def Xform "Reds"
        {
        color3f[] primvars:displayColor = [(1, 0, 0)]
        def Xform "C" {}
        }
        """, "test.usda")
    let prototype = layer.findPrim("/A")
    layer.prims[layer.findPrim("/B")].prototype      = prototype
    layer.prims[layer.findPrim("/Reds/C")].prototype = prototype
    var source: EmptyAssetSource
    let scene = expect Usd.buildScene(layer, ref source, {})
    Swag.require(scene.meshes.count == 2 and scene.nodes.count == 10 and scene.roots.count == 3)
    let a = scene.nodes[scene.nodes[scene.roots[0]].children[0]].children[0]
    let b = scene.nodes[scene.nodes[scene.roots[1]].children[0]].children[0]
    Swag.require(a != b and scene.nodes[a].mesh == 0 and scene.nodes[b].mesh == 0)
    Swag.require(scene.animations[0].channels.count == 3 and scene.animations[0].samplers.count == 1)

    // An instance of itself ends with the limits, not with the stack.
    layer.prims[layer.findPrim("/A/Arm/Box")].prototype = prototype
    discard catch Usd.buildScene(layer, ref source, {}) as e
    {
        Swag.require(Utf8.startsWith(Errors.message(e), "USD "))
        return
    }

    Swag.panic("an endless instance was accepted", #curlocation)
}

// Instances that move are nodes of their own, each with the meshes of its prototype under it.
#test
{
    let scene = expect sceneOfUsda("""
        def PointInstancer "Set"
        {
            rel prototypes = </Set/Box>
            int[] protoIndices = [0, 0, 0]
            int64[] ids = [1, 2, 3]
            int64[] invisibleIds = [1]
            point3f[] positions.timeSamples = { 0: [(9, 9, 9), (1, 0, 0), (2, 0, 0)], 24: [(8, 8, 8), (1, 0, 6), (2, 0, 0)] }
            quath[] orientations.timeSamples = { 0: [(1, 0, 0, 0), (1, 0, 0, 0), (1, 0, 0, 0)], 48: [(1, 0, 0, 0), (1, 0, 0, 0), (0, 0, 0, 1)] }
            float3[] scales = [(1, 1, 1), (2, 2, 2), (3, 3, 3)]
            def Cube "Box"
            {
                double3 xformOp:translate = (0, 0, 5)
                uniform token[] xformOpOrder = ["xformOp:translate"]
            }
        }
        """)
    Swag.require(scene.ignoredExtensions.isEmpty() and scene.meshes.count == 1)
    let set = ref scene.nodes[nodeNamed(ref scene, "Set")]
    Swag.require(set.children.count == 2 and set.instances.isEmpty())

    let first  = ref scene.nodes[set.children[0]]
    let second = ref scene.nodes[set.children[1]]
    Swag.require(isNear(first.translation, {1, 0, 0}) and
                 isNear(first.scale, {2, 2, 2}) and
                 isNear(second.scale, {3, 3, 3}))
    let box = ref scene.nodes[first.children[0]]
    Swag.require(box.mesh == 0 and isNear(box.translation, {0, 0, 5}))

    // Each instance has the channels of what changes for it.
    let clip = ref scene.animations[0]
    Swag.require(clip.channels.count == 2)
    Swag.require(clip.channels[0].target == set.children[0] and clip.channels[0].path == .Translation)
    Swag.require(clip.channels[1].target == set.children[1] and clip.channels[1].path == .Rotation)
    var place: [3] f32
    sampleValues(ref clip.samplers[clip.channels[0].sampler], 0.5, place)
    Swag.require(isNear({place[0], place[1], place[2]}, {1, 0, 3}))
    let turn = ref clip.samplers[clip.channels[1].sampler]
    Swag.require(turn.times.back() == 2 and Math.abs(turn.values[6]) > 0.999)
}

// Instances that no longer match from one sample to the next stay as they start, and are listed.
#test
{
    func instancer(arrays: string)->Scene
    {
        return expect sceneOfUsda(Format.toString("def PointInstancer \"Set\" { rel prototypes = </Set/Box>\n%\ndef Cube \"Box\" {} }", arrays))
    }

    const Moves = "point3f[] positions.timeSamples = { 0: [(0, 0, 0), (1, 0, 0)], 24: [(0, 0, 1), (1, 0, 1)] }\n"
    let grown = instancer("int[] protoIndices = [0, 0]\npoint3f[] positions.timeSamples = { 0: [(0, 0, 0), (1, 0, 0)], 24: [(0, 0, 0)] }")
    Swag.require(grown.nodes[0].instances.count == 2 and grown.animations.isEmpty())
    Swag.require(grown.ignoredExtensions.count == 1 and grown.ignoredExtensions[0] == "UsdGeomPointInstancer.positions.timeSamples")

    let swapped = instancer(Format.toString("%int[] protoIndices = [0, 0]\nint64[] ids.timeSamples = { 0: [1, 2], 24: [2, 1] }", Moves))
    Swag.require(swapped.nodes[0].instances.count == 2 and swapped.animations.isEmpty())
    Swag.require(swapped.ignoredExtensions.count == 2 and swapped.ignoredExtensions[0] == "UsdGeomPointInstancer.ids.timeSamples")

    let shown = instancer(Format.toString("%int[] protoIndices = [0, 0]\nint64[] invisibleIds.timeSamples = { 0: [], 24: [1] }", Moves))
    Swag.require(shown.nodes[0].children.count == 2 and shown.animations[0].channels.count == 2)
    Swag.require(shown.ignoredExtensions.count == 1 and shown.ignoredExtensions[0] == "UsdGeomPointInstancer.invisibleIds.timeSamples")
}

// A collection binds by the path of each instance, so two instances of one prototype can take other
// materials, with and without a material variant. Equal bindings still share one mesh.
#test
{
    let scene = expect sceneOfUsda("""
        def Material "Red" {}
        def Material "Blue" {}
        def Material "Green" {}
        class Xform "Proto"
        {
            def Cube "Box" {}
        }
        def Xform "W" (
            prepend apiSchemas = ["MaterialBindingAPI", "CollectionAPI:c"]
            variants = { string look = "blue" }
            prepend variantSets = "look"
        )
        {
            rel collection:c:includes = </W/A>
            rel material:binding:collection:c = [</W.collection:c>, </Red>]
            def "A" (instanceable = true
                     references = </Proto>) {}
            def "B" (instanceable = true
                     references = </Proto>) {}
            def "C" (instanceable = true
                     references = </Proto>) {}
            variantSet "look" = {
                "blue" { rel material:binding = </Blue> }
                "green" { rel material:binding = </Green> }
            }
        }
        """)
    Swag.require(scene.variants.count == 2 and scene.meshes.count == 2)

    func primitiveOf(scene: *const Scene, name: string)->*const Primitive
    {
        let box = scene.nodes[nodeNamed(scene, name)].children[0]
        return ref scene.meshes[scene.nodes[box].mesh].primitives[0]
    }

    let a = primitiveOf(ref scene, "A")
    let b = primitiveOf(ref scene, "B")
    Swag.require(scene.materials[a.material].name == "Red" and a.variants.isEmpty())
    Swag.require(scene.materials[b.material].name == "Blue")
    Swag.require(b.variants.count == 1 and scene.materials[b.variants[0].material].name == "Green")
    Swag.require(primitiveOf(ref scene, "C") == b)
}

// An instance that is itself the gprim takes the materials bound above its own place.
#test
{
    let scene = expect sceneOfUsda("""
        def Material "Red" {}
        def Material "Blue" {}
        class Cube "Proto" {}
        def Xform "R" (prepend apiSchemas = ["MaterialBindingAPI"])
        {
            rel material:binding = </Red>
            def "A" (instanceable = true
                     references = </Proto>) {}
        }
        def Xform "S" (prepend apiSchemas = ["MaterialBindingAPI"])
        {
            rel material:binding = </Blue>
            def "B" (instanceable = true
                     references = </Proto>) {}
        }
        """)
    func materialOf(scene: *const Scene, name: string)->string
    {
        let mesh = ref scene.meshes[scene.nodes[nodeNamed(scene, name)].mesh]
        return scene.materials[mesh.primitives[0].material].name
    }

    Swag.require(materialOf(ref scene, "A") == "Red" and materialOf(ref scene, "B") == "Blue")
}
