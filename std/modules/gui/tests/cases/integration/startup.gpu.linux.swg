#global if #os == Swag.TargetOs.Linux
#global private

using Core

private const TypedStartupPeer     = "--gui-vulkan-startup-typed"
private const WindowStartupPeer    = "--gui-vulkan-startup-window"
private const CanvasStartupPeer    = "--gui-vulkan-startup-canvas"
private const MissingDriverMessage = "No usable Vulkan driver could create a Vulkan 1.3 instance"

#[Swag.Shader(.Fragment)]
func startupCanvasShader(_: Gpu.Canvas.Frame, #[Swag.StageInput] _: Gpu.Canvas.Point)->Gpu.Canvas.F32x4 => [1, 0, 0, 1]

#premain
{
    if Env.hasArgument(TypedStartupPeer)
    {
        var app: Application
        expect app.useVulkan()
        catch { discard try app.createSurface(40, 40, 160, 128, .NoShadow) } as error
        {
            if error is Gpu.VulkanStartupError as startup
            {
                Swag.require(startup.reason == .NoDriver)
                Swag.require(app.renderer == null and app.vulkanDevice() == null and app.surfaces.isEmpty())
                reportStartupError("Typed startup probe", error, nativeDialog: false)
                Env.exit(37)
            }
        }

        Env.exit(90)
    }

    if Env.hasArgument(WindowStartupPeer)
    {
        Application.runSurface(40, 40, 160, 128, "Window startup probe", vulkan: true)
        Env.exit(91)
    }

    if Env.hasArgument(CanvasStartupPeer)
    {
        Canvas.run("Canvas startup probe", Swag.shaderOf(startupCanvasShader), {width: 160, height: 128, vulkan: true})
        Env.exit(92)
    }
}

#[Swag.TestTag("integration.desktop.vulkan.startup")]
#test
{
    Swag.require(not Swag.jit(), "run the startup test with a native test executable")
    Swag.require(Env.variable("SWAG_TEST_ISOLATED_X11") == "1", "native GUI integration requires an isolated X11 server")
    var environment     = Env.currentEnvironment()
    let missingManifest = Path.combine(Env.executablePath(), "missing-icd.json")
    environment.set("VK_DRIVER_FILES", missingManifest.toString())
    environment.remove("VK_ADD_DRIVER_FILES")
    environment.remove("VK_LOADER_DEBUG")

    let typed = expect Env.runProcess({fileName: Env.executablePath(), arguments: [TypedStartupPeer], environment: ref environment,
                                       standardOutput: .Pipe, standardError: .Pipe})
    Swag.require(typed.exitCode() == 37, typed.standardError())
    Swag.require(typed.standardError() == Format.toString("Typed startup probe could not start. %\n", MissingDriverMessage).toString())

    let window = expect Env.runProcess({fileName: Env.executablePath(), arguments: [WindowStartupPeer, "swag.smoke=1"], environment: ref environment,
                                        standardOutput: .Pipe, standardError: .Pipe})
    Swag.require(window.exitCode() == 1, window.standardError())
    Swag.require(window.standardError() == Format.toString("Window startup probe could not start. %\n", MissingDriverMessage).toString())

    let canvas = expect Env.runProcess({fileName: Env.executablePath(), arguments: [CanvasStartupPeer, "swag.smoke=1"], environment: ref environment,
                                        standardOutput: .Pipe, standardError: .Pipe})
    Swag.require(canvas.exitCode() == 1, canvas.standardError())
    Swag.require(canvas.standardError() == Format.toString("Canvas startup probe could not start. %\n", MissingDriverMessage).toString())
}
