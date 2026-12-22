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
    Swag.require(clip.channels.count == 1 and
                 clip.channels[0].node == lamp and
                 clip.channels[0].path == .Visibility)
    let sampler = ref clip.samplers[clip.channels[0].sampler]
    let cases: [5] { time: f32, value: f32 } = [{0, 0}, {0.75, 0}, {1.25, 1}, {2.75, 1}, {3.25, 0}]
    for case_ in cases
    {
        var value: [1] f32
        sampleValues(sampler, case_.time, value)
        Swag.require(value[0] == case_.value)
    }
}

// The samples of a visibility that changes become a channel of the node, which its subtree follows.
#test
{
    let scene = expect sceneOfUsda(Blinking, Clock)
    requireBlinking(ref scene)
    Swag.require(scene.nodes[nodeNamed(ref scene, "Bulb")].visible and not scene.nodes[nodeNamed(ref scene, "Off")].visible)
    Swag.require(scene.ignoredExtensions.count == 1 and scene.ignoredExtensions[0] == "UsdLuxLightAPI.timeSamples")

    // The exporter writes it back.
    let bytes = expect Usd.encode(scene, .Crate)
    let read  = expect Scene.decode(bytes.toSlice(), ".usdc")
    requireBlinking(ref read)
}

// Reports whether the item that `instance` moves for node `node` shows something in `world`.
func isDrawn(instance: *const AnimationInstance, world: *const RenderWorld, node: u32)->bool
{
    for item, index in instance.animationRig().items where item.node == node
    {
        let placed = instance.items[index]
        if not world.containsItem(placed)
        {
            return false
        }

        if item.kind == .Light
        {
            return world.lights.records[placed.slot].peakIntensity() > 0
        }

        return not world.singular[placed.slot]
    }

    return false
}

// A pose shows and hides what the nodes place, in a world it fills or one extracted from the scene,
// where the hidden nodes placed nothing.
#test
{
    let scene = expect sceneOfUsda(Blinking, Clock)
    let rig   = AnimationRig.create(ref scene)
    let bulb  = nodeNamed(ref scene, "Bulb")
    let glow  = nodeNamed(ref scene, "Glow")
    let still = nodeNamed(ref scene, "Still")
    for isExtracted in [false, true]
    {
        var world: RenderWorld
        world.extract(ref scene)
        var instance = AnimationInstance.create(ref rig)
        instance.players.add(AnimationPlayer{clip: 0, looping: false})
        if isExtracted
        {
            instance.bind(ref world)
            let count = world.liveCount
            instance.bind(ref world)
            Swag.require(world.liveCount == count and count == 2 and world.lightCount() == 2)
        }
        else
        {
            instance.attach(ref world)
        }

        for time in [0_f32, 2, 0.5, 2.5, 3.5]
        {
            instance.players[0].time = time
            instance.evaluate(ref world)
            let shown = time >= 1 and time < 3
            Swag.require(isDrawn(ref instance, ref world, bulb) == shown and isDrawn(ref instance, ref world, glow) == shown)
            Swag.require(isDrawn(ref instance, ref world, still) and instance.nodeShown(bulb) == shown)
            Swag.require(not isDrawn(ref instance, ref world, nodeNamed(ref scene, "Off")))
        }

        // Half of a hiding clip still shows, and no player gives the rest pose.
        instance.players[0].weight = 0.4
        instance.players[0].time   = 2
        instance.evaluate(ref world)
        Swag.require(not instance.nodeShown(bulb))
        instance.players.clear()
        instance.evaluate(ref world)
        Swag.require(not instance.nodeShown(bulb) and instance.nodeShown(still))
    }
}
