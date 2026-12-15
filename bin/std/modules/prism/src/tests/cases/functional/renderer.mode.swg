#global if #command == Swag.CompilerCommand.Test
#global private

// Choosing the thumbnail workload leaves the standard renderer defaults available to viewers.
#test
{
    var device: RecordingDevice
    let standard = expect Renderer.create(ref device, {cook: {enabled: false}})
    Swag.require(standard.settings.solarSky.enabled and
                 standard.settings.shadows.enabled and
                 standard.settings.screenSpace.enabled and
                 standard.settings.headlight == 0)
    Swag.require(standard.cooking.textures and standard.cooking.meshes)

    let thumbnail = expect Renderer.create(ref device, {cook: {enabled: false, vulkanBc7: true}, mode: .Thumbnail})
    Swag.require(thumbnail.settings.samples == 1 and
                 not thumbnail.settings.solarSky.enabled and
                 not thumbnail.settings.shadows.enabled and
                 not thumbnail.settings.screenSpace.enabled and
                 thumbnail.settings.headlight == 1)
    Swag.require(not thumbnail.cooking.textures and
                 not thumbnail.cooking.meshes and
                 not thumbnail.cooking.vulkanBc7)
}
