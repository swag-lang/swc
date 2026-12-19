using Core

#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    var ogl:      OglDevice
    ogl.setOffscreen()
    let renderer: IDevice = ref ogl
    var context = expect renderer.createContext(null, 64, 64)
    defer renderer.deleteContext(ref context)
    renderer.setCurrentContext(context)
    renderer.init()
    assertFractionalSourceScene(renderFractionalSourceScene(renderer))
    for factor in [2, 3]
    {
        assertResolvePaddingScene(renderResolvePaddingScene(renderer, factor))
    }
}
