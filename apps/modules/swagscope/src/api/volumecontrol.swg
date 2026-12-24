#global public
#global namespace Viewer

using Core, Gui

private const VolumeSliderWidth = 88.0     // Length of the slider, knob included.
private const VolumeSliderGap   = 6.0      // Air between the mute cell and the slider.
private const VolumeEndInset    = 12.0     // Air after the slider, which has no cell of its own to provide it.

// The mute button and the volume slider at the trailing end of a player's transport.
//
// The viewer keeps the volume and says what to show; every gesture goes back to it through a
// callback. The slider answers while the sound is muted, and moving it lets the sound be heard
// again at the chosen level.
struct VolumeControl
{
    public using wnd: Wnd     // Layout and visibility of the whole control.

    late
    {
        muteButton: *IconButton
        slider:     *Slider

        toggleMute: func||()        // Silences the sound, or lets it be heard again.
        setVolume:  func||(f32)     // Applies a level from 0 to 1.
        stepVolume: func||(s32)     // Raises the level by one step, or lowers it for a negative direction.
    }

    volume:    f32 = 1     // The exact level shown; the slider rounds it to its own step.
    isMuted:   bool
    isShowing: bool     // The viewer is moving the slider, so its change is not a gesture.
}

impl VolumeControl
{
    // Creates the control under `parent`, disabled until the viewer reports a sound to act on.
    //
    // The callbacks are kept with the control and run on the GUI thread. The caller owns its
    // docking, and calls [[Viewer.VolumeControl.fit]] when the room changes.
    func create(parent: *Wnd, toggleMute: func||(), setVolume: func||(f32), stepVolume: func||(s32))->*VolumeControl
    {
        let metrics     = parent.themeMetrics()
        with let result = Wnd.create!{VolumeControl}(parent, "scope.volume", Math.Rectangle{0, 0, fullWidth(metrics), themeActionButtonSize(metrics)})
        {
            .backgroundStyle = .Transparent
            .toggleMute      = toggleMute
            .setVolume       = setVolume
            .stepVolume      = stepVolume
        }

        with result.muteButton = createActionButton(result, .Volume, .Toggle)
        {
            .setCheckIndicator(.Ink)
            .sigCheckedChanged += func|control = result|(_) { control.toggleMute() }
        }

        with result.slider = Slider.create(result, {0, 0, VolumeSliderWidth, metrics.slider_Height})
        {
            .setBounds(0, 1, VolumeStep)
            .setValueWithoutGesture(1)
            .sigChanged += func|control = result|(slider) { control.moveTo(slider.value()) }
        }

        result.setReady(false)
        result.retranslate()
        result.arrange()
        return result
    }

    // Returns the width of the control with its slider.
    func fullWidth(metrics: *const ThemeMetrics)->f32 => themeActionButtonSize(metrics) + VolumeSliderGap + VolumeSliderWidth + VolumeEndInset

    // Enables both parts once there is a sound to act on.
    mtd setReady(ready: bool)
    {
        .muteButton.enable(ready)
        .slider.enable(ready)
    }

    // Shows the level the viewer has applied, from 0 to 1.
    mtd showVolume(volume: f32)
    {
        .volume    = volume
        .isShowing = true
        defer .isShowing = false
        .slider.setValueWithoutGesture(volume)
    }

    // Shows whether the viewer has silenced its sound.
    mtd showMuted(muted: bool)
    {
        .isMuted = muted
        .muteButton.setChecked(muted)
        .muteButton.setIcon(.theme().icon(muted ? .VolumeMute : .Volume, themeActionIconSize(.themeMetrics())))
    }

    // Reports whether one step up, or down for a negative `direction`, would change the level.
    mtd canStep(direction: s32)->bool => .muteButton.isEnabled() and (direction > 0 ? .volume < 1 : .volume > 0)

    // Reports whether the slider stands in the transport.
    mtd showsSlider()->bool => .isLocallyVisible() and .slider.isLocallyVisible()

    // Shows what `room` holds: both parts, the mute button alone, or nothing.
    mtd fit(room: f32)
    {
        let metrics = .themeMetrics()
        let full    = fullWidth(metrics)
        let button  = themeActionButtonSize(metrics)
        .show(room >= button)
        .slider.show(room >= full)
        .resize(room >= full ? full : button, .position.height)
    }

    // Shows what the row of `parent` leaves free beside its other visible docked controls.
    mtd fitRow()
    {
        let row = unwrap .parent
        spaceIconRow(row)
        var room = row.position.width - .margin.x - .margin.z
        for child in row.children where child != cast(*Wnd, me) and child.isLocallyVisible()
        {
            if child.dockStyle == .Left or child.dockStyle == .Right
            {
                room -= child.position.width + child.margin.x + child.margin.z
            }
        }

        .fit(room)
    }

    // Offers mute and volume in the option sheet of a player whose transport has no room for the
    // slider. A transport that shows it already says both.
    mtd addOptionRows(page: *OptionSheet.Page)
    {
        if .showsSlider()
        {
            return
        }

        let strings = appStrings()
        page.addToggle(strings.cmd_Mute,
                       .isMuted,
                       func|control = me|(_) { control.toggleMute() },
                       disabled: not .muteButton.isEnabled(),
                       icon: .theme().icon(.VolumeMute, themeRowIconSize(.themeMetrics())))
        page.addStepper(strings.ui_Volume,
                        zoomText(cast(u32, Math.round(.volume * 100))),
                        func|control = me|(step) { control.stepVolume(step) },
                        .canStep(-1),
                        .canStep(1))
    }
}

private impl VolumeControl
{
    // The level changes before the sound comes back, so the former one is never heard.
    mtd moveTo(volume: f32)
    {
        if .isShowing
        {
            return
        }

        .setVolume(volume)
        if .isMuted
        {
            .toggleMute()
        }
    }

    mtd retranslate()
    {
        .muteButton.setToolTip(appStrings().ui_TipMute, Input.formatKeyShortcut(.None, .M))
        .slider.toolTip     = appStrings().ui_Volume
    }

    mtd arrange()
    {
        let room   = .clientRect()
        let button = themeActionButtonSize(.themeMetrics())
        let height = .slider.position.height
        .muteButton.setPosition({0, room.vertCenter() - button * 0.5, button, button})
        .slider.setPosition({button + VolumeSliderGap, room.vertCenter() - height * 0.5, VolumeSliderWidth, height})
    }
}

private impl IWnd for VolumeControl
{
    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        if .slider != null
        {
            .arrange()
        }
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .LanguageChanged
        {
            .retranslate()
        }

        .wnd.IWnd.onNotifyEvent(evt)
    }
}
