#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// A driven key, an additive layer, a short cycling curve and what needs baking.
const Composed = #raw """
    //Maya ASCII 2024 scene
    currentUnit -l m -a degree -t film;
    createNode transform -n "lever";
    createNode camera -n "leverShape" -p "lever";
    createNode transform -n "door";
    createNode camera -n "doorShape" -p "door";
    createNode transform -n "layered";
    createNode camera -n "layeredShape" -p "layered";
    createNode transform -n "spinner";
    createNode camera -n "spinnerShape" -p "spinner";
    createNode transform -n "follower";
    createNode camera -n "followerShape" -p "follower";
    createNode animCurveTL -n "push";
        setAttr ".tan" 2;
        setAttr ".ktv[0:1]" 0 0 48 4;
    createNode animCurveUL -n "open";
        setAttr ".tan" 2;
        setAttr ".ktv[0:2]" 0 0 200 1 400 3;
    createNode animCurveTL -n "base";
        setAttr ".tan" 2;
        setAttr ".ktv[0:1]" 0 1 48 3;
    createNode animCurveTL -n "offset";
        setAttr ".tan" 2;
        setAttr ".ktv[0:1]" 0 0 48 10;
    createNode animBlendNodeAdditiveDL -n "mix";
        setAttr ".wb" 0.5;
    createNode animLayer -n "Layer";
    createNode animCurveTL -n "bounce";
        setAttr ".tan" 2;
        setAttr ".pre" 3;
        setAttr ".pst" 3;
        setAttr ".ktv[0:2]" 0 0 6 1 12 0;
    createNode pointConstraint -n "pin";
    createNode ikHandle -n "reach";
    connectAttr "push.o" "lever.tx";
    connectAttr "lever.tx" "open.i";
    connectAttr "open.o" "door.ty";
    connectAttr "base.o" "mix.ia";
    connectAttr "offset.o" "mix.ib";
    connectAttr "mix.o" "layered.tz";
    connectAttr "bounce.o" "spinner.tx";
    connectAttr "pin.ctx" "follower.tx";
    """

func keyAt(sampler: *const AnimationSampler, time: f32, axis: u32)->f32
{
    for key in 1 until sampler.times.count
    {
        let next = sampler.times[key]
        if next < time
        {
            continue
        }

        let previous = sampler.times[key - 1]
        let blend    = (time - previous) / (next - previous)
        return Math.lerp(sampler.values[(key - 1) * 3 + axis], sampler.values[key * 3 + axis], blend)
    }

    return sampler.values[sampler.values.count - 3 + axis]
}

func translationOf(scene: *const Scene, name: string)->*const AnimationSampler
{
    let clip = ref scene.animations[0]
    for channel in clip.channels where channel.path == .Translation and scene.nodes[channel.target].name == name
    {
        return ref clip.samplers[channel.sampler]
    }

    Swag.require(false, "Maya animation channel is missing")
    return ref clip.samplers[0]
}

#test
{
    let scene = expect Scene.decode(Composed, "composed.ma")

    // The lever goes from 0 to 4 m in two seconds, so the driven key reads 0 to 400 cm.
    let door = translationOf(ref scene, "door")
    Swag.require(Math.abs(keyAt(door, 0.5, 1) - 0.5) < 1e-3)
    Swag.require(Math.abs(keyAt(door, 1.5, 1) - 2) < 1e-3)

    // The layer adds half of its curve to the base.
    let layered = translationOf(ref scene, "layered")
    Swag.require(Math.abs(keyAt(layered, 1, 2) - 4.5) < 1e-4)
    Swag.require(Math.abs(keyAt(layered, 2, 2) - 8) < 1e-4)

    // The half second cycle is sampled over the whole two second clip.
    let spinner = translationOf(ref scene, "spinner")
    for cycle in 4
    {
        let peak = cast(f32, cycle) * 0.5 + 0.25
        Swag.require(Math.abs(keyAt(spinner, peak, 0) - 1) < 1e-4)
        Swag.require(Math.abs(keyAt(spinner, peak + 0.125, 0) - 0.5) < 1e-4)
    }

    var constraint, ik = false
    for ref note in scene.ignoredExtensions
    {
        constraint = constraint or note.toString() == "Maya translateX of follower driven by pin.ctx needs baking"
        ik         = ik or note.toString() == "Maya IK handles need baking"
    }

    Swag.require(constraint and ik)
}
