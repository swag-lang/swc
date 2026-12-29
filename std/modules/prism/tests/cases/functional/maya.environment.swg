#global private

using Core, Core.Math, Pixel

const Stage = #raw """
    //Maya ASCII 2024 scene
    currentUnit -l m -a degree -t film;
    createNode transform -n "shot";
    createNode camera -n "shotShape" -p "shot";
        setAttr ".fl" 50;
        setAttr ".cap" -type "double2" 2 1;
        setAttr ".lsr" 2;
        setAttr ".ff" 2;
        setAttr ".ai_exposure" 1.5;
    createNode transform -n "plan";
    createNode camera -n "planShape" -p "plan";
        setAttr ".o" yes;
        setAttr ".ow" 20;
        setAttr ".cap" -type "double2" 2 1;
    createNode transform -n "lamp";
    createNode spotLight -n "lampShape" -p "lamp";
        setAttr ".in" 2;
        setAttr ".ai_exposure" 2;
        setAttr ".ca" 60;
        setAttr ".de" 2;
    createNode transform -n "fill";
    createNode pointLight -n "fillShape" -p "fill";
    createNode transform -n "sky";
    createNode aiSkyDomeLight -n "skyShape" -p "sky";
        setAttr ".i" 3;
    createNode file -n "Panorama";
        setAttr ".ftn" -type "string" "sky.png";
    createNode transform -n "base";
    createNode ambientLight -n "baseShape" -p "base";
        setAttr ".cl" -type "float3" 1 0.5 0;
        setAttr ".in" 2;
        setAttr ".as" 0;
    createNode animCurveTU -n "red";
        setAttr ".tan" 2;
        setAttr ".ktv[0:1]" 0 1 24 0;
    createNode animCurveTA -n "opening";
        setAttr ".tan" 2;
        setAttr ".ktv[0:1]" 0 60 24 80;
    createNode animCurveTU -n "stops";
        setAttr ".tan" 2;
        setAttr ".ktv[0:1]" 0 0 24 1;
    createNode animCurveTL -n "width";
        setAttr ".tan" 2;
        setAttr ".ktv[0:1]" 0 20 24 40;
    createNode animCurveTU -n "back";
        setAttr ".tan" 2;
        setAttr ".ktv[0:1]" 0 1 24 2;
    connectAttr "Panorama.oc" "skyShape.sc";
    connectAttr "red.o" "lampShape.cr";
    connectAttr "opening.o" "lampShape.ca";
    connectAttr "stops.o" "lampShape.ai_exposure";
    connectAttr "width.o" "planShape.ow";
    connectAttr "back.o" "shotShape.vfa";
    """

func lastValues(scene: *const Scene, path: AnimationPath)->*const AnimationSampler
{
    let clip = ref scene.animations[0]
    for channel in clip.channels where channel.path == path
    {
        return ref clip.samplers[channel.sampler]
    }

    Swag.require(false, "Maya animation channel is missing")
    return ref clip.samplers[0]
}

#test
{
    let folder = makeTestPath("maya-environment")
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)
    let bitmap = Image.create(1, 1, .RGBA8, [255_u8, 0, 0, 255])
    expect bitmap.save(Path.combine(folder, "sky.png"))

    let scene = expect Scene.decode(Stage, "stage.ma", folder)
    Swag.require(scene.cameras.count == 2 and scene.lights.count == 2)
    let shot = ref scene.cameras[0]
    Swag.require(shot.aspect == 0 and shot.metering.compensation == 1.5)
    let plan = ref scene.cameras[1]
    Swag.require(plan.xMagnify == 10 and plan.yMagnify == 5)
    let lamp = ref scene.lights[0]
    Swag.require(lamp.intensity == 8)

    // The dome is three times its red texture, on top of the ambient light.
    Swag.require(scene.environment.isValid() and scene.environment.width == 1)
    let texel = deref cast(*const Vector3, scene.environment.pixels.storage())
    Swag.require(texel.isEqualEpsilon({5, 1, 0}, 1e-5))

    var decay, rotation = false
    for ref note in scene.ignoredExtensions
    {
        decay    = decay or note.toString() == "Maya light decay other than quadratic"
        rotation = rotation or note.toString() == "Maya dome light rotation and orientation"
    }

    Swag.require(decay and rotation)

    let color = lastValues(ref scene, .LightColor)
    Swag.require(color.values[color.values.count - 3] == 0 and color.values.back() == 1)
    let outer = lastValues(ref scene, .OuterConeAngle)
    Swag.require(Math.abs(outer.values.back() - Math.toRadians(40_f32)) < 1e-5)
    let intensity = lastValues(ref scene, .LightIntensity)
    Swag.require(intensity.values.front() == 2 and intensity.values.back() == 4)
    let magnify = lastValues(ref scene, .XMagnify)
    Swag.require(magnify.values.back() == 20)
    let fov = lastValues(ref scene, .VerticalFov)
    Swag.require(Math.abs(fov.values.back() - 2 * Math.atan(2 * 25.4_f32 / 100)) < 1e-5)
}
