#global private

using Core, Core.Math, Viewers.Model.Unreal

#test
{
    var transform = Prism.TextureTransform{scale: {2, 1}, offset: {0.25, 0.125}}
    let center    = Vector2{0.25, 0.125}
    rotateTextureCoordinates(ref transform, center, 0.25)
    Swag.require((transform.apply({0, 0}) - center).length() < 1e-5)
    Swag.require((transform.apply({0.125, 0}) - Vector2{0.25, -0.125}).length() < 1e-5)
    Swag.require((transform.apply({0, 0.25}) - Vector2{0.5, 0.125}).length() < 1e-5)
}

#test
{
    var scene:    Prism.Scene
    var lighting: LightingReader
    let fill = Quaternion.fromAxisAngle({0, 0, 1}, -0.2)
    let sun  = Quaternion.fromAxisAngle({0, 0, 1}, -0.7)
    scene.nodes.add([Prism.Node{rotation: fill}, {rotation: sun}])
    scene.roots.add([0_u32, 1_u32])
    let light = Prism.Light{kind: .Directional}
    expect lighting.addLight(ref scene, 0, {light: light})
    let fillDirection = lighting.daylightDirection(ref scene)
    Swag.require(fillDirection.y > 0)

    expect lighting.addLight(ref scene, 1, {light: light, atmosphereSun: true})
    let sunDirection = lighting.daylightDirection(ref scene)
    Swag.require(sunDirection.y > fillDirection.y)

    scene.nodes[1].rotation = Quaternion.fromAxisAngle({0, 0, 1}, 0.7)
    Swag.require(lighting.daylightDirection(ref scene) == Vector3{})
}

#test
{
    var scene: Prism.Scene
    scene.images.add(Pixel.Image.create(1, 1, .RGBA8, [0_u8, 0, 0, 255]))
    scene.images.add(Pixel.Image.create(1, 1, .RGBA8, [255_u8, 255, 255, 255]))
    scene.textures.add([Prism.Texture{image: 0}, {image: 1}])
    var value = SurfaceValue{blendWeight: {0.5, 0.5, 0.5, 0.5}}
    value.blend.add(SurfaceValue{factor: {1, 1, 1, 1}})
    value.blend.add(SurfaceValue{factor: {1, 1, 1, 1}})
    let mixed    = blendColorImages(ref scene, {texture: 0}, {texture: 1}, ref value)
    let expected = Pixel.linearToSrgbByte(0.5)
    Swag.require(mixed.pixels[0] == expected and mixed.pixels[1] == expected and mixed.pixels[2] == expected)
}
