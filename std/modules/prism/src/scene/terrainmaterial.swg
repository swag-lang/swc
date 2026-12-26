#global public

using Core

// Four opaque PBR layers mixed by the RGBA vertex weights of a terrain mesh.
//
// A layer uses its base color, metallic-roughness and normal textures and factors. The linear
// red channel of the metallic-roughness texture contains height when height blending is used.
// Supply UV0 and a tangent frame for the maps. Zero paint weights select the first layer.
struct TerrainMaterial
{
    public
    {
        layers:          [4] u32 = [NoMaterial, NoMaterial, NoMaterial, NoMaterial]     // Material indices in the same scene, followed by unused entries.
        heightBlend:     f32     = 1     // Height influence in [0, 4], with zero for paint weights alone.
        triplanarPeriod: u32             // World meters in a triplanar repeat, equal to the terrain cook period. Zero uses UV0 alone.
        macroVariation:  f32             // Fractional albedo variation in [0, 0.5] across broad patches. Cook terrain with this value enabled.
    }
}

internal impl Scene
{
    mtd const validateTerrainMaterials() fail
    {
        for ref material in .materials
        {
            if material.terrain.layers[0] == NoMaterial
            {
                for layer in material.terrain.layers where layer != NoMaterial
                {
                    fail Errors.BadParameterError{"terrain material layers must start at the first palette entry"}
                }

                continue
            }

            if material.alphaMode != .Opaque or
               material.transmission != 0 or
               material.diffuseTransmission.factor != 0 or
               material.parallaxDepthUv != 0 or
               material.unlit or
               material.textureMask() or
               not Math.isFinite(material.terrain.heightBlend) or
               material.terrain.heightBlend < 0 or
               material.terrain.heightBlend > 4 or
               not Math.isFinite(material.terrain.macroVariation) or
               material.terrain.macroVariation < 0 or
               material.terrain.macroVariation > 0.5
            {
                fail Errors.BadParameterError{"invalid layered terrain material"}
            }

            var ended = false
            for layer in material.terrain.layers
            {
                if layer == NoMaterial
                {
                    ended = true
                    continue
                }

                if ended or layer >= .materials.count
                {
                    fail Errors.BadParameterError{"invalid terrain material layer index"}
                }

                let source = ref .materials[layer]
                if source.terrain.layers[0] != NoMaterial or
                   source.alphaMode != .Opaque or
                   source.unlit or
                   source.transmission != 0 or
                   source.diffuseTransmission.factor != 0 or
                   source.parallaxDepthUv != 0
                {
                    fail Errors.BadParameterError{"terrain layers must be opaque PBR materials"}
                }

                for slot in [TextureSlot.BaseColor, .MetallicRoughness, .Normal]
                {
                    let map = source.texture(slot)
                    if map.isPresent() and (map.texCoord != 0 or .imageOf(map) >= .images.count)
                    {
                        fail Errors.BadParameterError{"terrain layers require valid UV0 textures"}
                    }
                }
            }
        }
    }
}
