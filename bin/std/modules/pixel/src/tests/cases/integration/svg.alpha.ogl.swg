#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Ogl

// The one-matte optimization must preserve the GPU overload's coverage as well.
#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    var window = expect Env.createWindow({identifier: "svg-white-mask-test", title: "SVG white mask test", width: 96, height: 80})
    expect window.showOffScreen()
    var ogl:      RenderOgl
    let renderer: IRenderer = ref ogl
    var context = expect renderer.createContext(window.nativeRenderHandle(), 96, 80)
    defer renderer.deleteContext(ref context)
    renderer.setCurrentContext(context)
    renderer.init()
    assertSvgMaskRaster(renderer, 256, "white")
    assertSvgMaskRaster(renderer, 256, "black")

    for mode in ["meet", "slice", "none"]
    {
        let fileName = Format.toString("svg.root.aspect.%.svg", mode)
        let source   = expect File.readAllText(getTestFixturePath(fileName.toString()))
        let drawing  = expect Svg.Drawing.parse(source.toString())
        let gpu      = drawing.rasterize(renderer, 96, 48, 2)
        let cpu      = drawing.rasterize(96, 48, 2)
        Swag.require(gpu.isValid() and cpu.isValid())
        for y in 48
        {
            for x in 96
            {
                let expected = cpu.pixelColor(x, y)
                let actual   = gpu.pixelColor(x, y)
                Swag.require(expected.a ? actual == expected : actual.a == 0)
            }
        }
    }

    // A rejected tile allocation must return an invalid image, never dereference empty pixels.
    let drawing = expect Svg.Drawing.parse("<svg width='8' height='8'><rect width='8' height='8' fill='white'/></svg>")
    glScissor(0, 0, 1, -1)
    let failed = drawing.rasterize(renderer, 8, 8)
    Swag.require(not failed.isValid() and glGetError() == GL_NO_ERROR)
    let recovered = drawing.rasterize(renderer, 8, 8)
    Swag.require(recovered.isValid())
}
