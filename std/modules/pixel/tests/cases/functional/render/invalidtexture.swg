#global #[Swag.StrictSafety]
using Swag, Core

#test
{
    var renderer: RenderCpu
    let render:   IRenderer = ref renderer

    var image: Image
    let texture = render.addImage(image)
    Swag.require(not texture.isValid())
    Swag.require(texture.width == 0 and texture.height == 0)
}
