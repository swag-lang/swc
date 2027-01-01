#global private

using Core, Core.Math, Viewers.Model.Unreal

// The luminance of a rectangle follows the scene proxy of Unreal in every unit: twice the
// intensity over the area, where an exposure value counts the candelas of one square meter.
#test
{
    var source = LightSource{light: {kind: .Rect, width: 0.5, height: 0.5}}
    source.units = .Candelas
    Swag.require((expect lightIntensity(ref source, 10)) == 80)
    source.units = .Unitless
    Swag.require((expect lightIntensity(ref source, 6250)) == 80)
    source.units = .Nits
    Swag.require((expect lightIntensity(ref source, 40)) == 80)
    source.units = .Exposure
    Swag.require((expect lightIntensity(ref source, 3)) == 64)
    Swag.require(not linearLightIntensity(ref source))

    // An older file keeps the product that Unreal fixed for the newer ones, which never shines below zero.
    source.legacyExposure = true
    Swag.require((expect lightIntensity(ref source, 3)) == 192)
    Swag.require((expect lightIntensity(ref source, -2)) == 0)
}

// Spot and point lights give candelas.
#test
{
    var source = LightSource{light: {kind: .Spot}, units: .Exposure}
    Swag.require((expect lightIntensity(ref source, 4)) == 16)
    source.units = .Candelas
    Swag.require((expect lightIntensity(ref source, 4)) == 4)
}

// A spot or directional light actor turns its own component by default, as no other one does.
#test
{
    for actor, index in ["SpotLight", "DirectionalLight", "PointLight", "SpotLight"]
    {
        const Pitches = [-90_f32, -46, 0, 0]
        var package: Package
        for name in ["None", actor, "SpotLightComponent", index == 3 ? "Extra" : "LightComponent0"]
        {
            package.names.add(String.from(name))
        }

        package.imports.add(ObjectImport{nameIndex: 1})
        package.imports.add(ObjectImport{nameIndex: 2})
        package.data.addLittleEndian(0_u64)
        package.exports.add({classIndex: -1, nameIndex: 1, size: package.data.count})
        package.exports.add({classIndex: -2, outer: 1, nameIndex: 3, size: package.data.count})

        var mounts: ProjectMounts
        var reader: LightingReader
        let source = expect reader.readLight(ref mounts, ref package, package.exports[1], .Spot)
        Swag.require(source.component.rotation == Vector3{Pitches[index], 0, 0})
    }
}
