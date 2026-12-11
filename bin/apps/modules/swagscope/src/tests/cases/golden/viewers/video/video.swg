#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Pixel, Gui, Video, Audio, Viewers

// Bright, middle, and dark bands: the subtitle text has to stay readable over each picture.
struct SubtitleBackdropProbe
{
    using wnd: Wnd
}

impl IWnd for SubtitleBackdropProbe
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        let rect    = .clientRect()
        let band    = Math.floor(rect.width / 3)
        painter.fillRect(0, 0, band, rect.height, Color.fromArgb(0xFFF2EFE6))
        painter.fillRect(band, 0, band, rect.height, Color.fromArgb(0xFF8A8F96))
        painter.fillRect(2 * band, 0, rect.width - 2 * band, rect.height, Color.fromArgb(0xFF101418))
    }
}

func assertVideoTimelineEndpoints(light: bool, golden: string)
{
    var host: Testing.HeadlessHost
    host.setup(420, 90)
    host.root.backgroundStyle = .Application
    if light
    {
        host.theme.setLight()
    }
    else
    {
        host.theme.setDark()
    }

    host.notify(.ThemeChanged)

    let start = Wnd.create!{Film.VideoTimeline}(ref host.root, {24, 12, 372, 24})
    let end   = Wnd.create!{Film.VideoTimeline}(ref host.root, {24, 54, 372, 24})
    start.setBounds(0, 100, 0)
    end.setBounds(0, 100, 0)
    start.setValueWithoutGesture(0)
    end.setValueWithoutGesture(100)
    let room = start.clientRect()
    Swag.require(start.positionOf(0) - room.x >= 7.99)
    Swag.require(room.right() - end.positionOf(100) >= 7.99)
    host.root.applyLayout()

    var image = host.render(ref host.root)
    Pixel.Testing.assertImageGolden(ref image, golden)
}

func assertSubtitleEffect(effect: Film.SubtitleEffect, size: Film.SubtitleSize, dpiScale: f32, golden: string)
{
    let savedSettings = Film.g_SubtitleSettings
    defer Film.g_SubtitleSettings = savedSettings
    Film.g_SubtitleSettings        = {}
    Film.g_SubtitleSettings.effect = effect
    Film.g_SubtitleSettings.size   = size

    var host: Testing.HeadlessHost
    host.setup(900, 240, dpiScale)
    let backdrop = Wnd.create!{SubtitleBackdropProbe}(ref host.root)
    backdrop.dockStyle = .Center
    let overlay = Film.SubtitleOverlay.create(backdrop)
    overlay.setSubtitle("Vous ne passerez pas, dit Gandalf.\nTout le monde descend, Jérôme !")
    host.root.applyLayout()

    var image = host.render(ref host.root)
    Pixel.Testing.assertImageGolden(ref image, golden)
}

// Film shares the window title and bottom facts. Moving the pointer shows the transport and
// time preview over the picture without changing its bounds.
#[Swag.TestTag("golden")]
#test
{
    let savedHints = Film.g_PlaybackHintUses
    defer Film.g_PlaybackHintUses = savedHints
    Film.g_PlaybackHintUses = 3
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, videoMatroskaFixturePath(), false)
    let view   = assume cast(*Film.Panel, window.instances[window.activeChoiceIndex].view)

    // The film names itself on the strip's chip with its cross, shares the statistics, and the
    // transport can clear the picture.
    Swag.require(host.surfaceWnd.titleHidden and
                 window.cellCaption.isVisible() and
                 window.cellCaption.close.isVisible())
    waitForVideoFrame(view)
    waitForVideoAudio(view, 2)
    pinVideoFrame(view, 5)
    view.stopTimer(ref view.timer)
    view.timeline.setBuffered(cast(f32, view.frameSeconds(19)))
    view.timeline.setValueWithoutGesture(cast(f32, view.elapsed))
    window.concealViewerBar()
    Swag.require(not window.viewerBar.isVisible())
    host.settleAnimations(window, 4)

    var rest = host.render(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref rest, "viewer.video.ink")

    // The first movement brings the veils, the next one reads a time on the timeline.
    let timeline   = view.timeline.surfaceRect()
    let trackX     = timeline.x + 8
    let trackWidth = timeline.width - 16
    host.moveMouse(Math.Point{trackX + trackWidth * 0.6, timeline.vertCenter()})
    host.moveMouse(Math.Point{trackX + trackWidth * 0.62, timeline.vertCenter()})
    view.veilsHeld = true
    host.settleAnimations(window, 4)
    var hover = host.render(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref hover, "viewer.video.hover.ink")

    // Muting leaves the chosen level in place while the volume control turns inactive.
    view.setMuted(true)
    Swag.require(not view.volumeSlider.isEnabled())
    var muted = host.renderSettled(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref muted, "viewer.video.muted.ink")
    view.setMuted(false)

    // Returning to Explorer adds a leading action; the film's chip stays centred in the strip.
    window.returnExplorerCaptionButton.show()
    Swag.require(host.surfaceWnd.titleHidden and window.cellCaption.isVisible())
    var returning = host.renderSettled(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref returning, "viewer.video.return.ink")
}

// The playhead and its outline stay whole when the track is at its first or last frame.
#[Swag.TestTag("golden")]
#test
{
    assertVideoTimelineEndpoints(false, "viewer.video.timeline.endpoints.encre")
}

// Every readability effect over every kind of picture. The outline and the shadow keep their
// proportions from the normal size to the largest one on a high-density screen, and the
// backdrop of two lines is one shape, with no darker band where the lines meet.
#[Swag.TestTag("golden")]
#test
{
    assertSubtitleEffect(.Outline, .Normal, 1, "viewer.video.subtitle.outline")
    assertSubtitleEffect(.Shadow, .Normal, 1, "viewer.video.subtitle.shadow")
    assertSubtitleEffect(.Background, .Normal, 1, "viewer.video.subtitle.background")
    assertSubtitleEffect(.None, .Normal, 1, "viewer.video.subtitle.none")
    assertSubtitleEffect(.Outline, .VeryLarge, 1.5, "viewer.video.subtitle.outline.large.hidpi")
    assertSubtitleEffect(.Shadow, .VeryLarge, 1.5, "viewer.video.subtitle.shadow.large.hidpi")
    assertSubtitleEffect(.Background, .VeryLarge, 1.5, "viewer.video.subtitle.background.large.hidpi")
}

// Playback options gather the play mode and speed; the speed page checks the rate in force.
// Their sheet stands on the options button at the minimum viewer width.
#[Swag.TestTag("golden")]
#test
{
    let savedHints = Film.g_PlaybackHintUses
    defer Film.g_PlaybackHintUses = savedHints
    Film.g_PlaybackHintUses = 3
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    var host: Testing.HeadlessHost
    host.setup(ViewerWindow.MinWidth, 450)
    host.setReducedMotion(true)
    host.theme.setDark()
    host.theme.metrics.surfaceWnd_ShadowSize   = 0
    host.theme.metrics.surfaceWnd_CornerRadius = 0
    host.notify(.ThemeChanged)

    with let commands = Wnd.create!{Wnd}(ref host.root, {0, 0, 0, 88})
    {
        .dockStyle       = .Bottom
        .backgroundStyle = .Window
        .padding         = {16, 8, 16, 8}
    }

    var result = openTestViewer(Film.viewerPlugin(), ref host.root, videoMatroskaFixturePath(), commandParent: commands)
    Swag.require(result.view != null)
    let view = assume cast(*Film.Panel, result.view)
    waitForVideoFrame(view)
    waitForVideoAudio(view, 2)
    pinVideoFrame(view, 5)
    view.setPlaybackRate(1.5)

    view.dockStyle = .Center
    host.root.applyLayout()
    host.settleAnimations(ref host.root, 4)

    var rendered: u32
    host.app.sigFrame += func|host = ref host, rendered = ref rendered|(_)
    {
        let sheet = host.capturedOptionSheet()
        if not sheet or deref rendered == 2
        {
            return
        }

        host.finishAnimations()

        if deref rendered == 0
        {
            Swag.require(sheet.page.rows.count == 6 and sheet.page.rows[1].value == "1.5×")
            Swag.require(sheet.page.rows[3].label == Film.texts().cmd_GoToFrame)
            var first = host.render()
            Pixel.Testing.assertImageGolden(ref first, "viewer.video.options")
            Swag.require(sheet.activateRow(Film.texts().ui_OptionSpeed))
            host.finishAnimations()
        }
        else
        {
            Swag.require(sheet.page.rows[5].checked)
            var speeds = host.render()
            Pixel.Testing.assertImageGolden(ref speeds, "viewer.video.options.speed")
            sheet.close()
        }

        deref rendered += 1
    }

    view.showOptions()
    host.app.sigFrame.clear()
    Swag.require(rendered == 2)
}
