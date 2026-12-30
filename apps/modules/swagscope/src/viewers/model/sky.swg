#global internal
#global namespace Viewers.Model

using Core, Core.Errors, Gui, Pixel

struct SkyRequest
{
    #[CommandLine.ArgParams(help: "Panorama to load. Without it, a file is asked for.")]
    file: String
}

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
    let extension = Path.extension(file) orelse ""
    if Latin1.compare(extension, ".hdr", ignoreCase: true) != 0 and
       Latin1.compare(extension, ".rgbe", ignoreCase: true) != 0 and
       Latin1.compare(extension, ".exr", ignoreCase: true) != 0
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
        where ends .children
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
        discard try Commands.parse(ref input, arguments)
        if input.file.isEmpty()
        {
            fail BadParameterError{"Choose a sky with file"}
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
            .mode  = .SelectFile
            .title = strings.cmd_LoadSky
            .filters.add({strings.ui_SkyFiles, ".hdr;.rgbe;.exr"})
        }

        let dialog = FileDlg.create(.surface, options)
        if dialog.doModal() == Dialog.BtnOk
        {
            let path = dialog.selectedPath()
            catch .loadSkyCommand(["file:", path]) as error
            {
                .showSkyFailure(Errors.message(error))
            }
        }
    }

    // Loads the panorama `g_ModelMemory` kept. A sky that is gone leaves the one the model
    // opens with, and the log says so once.
    mtd restoreSky()
    {
        if g_ModelMemory.sky.isEmpty()
        {
            return
        }

        if not File.exists(g_ModelMemory.sky)
        {
            .reportLostSky(g_ModelMemory.sky, "not found")
            return
        }

        .skyRestoring   = true
        .skyLoadDiscard = false
        .skyLoad.start(g_ModelMemory.sky, ref readSky, me)
    }

    // Tells in the log that the kept sky `path` cannot light the model, and forgets it.
    private mtd reportLostSky(path, reason: string)
    {
        let name = Path.fileName(path) orelse path
        let runs: [1] Prism.DebugDraw.HudRun = [{Format.toString("% %, % sky instead", name, reason, .sceneSky.isValid() ? "model" : "built-in")}]
        .view?.postHudMessage({category: "Sky", runs: runs, icon: .Warning, dismissible: true}, Prism.DebugDraw.Hud.Forever)
        g_ModelMemory.sky.clear()
    }

    // Leave authored lighting intact, including a panorama embedded in a scene.
    mtd const usesPanoramaSun()->bool => not .hasSceneLights and not .sceneSky.isValid()

    mtd applySky(image: #move Image)
    {
        if .load.isPending()
        {
            // The complete scene takes this sky too.
            .openingSky = #move image
            if .partial
            {
                var sky = .openingSky
                .view!.setEnvironment(#move sky, extractSun: .usesPanoramaSun())
            }

            return
        }

        .view!.setEnvironment(#move image, extractSun: .usesPanoramaSun())
    }

    mtd finishSkyLoad()
    {
        var image: Image
        let failure   = .skyLoad.finish(ref image)
        let restoring = .skyRestoring
        .skyRestoring = false
        if .skyLoadDiscard or not .view
        {
            return
        }

        if not failure.isEmpty()
        {
            if restoring
            {
                .reportLostSky(.skyLoad.fileName, "unreadable")
                return
            }

            .showSkyFailure(failure)
            return
        }

        .skyPath = .skyLoad.fileName
        .applySky(#move image)
        if restoring
        {
            .gridChanged()
            return
        }

        rememberSky(.skyPath)
        .settings.environmentBackground = true
        .settings.solarSky = false
        .gridChanged()
    }

    mtd resetSky(remember = true) fail
    {
        if remember
        {
            g_ModelMemory.sky.clear()
        }

        let changed = not .skyPath.isEmpty() or not .settings.environmentBackground or .settings.solarSky
        if not .skyPath.isEmpty()
        {
            var sky = .sceneSky.isValid() ? .sceneSky : try builtInSky()
            .applySky(#move sky)
            .skyPath.clear()
        }

        .settings.environmentBackground = true
        .settings.solarSky = false
        .skyLoadDiscard    = .skyLoad.started
        .skyRestoring      = false
        if changed
        {
            .gridChanged(remember)
        }
    }

    // Empties the list of recent skies. The sky that lights the model stays.
    mtd forgetSkies()
    {
        g_ModelMemory.recentSkies.clear()
    }

    // Lights the model with the recent sky at `index`.
    mtd chooseRecentSky(index: u64)
    {
        let recent = ref g_ModelMemory.recentSkies
        if index < recent.count and not Path.equals(.skyPath, recent[index])
        {
            .sendCommand!{SkyRequest}(ModelCommands.LoadSky, {file: recent[index]})
        }
    }

    // Reports whether the sky in use holds absolute radiance: one chosen, or the one of the model.
    mtd const hasOwnSky()->bool => not .skyPath.isEmpty() or .sceneSky.isValid()

    // Returns the name of the sky a model opens with: its own, or the built-in one.
    private mtd const defaultSkyName()->string => .sceneSky.isValid() ? texts().ui_ModelSky : texts().ui_BuiltInSky

    // Returns the name of the sky that lights the model, or of the one on its way.
    mtd skyName()->String
    {
        let path = .skyLoad.started and not .skyLoadDiscard ? .skyLoad.fileName : .skyPath
        if path.isEmpty()
        {
            return String.from(.defaultSkyName())
        }

        return String.from(Path.fileName(path) orelse path)
    }

    // Fills the page of the skies: the one the model opened with, the recent ones, then a file to choose.
    mtd describeSkyOptions(page: *OptionSheet.Page)
    {
        let strings = texts()
        let reset   = .sendComputeCommandStateEvent(ModelCommands.ResetSky)
        page.addChoice(.defaultSkyName(),
                       .settings.environmentBackground and
                       not .settings.solarSky and
                       .skyPath.isEmpty() and
                       not .skyLoad.started,
                       func|view = me|() { view.sendCommandEvent(ModelCommands.ResetSky) },
                       disabled: reset.disabled)
        let recent = ref g_ModelMemory.recentSkies
        if not recent.isEmpty()
        {
            page.addHeading(strings.ui_RecentSkies)
            for index in recent.count
            {
                let path  = ref recent[index]
                let found = File.exists(deref path)
                page.addChoice(Path.fileName(deref path) orelse deref path,
                               Path.equals(.skyPath, deref path),
                               func|view = me, index|() { view.chooseRecentSky(index) },
                               detail: found ? null : strings.ui_SkyNotFound,
                               disabled: not found)
            }
        }

        let load = .sendComputeCommandStateEvent(ModelCommands.LoadSky)
        page.addAction(load.name, func|view = me|() { view.sendCommandEvent(ModelCommands.LoadSky) }, disabled: load.disabled, closesSheet: true, icon: load.icon)
        if not recent.isEmpty()
        {
            page.addCommand(ModelCommands.ForgetSkies, me)
        }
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
