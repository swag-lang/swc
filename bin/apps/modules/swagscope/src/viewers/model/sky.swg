#global internal
#global namespace Viewers.Model

using Core, Core.Errors, Gui, Pixel

private const OvercastSky = #include("../../../datas/overcast-sky.hdr")

struct SkyRequest
{
    file: String
}

func builtInSky()->Image fail => try Image.decode(OvercastSky)

// Returns the illuminance of the strongest visible directional light, in lux.
func directionalIlluminance(scene: *const Prism.Scene)->f32
{
    const Luminance = Math.Vector3{0.2126, 0.7152, 0.0722}
    var pending: Array!{u32}
    pending.add(scene.roots.toSlice())
    var strongest = 0_f32
    while not pending.isEmpty()
    {
        let node = ref scene.nodes[pending.popBack()]
        if not node.visible
        {
            continue
        }

        pending.add(node.children.toSlice())
        if node.light < scene.lights.count
        {
            let light = ref scene.lights[node.light]
            if light.kind == .Directional
            {
                strongest = Math.max(strongest, light.intensity * light.color.dot(Luminance))
            }
        }
    }

    return strongest
}

// Reads a radiance panorama before asking the renderer to replace the current environment.
func readSky(file: string)->Image fail
{
    let extension = String.toLower(Path.extension(file) orelse "")
    if extension != ".hdr" and extension != ".rgbe" and extension != ".exr"
    {
        fail BadParameterError{"A sky needs a Radiance HDR or OpenEXR panorama"}
    }

    var image = try Image.load(file)
    if not image.pixelFormat.isFloat() or image.width < 2 or image.height < 1
    {
        fail BadParameterError{"A sky needs a floating-point panorama"}
    }

    return #move image
}

impl ModelView
{
    mtd loadSkyCommand(arguments: [..] const string) fail
    {
        if .skyLoad.started
        {
            fail BadParameterError{"A sky is already loading"}
        }

        if not arguments.count
        {
            .chooseSky()
            return
        }

        var input: SkyRequest
        discard try CommandLine.parse(ref input, arguments)
        if input.file.isEmpty()
        {
            fail BadParameterError{"Choose a sky with --file"}
        }

        let path = try Path.absolute(input.file)
        if not File.exists(path)
        {
            fail BadParameterError{Errors.mkString(Format.toString("Sky file [%] was not found", path))}
        }

        .skyLoadDiscard = false
        .skyLoad.start(path, ref readSky, me)
    }

    private mtd chooseSky()
    {
        if not .surface
        {
            return
        }

        let strings = texts()
        with var options: FileDlgOptions
        {
            .mode = .SelectFile
            .title = strings.cmd_LoadSky
            .filters.add({strings.ui_SkyFiles, ".hdr;.rgbe;.exr"})
        }

        let dialog = FileDlg.create(.surface, options)
        if dialog.doModal() == Dialog.BtnOk
        {
            let path = dialog.selectedPath()
            catch .loadSkyCommand(["--file", path]) as error
            {
                .showSkyFailure(Errors.message(error))
            }
        }
    }

    mtd finishSkyLoad()
    {
        var image: Image
        let failure = .skyLoad.finish(ref image)
        if .skyLoadDiscard or not .view
        {
            return
        }

        if not failure.isEmpty()
        {
            .showSkyFailure(failure)
            return
        }

        .skyPath = .skyLoad.fileName
        .view.setEnvironment(#move image)
        .settings.environmentBackground = true
        .restoreSceneLighting()
    }

    mtd resetSky() fail
    {
        if not .skyPath.isEmpty()
        {
            var sky = try builtInSky()
            .view!.setEnvironment(#move sky)
            .skyPath.clear()
            .gridChanged()
        }

        .skyLoadDiscard = .skyLoad.started
    }

    private mtd showSkyFailure(message: string)
    {
        if not .skyNotice
        {
            .skyNotice = Toast.create(me)
        }

        .skyNotice.show(texts().ui_SkyLoadFailed, message, .Failure)
    }
}
