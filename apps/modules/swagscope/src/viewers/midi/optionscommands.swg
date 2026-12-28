#global internal
#global namespace Viewers.Midi

using Core, Gui

const Configure = "scope.midi.configure"

struct MidiOptions
{
    #[CommandLine.ArgParams(help: "Number of the track to show, from 1, or all.")]
    track: String

    #[CommandLine.ArgParams(help: "What the colors of the notes tell apart.")]
    mode: RollMode

    #[CommandLine.ArgParams(help: "How the pitches are written.")]
    pitchLabels: PitchLabelMode

    #[CommandLine.ArgParams(help: "Choice of keyboard width, from 0.")]
    keyboardWidth: u32

    #[CommandLine.ArgParams(help: "Mark the notes of the key signature.")]
    scaleHighlight: bool
}

impl Panel
{
    mtd setNamedOptions(arguments: [..] const string)
    {
        var options: MidiOptions
        let parsed = catch Commands.parse(ref options, arguments)
        {
            return
        }
        if parsed.isSet(ref options.track) or parsed.isSet(ref options.mode)
        {
            if not .hasRoll()
            {
                return
            }
        }

        var track = Swag.U32.Max
        if parsed.isSet(ref options.track) and options.track != "all"
        {
            let number = catch StrConv.toU32(options.track)
            {
                return
            }
            if not number or number > .roll.document.tracks.count
            {
                return
            }

            track = number - 1
        }

        if parsed.isSet(ref options.keyboardWidth) and options.keyboardWidth >= KeyboardWidths.count
        {
            return
        }

        if parsed.isSet(ref options.track)
        {
            .roll.setTrack(track)
        }

        if parsed.isSet(ref options.mode)
        {
            .roll.setMode(options.mode)
        }

        if parsed.isSet(ref options.pitchLabels)
        {
            .setPitchLabelMode(options.pitchLabels)
        }

        if parsed.isSet(ref options.keyboardWidth)
        {
            .setKeyboardWidthMode(options.keyboardWidth)
        }

        if parsed.isSet(ref options.scaleHighlight)
        {
            .setScaleHighlight(options.scaleHighlight)
        }
    }

    mtd describeOptionCommands(entries: *Viewer.LensEntries)
        where entries.invoke keeps me
    {
        entries.addArgumentCommand(Configure,
                                   appStrings().cmd_Options,
                                   .Options,
                                   func|view = me|(args) { view.setNamedOptions(args) },
                                   list: false,
                                   argumentHelp: "Use track: with a one-based number or all, mode: with Pitches or Tracks, pitchLabels: with Scientific or MidiNumber, keyboardWidth: with a zero-based choice, or scaleHighlight: true or false.",
                                   argumentType: MidiOptions)
        if entries.query.isEmpty() and entries.prefix == .None
        {
            return
        }

        let local = texts()
        if .hasRoll()
        {
            entries.addInvocation(Configure, ["track: all"], local.ui_AllTracks, .AudioTracks, checked: .roll.selectedTrack == Swag.U32.Max)
            for track, index in .roll.document.tracks
            {
                let title = Format.toString("% · %", local.ui_Track, track.name)
                entries.addOptionInvocation(Configure, "track", Format.toString("%", index + 1), title, .AudioTracks, checked: .roll.selectedTrack == index)
            }

            entries.addInvocation(Configure, ["mode: Tracks"], local.ui_ByTrack, .Outline, checked: .roll.mode == .Tracks)
            entries.addInvocation(Configure, ["mode: Pitches"], local.ui_ByPitch, .Outline, checked: .roll.mode == .Pitches)
        }

        for mode in [PitchLabelMode.Scientific, .MidiNumber]
        {
            let token = Viewer.enumOption("pitchLabels", mode)
            entries.addInvocation(Configure, [token.toString()], pitchLabelText(mode), .LineNumbers, checked: .pitchLabelMode == mode)
        }

        for width in KeyboardWidths.count
        {
            let index = cast(u32, width)
            let title = Format.toString("% · %", local.ui_KeyboardWidth, keyboardWidthText(index))
            entries.addOptionInvocation(Configure, "keyboardWidth", Format.toString("%", index), title, .FitWidth, checked: .keyboardWidthMode == index)
        }

        entries.addInvocation(Configure, ["scaleHighlight: true"], Format.toString("% · %", local.ui_ScaleHighlight, local.ui_On), .Appearance, checked: .scaleHighlight)
        entries.addInvocation(Configure, ["scaleHighlight: false"], Format.toString("% · %", local.ui_ScaleHighlight, local.ui_Off), .Appearance, checked: not .scaleHighlight)
    }
}
