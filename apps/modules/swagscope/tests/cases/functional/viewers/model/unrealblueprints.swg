#global #[Swag.StrictSafety]
#global private

using Core, Core.Math, Viewers.Model.Unreal

#test
{
    var package: Package
    for name in ["None", "StaticMesh", "ObjectProperty", "OverrideMaterials", "ArrayProperty",
                 "bVisible", "BoolProperty", "CastShadow", "bReceivesDecals", "bVisibleInRayTracing"]
    {
        package.names.add(String.from(name))
    }

    var component: Component
    package.data.addLittleEndian(0_u64)
    expect readComponent(ref package, {size: package.data.count}, ref component)
    Swag.require(component.written == .None)

    let template = Component{parent: 7, translation: {1, 2, 3}, rotation: {0, 90, 0},
                             scale: {2, 2, 2}, visible: false, castShadow: false, decals: false, traced: false}
    Swag.require(component.castShadow and component.decals and component.traced)
    component.inheritPlacement(ref template)
    Swag.require(not component.castShadow and not component.decals and not component.traced)
    Swag.require(component.translation == template.translation and component.rotation == template.rotation)
    Swag.require(component.scale == template.scale and not component.visible)
    Swag.require(component.parent == 0)     // The Blueprint's export indices do not belong to the map.

    // A placed component can explicitly clear the inherited mesh or all material overrides.
    package.data.clear()
    for word in [1_u32, 0, 2, 0, 4, 0]
    {
        package.data.addLittleEndian(word)
    }

    package.data.add(0)
    package.data.addLittleEndian(0_u32)
    for word in [3_u32, 0, 4, 0, 4, 0, 2, 0]
    {
        package.data.addLittleEndian(word)
    }

    package.data.add(0)
    package.data.addLittleEndian(0_u32)
    for word in [5_u32, 0, 6, 0, 0, 0]
    {
        package.data.addLittleEndian(word)
    }

    package.data.add([0_u8, 0])     // False visibility and no property GUID.
    for word in [7_u32, 0, 6, 0, 0, 0]
    {
        package.data.addLittleEndian(word)
    }
    package.data.add([0_u8, 0])
    for name in [8_u32, 9]
    {
        for word in [name, 0, 6, 0, 0, 0]
        {
            package.data.addLittleEndian(word)
        }

        package.data.add([0_u8, 0])
    }

    package.data.addLittleEndian(0_u64)
    component = {}
    expect readComponent(ref package, {size: package.data.count}, ref component)
    Swag.require(component.written == (.Mesh | .Materials | .Visibility | .CastShadow | .Decals | .Traced))
    Swag.require(not component.mesh and component.overrides.isEmpty())

    let visibleTemplate = Component{visible: true}
    component.inheritPlacement(ref visibleTemplate)
    Swag.require(not component.visible and not component.castShadow and not component.decals and not component.traced)
}

// A decal reads its image across Unreal's Z and down Unreal's Y, which are Y and Z of an imported node.
#test
{
    var scene: Prism.Scene
    scene.materials.add({})
    scene.nodes.add({})
    var surfaces: MapSurfaces
    surfaces.addDecal(0, 0, {size: {1, 2, 3}})
    surfaces.finish(ref scene)
    let box = scene.decals[0].boxToWorld
    Swag.require(box.transformDirection({1, 0, 0}) == Vector3{1, 0, 0})
    Swag.require(box.transformDirection({0, 0, 1}) == Vector3{0, 2, 0}, "U left the decal's vertical axis")
    Swag.require(box.transformDirection({0, 1, 0}) == Vector3{0, 0, 3}, "V left the decal's lateral axis")
}
