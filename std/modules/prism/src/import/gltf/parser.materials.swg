#global namespace Gltf

using Core, Core.Math, Swag

impl Parser
{
    mtd importMaterials()->Array!{Material} fail
        where ends .materialTexCoords
    {
        var result: #returntype
        for material, index in .document.materials
        {
            let user       = Format.toString("material %", index)
            let pbr        = ref material.pbrMetallicRoughness
            let extensions = ref material.extensions
            var sets: u32
            with var imported: Material
            {
                .name              = material.name
                .metallic          = pbr.metallicFactor
                .roughness         = pbr.roughnessFactor
                .normalScale       = material.normalTexture.scale
                .occlusionStrength = material.occlusionTexture.strength
                .alphaCutoff       = material.alphaCutoff
                .doubleSided       = material.doubleSided
                .baseColor         = try vector4(pbr.baseColorFactor, {1, 1, 1, 1}, user, "base color factor")
                .emissive          = try vector3(material.emissiveFactor, {0, 0, 0}, user, "emissive factor")
                .setTexture(.BaseColor, try me.textureRef(pbr.baseColorTexture, user, ref sets))
                .setTexture(.MetallicRoughness, try me.textureRef(pbr.metallicRoughnessTexture, user, ref sets))
                .setTexture(.Normal, try me.textureRef(material.normalTexture, user, ref sets))
                .setTexture(.Occlusion, try me.textureRef(material.occlusionTexture, user, ref sets))
                .setTexture(.Emissive, try me.textureRef(material.emissiveTexture, user, ref sets))
            }

            switch material.alphaMode.toString()
            {
            case "", "OPAQUE": break
            case "MASK":       imported.alphaMode = .Mask
            case "BLEND":      imported.alphaMode = .Blend
            default:           fail invalidError("glTF material % has the unknown alpha mode \"%\"", index, material.alphaMode)
            }

            // Every extension's defaults leave the core look unchanged, so an absent extension
            // reads as one with its defaults.
            imported.unlit = extensions.KHR_materials_unlit.present
            imported.emissiveStrength = extensions.KHR_materials_emissive_strength.emissiveStrength
            imported.ior   = extensions.KHR_materials_ior.ior

            let specular = ref extensions.KHR_materials_specular
            imported.specular.factor = specular.specularFactor
            imported.specular.color  = try vector3(specular.specularColorFactor, {1, 1, 1}, user, "specular color factor")
            imported.setTexture(.Specular, try .textureRef(specular.specularTexture, user, ref sets))
            imported.setTexture(.SpecularColor, try .textureRef(specular.specularColorTexture, user, ref sets))

            let clearcoat = ref extensions.KHR_materials_clearcoat
            imported.clearcoat.factor      = clearcoat.clearcoatFactor
            imported.clearcoat.roughness   = clearcoat.clearcoatRoughnessFactor
            imported.clearcoat.normalScale = clearcoat.clearcoatNormalTexture.scale
            imported.setTexture(.Clearcoat, try .textureRef(clearcoat.clearcoatTexture, user, ref sets))
            imported.setTexture(.ClearcoatRoughness, try .textureRef(clearcoat.clearcoatRoughnessTexture, user, ref sets))
            imported.setTexture(.ClearcoatNormal, try .textureRef(clearcoat.clearcoatNormalTexture, user, ref sets))

            let sheen = ref extensions.KHR_materials_sheen
            imported.sheen.color     = try vector3(sheen.sheenColorFactor, {0, 0, 0}, user, "sheen color factor")
            imported.sheen.roughness = sheen.sheenRoughnessFactor
            imported.setTexture(.SheenColor, try .textureRef(sheen.sheenColorTexture, user, ref sets))
            imported.setTexture(.SheenRoughness, try .textureRef(sheen.sheenRoughnessTexture, user, ref sets))

            let transmission = ref extensions.KHR_materials_transmission
            imported.transmission = transmission.transmissionFactor
            imported.setTexture(.Transmission, try .textureRef(transmission.transmissionTexture, user, ref sets))

            let volume = ref extensions.KHR_materials_volume
            imported.volume.thickness           = volume.thicknessFactor
            imported.volume.attenuationDistance = volume.attenuationDistance
            imported.volume.attenuationColor    = try vector3(volume.attenuationColor, {1, 1, 1}, user, "attenuation color")
            imported.setTexture(.Thickness, try .textureRef(volume.thicknessTexture, user, ref sets))

            let iridescence = ref extensions.KHR_materials_iridescence
            imported.iridescence.factor           = iridescence.iridescenceFactor
            imported.iridescence.ior              = iridescence.iridescenceIor
            imported.iridescence.thicknessMinimum = iridescence.iridescenceThicknessMinimum
            imported.iridescence.thicknessMaximum = iridescence.iridescenceThicknessMaximum
            imported.setTexture(.Iridescence, try .textureRef(iridescence.iridescenceTexture, user, ref sets))
            imported.setTexture(.IridescenceThickness, try .textureRef(iridescence.iridescenceThicknessTexture, user, ref sets))

            let anisotropy = ref extensions.KHR_materials_anisotropy
            imported.anisotropy.strength = anisotropy.anisotropyStrength
            imported.anisotropy.rotation = Angle.fromRadians(anisotropy.anisotropyRotation)
            imported.setTexture(.Anisotropy, try .textureRef(anisotropy.anisotropyTexture, user, ref sets))

            imported.dispersion = extensions.KHR_materials_dispersion.dispersion

            let diffuse        = ref extensions.KHR_materials_diffuse_transmission
            let directionality = extensions.PRISM_diffuse_transmission.directionality
            if not (directionality >= 0 and directionality <= 1)
            {
                fail invalidError("glTF % diffuse transmission directionality is outside [0, 1]", user)
            }

            imported.diffuseTransmission.directionality = directionality
            imported.diffuseTransmission.factor         = diffuse.diffuseTransmissionFactor
            imported.diffuseTransmission.color          = try vector3(diffuse.diffuseTransmissionColorFactor, {1, 1, 1}, user, "diffuse transmission color factor")
            imported.setTexture(.DiffuseTransmission, try .textureRef(diffuse.diffuseTransmissionTexture, user, ref sets))
            imported.setTexture(.DiffuseTransmissionColor, try .textureRef(diffuse.diffuseTransmissionColorTexture, user, ref sets))

            // It replaces the metallic-roughness core, which a file only gives for other readers.
            let glossiness = ref extensions.KHR_materials_pbrSpecularGlossiness
            if glossiness.present
            {
                try .applySpecularGlossiness(glossiness, ref imported, user, ref sets)
            }

            .materialTexCoords.add(sets)
            result.add(#move imported)
        }

        return result
    }

    mtd const importProjections(scene: *Scene) fail
    {
        let lighting = ref .document.extensions.PRISM_lighting
        for index in lighting.visibleEmissionOnly
        {
            if index >= scene.materials.count
            {
                fail invalidError("glTF visible emission references missing material %", index)
            }

            scene.materials[index].visibleEmissionOnly = true
        }

        for index in lighting.frontFaceShadow
        {
            if index >= scene.materials.count or scene.materials[index].doubleSided
            {
                fail invalidError("glTF front-face shadow needs a single-sided material at index %", index)
            }

            scene.materials[index].frontFaceShadow = true
        }

        for index in lighting.shadowless
        {
            if index >= scene.materials.count
            {
                fail invalidError("glTF shadowless material index % is out of range", index)
            }

            scene.materials[index].shadowless = true
        }

        if not lighting.exposure.isEmpty() or
           not lighting.colorGain.isEmpty() or
           lighting.saturation != 1 or
           not lighting.colorPower.isEmpty() or
           not lighting.filmCurve.isEmpty() or
           not lighting.shadows.isEmpty() or
           not lighting.localContrast.isEmpty()
        {
            scene.metering = try readMetering(lighting.exposure,
                                              lighting.colorGain,
                                              lighting.colorPower,
                                              lighting.filmCurve,
                                              lighting.shadows,
                                              lighting.localContrast,
                                              lighting.saturation)
        }

        for ref volume in lighting.meteringVolumes
        {
            let lo = try vector3(volume.min, {}, "PRISM_lighting", "min")
            let hi = try vector3(volume.max, {}, "PRISM_lighting", "max")
            if volume.min.isEmpty() or
               volume.max.isEmpty() or
               lo.x > hi.x or
               lo.y > hi.y or
               lo.z > hi.z or
               not Math.isFinite(lo.x + hi.x) or
               not Math.isFinite(lo.y + hi.y) or
               not Math.isFinite(lo.z + hi.z) or
               not Math.isFinite(volume.blend) or
               volume.blend < 0
            {
                fail invalidError("glTF metering volume needs ordered bounds and a nonnegative blend distance")
            }

            let meter = try readMetering(volume.exposure,
                                         volume.colorGain,
                                         volume.colorPower,
                                         volume.filmCurve,
                                         volume.shadows,
                                         volume.localContrast,
                                         volume.saturation)
            scene.meteringVolumes.add({bounds: {lo, hi}, blend: volume.blend, metering: meter})
        }

        let fog = lighting.fog
        if not Math.isFinite(fog.density) or
           fog.density < 0 or
           not Math.isFinite(fog.baseHeight) or
           not Math.isFinite(fog.heightFalloff) or
           fog.heightFalloff < 0 or
           not Math.isFinite(fog.maxDistance) or
           fog.maxDistance <= 0 or
           not Math.isFinite(fog.albedo) or
           fog.albedo < 0 or
           fog.albedo > 1 or
           not Math.isFinite(fog.anisotropy) or
           Math.abs(fog.anisotropy) > 0.95
        {
            fail invalidError("glTF height fog has an invalid density, height, distance or scattering parameter")
        }

        scene.fog = {density: fog.density, baseHeight: fog.baseHeight, heightFalloff: fog.heightFalloff,
                     albedo: fog.albedo, anisotropy: fog.anisotropy, maxDistance: fog.maxDistance, horizon: 0, noiseStrength: 0}
        if not lighting.scattering.isEmpty() and lighting.scattering.count != scene.lights.count
        {
            fail invalidError("glTF scattering scales must match the light count")
        }

        for scale, index in lighting.scattering
        {
            if scale < 0 or not Math.isFinite(scale)
            {
                fail invalidError("glTF light % needs a nonnegative scattering scale", index)
            }

            scene.lights[index].scatteringScale = scale
        }

        if not lighting.indirect.isEmpty() and lighting.indirect.count != scene.lights.count
        {
            fail invalidError("glTF indirect scales must match the light count")
        }

        for scale, index in lighting.indirect
        {
            if scale < 0 or not Math.isFinite(scale)
            {
                fail invalidError("glTF light % needs a nonnegative indirect scale", index)
            }

            scene.lights[index].indirectScale = scale
        }

        if not lighting.sky.isEmpty()
        {
            let sky = try vector3(lighting.sky, {}, "PRISM_lighting", "sky")
            if sky.x < 0 or sky.y < 0 or sky.z < 0
            {
                fail invalidError("glTF sky radiance cannot be negative")
            }

            scene.environment = Pixel.Image.create(64, 32, .RGBF32)
            let pixels = cast([*] f32, scene.environment.pixels.storage())
            for index in 64 * 32
            {
                pixels[index * 3]     = sky.x
                pixels[index * 3 + 1] = sky.y
                pixels[index * 3 + 2] = sky.z
            }
        }

        // The punctual fallback stores on-axis candela. A rectangle emits nits over its area.
        for rectangle in lighting.rectangles
        {
            let index = rectangle.light
            if index >= scene.lights.count or scene.lights[index].kind != .Point
            {
                fail invalidError("glTF rectangle needs a distinct point light, got %", index)
            }

            let area = rectangle.width * rectangle.height
            if rectangle.width <= 0 or
               rectangle.height <= 0 or
               not Math.isFinite(area) or
               area <= 0 or
               not Math.isFinite(scene.lights[index].intensity / area)
            {
                fail invalidError("glTF rectangle % needs positive finite dimensions", index)
            }

            if not Math.isFinite(rectangle.visibleFraction) or
               rectangle.visibleFraction < 0 or
               rectangle.visibleFraction > 1
            {
                fail invalidError("glTF rectangle % needs a visible fraction between zero and one", index)
            }

            with scene.lights[index]
            {
                .kind      = .Rect
                .width     = rectangle.width
                .height    = rectangle.height
                .intensity = .intensity / area * rectangle.visibleFraction
            }
        }

        if not lighting.sourceRadii.isEmpty() and lighting.sourceRadii.count != scene.lights.count
        {
            fail invalidError("glTF source radii must match the light count")
        }

        for radius, index in lighting.sourceRadii
        {
            let kind = scene.lights[index].kind
            if not Math.isFinite(radius) or
               radius < 0 or
               (radius > 0 and kind != .Point and kind != .Spot)
            {
                fail invalidError("glTF light % needs a nonnegative radius, zero for non-punctual sources", index)
            }

            scene.lights[index].radius = radius
        }

        for entry, index in .document.extensions.PRISM_decals.decals
        {
            if entry.material >= scene.materials.count or entry.matrix.count != 16
            {
                fail invalidError("glTF decal % needs a material and a box matrix", index)
            }

            var box: Matrix4x4
            for value, element in entry.matrix
            {
                box.m[element / 4, element % 4] = value
            }

            let det = box.determinant()
            if box.m[0, 3] != 0 or
               box.m[1, 3] != 0 or
               box.m[2, 3] != 0 or
               box.m[3, 3] != 1 or
               det == 0 or
               not Math.isFinite(det)
            {
                fail invalidError("glTF decal % needs an invertible affine box", index)
            }

            if not Math.isFinite(entry.facing) or entry.facing < 0 or entry.facing > 1
            {
                fail invalidError("glTF decal % needs a facing cosine between zero and one", index)
            }

            scene.decals.add({box, entry.material, entry.facing})
        }
    }
}

private func readMetering(exposure, colorGain, colorPower, filmCurve, shadows, localContrast: Array!{f32}, saturation: f32)->AutoExposure fail
{
    let ev   = try vector3(exposure, {-4, 16, 0}, "PRISM_lighting", "exposure")
    let gain = try vector3(colorGain, {1, 1, 1}, "PRISM_lighting", "colorGain")
    if not Math.isFinite(ev.x) or
       not Math.isFinite(ev.y) or
       not Math.isFinite(ev.z) or
       ev.x > ev.y or
       ev.x - ev.z < -32 or
       ev.y - ev.z > 32
    {
        fail invalidError("glTF metering needs ordered exposure limits within 32 stops of EV zero after compensation")
    }

    if not Math.isFinite(gain.x) or
       not Math.isFinite(gain.y) or
       not Math.isFinite(gain.z) or
       gain.x <= 0 or
       gain.y <= 0 or
       gain.z <= 0
    {
        fail invalidError("glTF metering needs three positive color gains")
    }

    if not Math.isFinite(saturation) or saturation < 0
    {
        fail invalidError("glTF metering needs nonnegative saturation")
    }

    let power = try vector3(colorPower, {1, 1, 1}, "PRISM_lighting", "colorPower")
    let film  = try vector3(filmCurve, {}, "PRISM_lighting", "filmCurve")
    if power.x <= 0 or power.y <= 0 or power.z <= 0 or not Math.isFinite(power.x + power.y + power.z)
    {
        fail invalidError("glTF metering needs three positive color exponents")
    }

    if not filmCurve.isEmpty() and
       (film.x <= 0 or
        film.y < 0 or
        film.y > 0.82 or
        film.z < 0.18 or
        film.z > 1 or
        not Math.isFinite(film.x + film.y + film.z))
    {
        fail invalidError("glTF film curve needs a positive slope, toe from zero to 0.82 and shoulder from 0.18 to one")
    }

    var meter = AutoExposure{enabled: true, minEv100: ev.x, maxEv100: ev.y, compensation: ev.z, colorGain: gain,
                             colorPower: power, filmCurve: film, saturation: saturation}
    if not localContrast.isEmpty()
    {
        let local = try vector3(localContrast, {}, "PRISM_lighting", "localContrast")
        if not Math.isFinite(local.x + local.y + local.z) or
           local.x < 0 or
           local.y < 0 or
           local.z <= 0 or
           local.x > 2 or
           local.y > 2 or
           local.z > 2
        {
            fail invalidError("glTF local contrast needs three scales from zero to two and positive detail")
        }

        meter.localContrast = local
    }

    if not shadows.isEmpty()
    {
        if shadows.count != 7
        {
            fail invalidError("glTF shadow correction needs a luminance limit, three gains and three exponents")
        }

        for value in shadows
        {
            if not Math.isFinite(value) or value <= 0 or value > 65504
            {
                fail invalidError("glTF shadow correction needs positive values up to 65504")
            }
        }

        meter.shadowRange = shadows[0]
        meter.shadowGain  = {shadows[1], shadows[2], shadows[3]}
        meter.shadowPower = {shadows[4], shadows[5], shadows[6]}
    }

    return meter
}
