#global internal

using Core, Core.Math

// Renders the scenes of a test on a device that checks the shaders. They share a renderer, which filters its environment when it starts.
struct LightTrial
{
    device:   *CpuDevice
    renderer: *Renderer
}

impl LightTrial
{
    // Renders `scene`, which must show, and returns its image.
    mtd render(scene: *const Prism.Scene, settings: RenderSettings, loc = #callerlocation)->Pixel.Image
    {
        let image = expect renderImage(.device, .renderer, scene, lightingCamera(), settings, 96, 1, check: false)
        discard requireVisibilityPath(.renderer, settings.screenSpace.enabled, settings.visibilityBuffer)
        var lit: u32
        for y in image.height
        {
            for x in image.width
            {
                let color = image.pixelColor(x, y)
                lit += color.r > 8 or color.g > 8 or color.b > 8 ? 1 : 0
            }
        }

        Swag.require(lit > image.width * image.height / 4, "the scene shows", loc)
        return image
    }
}

// Returns settings without shadows.
func openSettings()->RenderSettings
{
    var result = lightingSettings()
    result.shadows.enabled = false
    return result
}

// Returns the ground and the sphere of the lighting tests, with a map whose colors change, under a sun, a lamp and a spot.
func layeredScene()->Scene
{
    let sun    = Light{kind: .Directional, intensity: 2, color: {1, 0.95, 0.85}}
    let lamp   = Light{kind: .Point, intensity: 14, color: {1, 0.8, 0.6}, radius: 0.1}
    let spot   = Light{kind: .Spot, intensity: 40, color: {0.6, 0.8, 1}, innerConeAngle: Angle.fromDegrees(20), outerConeAngle: Angle.fromDegrees(35)}
    var result = lightingScene([sun, lamp, spot], [lightAt({-2, 3, 2}, {0, 0, 0}), Matrix4x4.createTranslation({1.4, 2, 1}), lightAt({-1.5, 2.5, -1}, {0, 0.2, 0})])
    var texels: [16 * 16] [4] u8
    for y in 16
    {
        for x in 16
        {
            texels[y * 16 + x] = [cast(u8, 255 - x * 9), cast(u8, 100 + y * 10), 200, cast(u8, 120 + (x + y) * 4)]
        }
    }

    result.images.add(Pixel.Image.create(16, 16, .RGBA8, Swag.makeSlice(cast(*const u8, ref texels), #sizeof(texels))))
    result.samplers.add(Sampler{wrapS: .MirroredRepeat})
    result.textures.add(Texture{image: 0, sampler: 0})
    for ref primitive in result.meshes[0].primitives
    {
        var coordinates: Array!{Vector2}
        for place in primitive.positions
        {
            coordinates.add({place.x * 0.7 + place.y * 0.3, place.z * 0.7 - place.y * 0.4})
        }

        primitive.texCoordSets.add(#move coordinates)
    }

    return result
}

// Returns a rough gray that is no metal, for the layers over it.
func bodyOf(roughness: f32 = 0.4)->Material => Material{baseColor: {0.8, 0.6, 0.5, 1}, metallic: 0, roughness: roughness}

func readMaps(material: *Material, slots: [..] const TextureSlot)
{
    for slot in slots
    {
        material.setTexture(slot, {texture: 0})
    }
}
