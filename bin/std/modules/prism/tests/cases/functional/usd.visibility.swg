#global private

using Core, Core.Math

const Blinking = """
    def Xform "Lamp"
    {
        token visibility.timeSamples = {
            0: "invisible",
            1: "inherited",
            3: "invisible",
        }
        def Cube "Bulb" {}
        def SphereLight "Glow" {}
        def Cube "Off"
        {
            token visibility = "invisible"
        }
    }
    def Cube "Still"
    {
        token visibility.timeSamples = {
            0: "inherited",
            5: "inherited",
        }
    }
    def SphereLight "Pulse"
    {
        float inputs:intensity.timeSamples = {
            0: 1,
            2: 3,
        }
    }
    """

const Clock = "metersPerUnit = 1\ntimeCodesPerSecond = 1\nendTimeCode = 4"

// Requires `scene` to be the one of [[Blinking]].
func requireBlinking(scene: *const Scene)
{
    let lamp = nodeNamed(scene, "Lamp")
    Swag.require(not scene.nodes[lamp].visible and scene.animations.count == 1)
    let clip = ref scene.animations[0]
    Swag.require(clip.channels.count == 2 and
                 clip.channels[0].target == lamp and
                 clip.channels[0].path == .Visibility and
                 clip.channels[1].path == .LightIntensity)
    let sampler = ref clip.samplers[clip.channels[0].sampler]
    let cases: [5] { time: f32, value: f32 } = [{0, 0}, {0.75, 0}, {1.25, 1}, {2.75, 1}, {3.25, 0}]
    for case_ in cases
    {
        var value: [1] f32
        sampleValues(sampler, case_.time, value)
        Swag.require(value[0] == case_.value)
    }
}

// The samples of a visibility that changes become a channel of the node, which its subtree follows,
// beside the one of a light in the same clip.
#test
{
    let scene = expect sceneOfUsda(Blinking, Clock)
    requireBlinking(ref scene)
    Swag.require(scene.nodes[nodeNamed(ref scene, "Bulb")].visible and not scene.nodes[nodeNamed(ref scene, "Off")].visible)
    Swag.require(scene.ignoredExtensions.isEmpty())

    // The exporter writes it back.
    let bytes = expect Usd.encode(scene, .Crate)
    let read  = expect Scene.decode(bytes.toSlice(), ".usdc")
    requireBlinking(ref read)
}
