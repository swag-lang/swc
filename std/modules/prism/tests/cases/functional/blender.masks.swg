#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// The rest positions of the eight points of each strip in `masked-rig-5.3.blend`, in Blender's
// mesh coordinates.
const StripBase: [8] Vector3 = [{0, 0, 0}, {0.5, 0, 0}, {0, 0, 1}, {0.5, 0, 1}, {0, 0, 2}, {0.5, 0, 2}, {0, 0, 3}, {0.5, 0, 3}]

// The points Blender evaluates at frames 1, 13 and 25, turned to Y up.
const MaskedPoints: [3, 8] Vector3 =
    [[{0, 0, 0}, {0.5, 0, -0.0625}, {0, 1, 0}, {0.5, 1, -0.125}, {0, 2, 0}, {0.5, 2, -0.1875}, {0, 3, 0}, {0.5, 3, -0.25}],
     [{0, 0, 0}, {0.5, 0, -0.15625}, {0.125, 0.946965, 0.233372}, {0.625, 1.035482, -0.049474}, {0.25, 1.648337, 1.099767}, {0.75, 1.976243, 0.772299}, {0.2, 2.410575, 1.519253}, {0.7, 2.793598, 1.07286}],
     [{0, 0, 0}, {0.5, 0, -0.25}, {0.25, 1.007485, -0.196783}, {0.75, 1.010153, -0.663742}, {0.5, 1.784721, -0.113399}, {1, 2.196965, -0.617147}, {0.4, 2.447403, 0.6724}, {0.9, 3.102724, 0.013538}]]

const InvertedPoints: [3, 8] Vector3 =
    [[{2, 0, 0}, {2.5, 0, -0.0625}, {2, 1, 0}, {2.5, 1, -0.125}, {2, 2, 0}, {2.5, 2, -0.1875}, {2, 3, 0}, {2.5, 3, -0.25}],
     [{2.25, 0, 0}, {2.75, 0.078125, -0.135316}, {2.125, 0.946965, 0.233372}, {2.625, 1.035482, -0.049474}, {2, 2, 0}, {2.5, 2, -0.46875}, {2.05, 2.852644, 0.379813}, {2.55, 2.9484, -0.200535}],
     [{2.5, 0, 0}, {3, -0.064705, -0.241481}, {2.25, 1.007485, -0.196783}, {2.75, 1.010153, -0.663742}, {2, 2, 0}, {2.5, 2, -0.75}, {2.1, 2.861851, 0.1681}, {2.6, 3.025681, -0.746615}]]

// Skins and morphs every vertex and compares it with the Blender point of its source vertex.
func requireStrip(scene: *const Prism.Scene, pose: *const Prism.AnimationInstance, name: string,
                  expected: [..] const Vector3)
{
    var node = Prism.NoMesh
    for ref candidate, index in scene.nodes where candidate.name == name and candidate.mesh != Prism.NoMesh
    {
        node = cast(u32, index)
    }

    Swag.require(node != Prism.NoMesh)
    let mesh    = ref scene.meshes[scene.nodes[node].mesh]
    let skin    = ref scene.skins[scene.nodes[node].skin]
    let weights = pose.morphWeights(node)
    Swag.require(mesh.primitives.count == 2 and weights.count == 1)
    var covered: [8] bool
    for ref part in mesh.primitives
    {
        for rest, vertex in part.positions
        {
            var source = 8
            for point, index in StripBase where rest.isEqualEpsilon(point, 1e-5)
            {
                source = cast(u32, index)
            }

            Swag.require(source < 8)
            let morphed = rest + part.targets[0].positions[vertex] * weights[0]
            var moved: Vector3
            for ref set in part.influences
            {
                let amounts = [set.weights[vertex].x, set.weights[vertex].y, set.weights[vertex].z, set.weights[vertex].w]
                for amount, slot in amounts where amount > 0
                {
                    let joint = set.joints[vertex * 4 + slot]
                    let bound = skin.inverseBindMatrices[joint].multiplied(pose.nodeWorld(skin.joints[joint]))
                    moved += bound.transformPoint(morphed) * amount
                }
            }

            Swag.require(moved.isEqualEpsilon(expected[source], 2e-4))
            covered[source] = true
        }
    }

    for point in covered
    {
        Swag.require(point)
    }
}

// A vertex-group-masked shape key and a masked armature modifier, inverted on the second strip,
// compose like in Blender through a UV seam and a material split, at rest and at two poses.
#test
{
    var scene = expect Prism.Scene.load(testFixturePath("masked-rig-5.3.blend"))
    let rig = Prism.AnimationRig.create(ref scene)
    for time, frame in [0_f32, 0.5, 1]
    {
        var pose = Prism.AnimationInstance.create(ref rig)
        for clip in scene.animations.count
        {
            pose.players.add(Prism.AnimationPlayer{clip: cast(u32, clip), looping: false, time: time})
        }

        pose.evaluateNodes()
        requireStrip(ref scene, ref pose, "Masked", MaskedPoints[frame])
        requireStrip(ref scene, ref pose, "Inverted", InvertedPoints[frame])
    }
}
