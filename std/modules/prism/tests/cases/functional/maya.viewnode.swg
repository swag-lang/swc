#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

#test
{
    const source = #raw """
        //Maya ASCII 2024 scene
        currentUnit -l m;
        createNode transform -s -n "persp";
        createNode camera -s -n "perspShape" -p "persp";
            setAttr ".fl" 35;
        createNode transform -n "shot";
            setAttr ".t" -type "double3" 2 3 4;
        createNode camera -n "shotShape" -p "shot";
            setAttr ".fl" 50;
            setAttr ".cap" -type "double2" 2 1;
            setAttr ".fio" -type "double2" 0.25 -0.1;
            setAttr ".ncp" 0.2;
            setAttr ".fcp" 120;
        createNode transform -n "elevation";
        createNode camera -n "elevationShape" -p "elevation";
            setAttr ".o" yes;
            setAttr ".ow" 20;
            setAttr ".hfa" 2;
            setAttr ".vfa" 1;
        """

    let scene = expect Scene.decode(source, "shot.ma")
    Swag.require(scene.cameras.count == 2 and scene.nodes.count == 4)
    Swag.require(scene.nodes[1].camera == 0 and scene.nodes[3].camera == 1)
    let camera = ref scene.cameras[0]
    Swag.require(camera.name == "shotShape" and camera.kind == .Perspective and camera.aspect == 2)
    Swag.require(Math.abs(camera.verticalFov.radians - 2 * Math.atan(25.4_f32 / 100)) < 1e-5)
    Swag.require(camera.nearPlane == 0.2 and camera.farPlane == 120)
    Swag.require(camera.xShift == 0.25 and camera.yShift == -0.2)
    let transforms = scene.worldTransforms()
    Swag.require(transforms[1].transformPoint({}) == Vector3{2, 3, 4})

    let flat = ref scene.cameras[1]
    Swag.require(flat.kind == .Orthographic and flat.xMagnify == 10 and flat.yMagnify == 5)
}

#test
{
    const source = #raw """
        //Maya ASCII 2024 scene
        currentUnit -l m -a degree;
        createNode joint -n "mount";
            setAttr ".jo" -type "double3" 0 90 0;
        createNode transform -n "key" -p "mount";
        createNode spotLight -n "keyShape" -p "key";
            setAttr ".in" 2;
            setAttr ".cl" -type "float3" 1 0.5 0.25;
            setAttr ".ca" 60;
            setAttr ".pa" -10;
        createNode transform -n "panel";
            setAttr ".s" -type "double3" 2 3 1;
        createNode areaLight -n "panelShape" -p "panel";
        createNode directionalLight -n "sun";
        createNode pointLight -n "fill";
        """

    let scene = expect Scene.decode(source, "lighting.ma")
    Swag.require(scene.lights.count == 4)
    let spot = ref scene.lights[0]
    Swag.require(spot.kind == .Spot and spot.intensity == 2 and spot.color == Vector3{1, 0.5, 0.25})
    Swag.require(Math.abs(Math.toDegrees(spot.innerConeAngle.radians) - 20) < 1e-5)
    Swag.require(Math.abs(Math.toDegrees(spot.outerConeAngle.radians) - 30) < 1e-5)
    let transforms = scene.worldTransforms()
    let direction  = transforms[2].transformDirection(-Vector3.UnitZ)
    Swag.require(direction.isEqualEpsilon(-Vector3.UnitX, 1e-5))

    let area = ref scene.lights[1]
    Swag.require(area.kind == .Rect and area.width == 4 and area.height == 6)
    Swag.require(scene.lights[2].kind == .Directional and scene.lights[3].kind == .Point)
}
