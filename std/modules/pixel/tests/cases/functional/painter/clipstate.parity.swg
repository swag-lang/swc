#global #[Swag.StrictSafety]

#global private

using Swag, Core

#[Swag.TestTag("functional.pixel.clip.state.parity")]
#test
{
    var cpu: RenderCpu
    cpu.begin(48, 32)
    let renderer: IRenderer = ref cpu
    var painter = Painter.create(renderer)
    painter.begin()
    paintClipStateTransitionScene(ref painter)
    painter.end()
    expect painter.render()
    renderer.end()
    var image = cpu.surfaceImage()
    Swag.require(image.isValid())
    Swag.require(image.pixelColor(0, 0) == Color.fromArgb(Argb.Blue))
    Swag.require(image.pixelColor(2, 2) == Color.fromArgb(Argb.Red))
    Swag.require(image.pixelColor(16, 2) == Color.fromArgb(Argb.Green))
    Swag.require(image.pixelColor(17, 3) == Color.fromArgb(Argb.Yellow))
    Swag.require(image.pixelColor(28, 16) == Color.fromArgb(Argb.White))
    Swag.require(image.pixelColor(29, 17) == Color.fromArgb(Argb.Cyan))
    Swag.require(image.pixelColor(35, 16) == Color.fromArgb(Argb.White))
    Swag.require(image.pixelColor(36, 16) == Color.fromArgb(Argb.Magenta))
    Swag.require(image.pixelColor(43, 23) == Color.fromArgb(Argb.Magenta))
    Swag.require(image.pixelColor(44, 16) == Color.fromArgb(Argb.Black))
    Swag.require(hashImage(ref image) == 5481338247412532058_u64)
}
