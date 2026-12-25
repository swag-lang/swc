using Core, Gui, Pixel

// The share of a long operation that is done, set as a huge figure with its percent sign beside it.
//
// It is the fact the reader came to the page for, so it is set large, and the sign is set smaller
// and fainter on the same baseline: the number is what is read.
struct ProgressFigure
{
    using wnd: Wnd

    percent: s32
}

impl ProgressFigure
{
    const NumberSize = 96_u32
    const SignSize   = 40_u32
    const SignGap    = 12_f32

    // Creates the figure in `parent`, at zero.
    func create(parent: *Wnd)->*ProgressFigure
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
        where ends parent.children
    {
        let height      = parent.theme().createDefaultFont(NumberSize, .Light).height
        with let result = Wnd.create!{ProgressFigure}(parent, Math.Rectangle{0, 0, 0, Math.ceil(height)})
        {
            .backgroundStyle = .Transparent
        }

        return result
    }

    // Shows `percent`.
    mtd setPercent(percent: s32)
    {
        if .percent == percent
        {
            return
        }

        .percent = percent
        .invalidate()
    }
}

impl IWnd for ProgressFigure
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        let colors  = .themeColors()
        let room    = .clientRect()
        let number  = .theme().createDefaultFont(NumberSize, .Light)
        let sign    = .theme().createDefaultFont(SignSize, .Light)
        let text    = Format.toString("%", .percent)

        let baseline = room.y + number.ascent
        painter.drawString(room.x, room.y, text, number, colors.text)
        let x = room.x + Painter.measureString(text, number).width + SignGap
        painter.drawString(x, baseline - sign.ascent, "%", sign, colors.faintText)
    }
}

// The page that follows a creation, a resize or a camouflage refresh while it runs.
//
// The container's name, the share done as a huge figure over an Arc line, what is being done
// beside a mono reading of how far and how long, a sentence saying why it takes this long, and
// the one way to stop it. Nothing else is on screen: the work is the page.
struct ProgressPage
{
    using wnd: Wnd

    late
    {
        window:   *MainWindow
        column:   *StackLayoutCtrl
        fileName: *Label
        figure:   *ProgressFigure
        bar:      *ProgressBar
        line:     *Wnd
        what:     *Label
        reading:  *Label
        help:     *Label
        stop:     *PushButton
    }

    stage:       StatusMessage
    done:        u64
    total:       u64
    secondsLeft: u64
}

impl ProgressPage
{
    const BarHeight = 4_f32      // Height of the Arc line.
    const LineGap   = 16_f32     // Air between the figure, the line, the reading and the sentence.
    const StopGap   = 32_f32     // Air before the way to stop.

    // Creates the page in `window`, hidden.
    func create(window: *MainWindow)->*ProgressPage
    {
        with let result = Wnd.create!{ProgressPage}(window, "vault.progress")
        {
            .window          = window
            .dockStyle       = .Center
            .backgroundStyle = .Transparent
            .hide()
        }

        result.column = createPageColumn(result)

        with result.fileName = Label.create(result.column, "", {}, null, .SecondaryText | .AutoHeight)
        {
            .setTextAlignment(.Left, .Top)
            .style.setFont(result.theme().createDefaultFont(15), .Regular)
        }

        with result.figure = ProgressFigure.create(result.column)
        {
            .margin.y = LineGap
        }

        with result.bar = ProgressBar.create(result.column, Math.Rectangle{0, 0, 0, BarHeight})
        {
            .margin.y = LineGap
        }

        with result.line = Wnd.create!{Wnd}(result.column, Math.Rectangle{0, 0, 0, NoticeLine.Height})
        {
            .backgroundStyle = .Transparent
            .margin.y        = LineGap
        }

        with result.what = Label.create(result.line, "", {}, null, .SecondaryText)
        {
            .setTextAlignment(.Left, .OpticalCenter)
        }

        with result.reading = Label.create(result.line, "", {}, null, .SecondaryText)
        {
            .setTextAlignment(.Right, .OpticalCenter)
            .style.setFont(result.theme().createDefaultFontFs(12), .Regular)
            .style.addStyleSheetColors("label_TextLight $label_TextFaint")
        }

        with result.help = Label.create(result.column, "", {}, null, .WordWrap | .SecondaryText | .AutoHeight)
        {
            .margin.y = LineGap * 2
            .setTextAlignment(.Left, .Top)
            .style.addStyleSheetColors("label_TextLight $label_TextFaint")
        }

        with result.stop = PushButton.create(result.column, appStrings().ui_StopCreating)
        {
            .layoutSpec.alignX = .Start
            .margin.y          = StopGap
            .sigPressed        += func|window|(_) { window.sendCommandEvent(VaultCommands.Stop) }
        }

        return result
    }

    // Shows the page for an operation on `path`, starting at zero in its first phase.
    mtd begin(path: string, stage: StatusMessage)
    {
        .fileName.setText(Path.fileName(path) orelse path)
        .setStage(stage)
        .stop.enable(true)
        .setProgress(0, 0, 0)
        .arrange()
    }

    // Updates the current phase and lays out its help when the wording changes.
    mtd setStage(stage: StatusMessage)
    {
        .stage = stage
        let texts = appStrings()
        var what  = ""
        var help  = ""
        switch stage
        {
        case .ReadingKeyFile:
            what = texts.ui_ReadingKeyFile
            help = texts.ui_ReadKeyFileHelp

        case .Randomizing:
            what = texts.ui_Randomizing
            help = texts.ui_RandomizeHelp

        case .Resizing:
            what = texts.ui_Resizing
            help = texts.ui_NewCapacityHelp

        case .Camouflaging:
            what = texts.ui_Camouflaging
            help = texts.ui_KeepCapacityHelp

        case .StopRequested:
            what = texts.msg_StopRequested

        default:
            break
        }

        if .what.text() == what and .help.text() == help
        {
            return
        }

        .what.setText(what)
        .help.setText(help)
        .arrange()
    }

    // Shows how far the phase is, with the estimated seconds left when known.
    mtd setProgress(ratio: f32, done, total: u64, secondsLeft = 0_u64)
    {
        .figure.setPercent(cast(s32, Math.saturate(ratio) * 100))
        .bar.setValue(ratio)
        .done        = done
        .total       = total
        .secondsLeft = secondsLeft
        .refreshReading()
    }

    // Rewrites the last displayed phase and readings without advancing the operation.
    mtd retranslate()
    {
        .setStage(.stage)
        .refreshReading()
    }

    private mtd refreshReading()
    {
        let texts = appStrings()
        var reading: String
        if .total
        {
            reading = Format.toString(texts.ui_ProgressOf, capacityText(.done), capacityText(.total))
            if .secondsLeft
            {
                let left = .secondsLeft < 120 ? Format.toString(texts.ui_SecondsLeft, .secondsLeft) :
                           Format.toString(texts.ui_MinutesLeft, (.secondsLeft + 59) / 60)
                reading = Format.toString("% · %", reading, left)
            }
        }

        .reading.setText(reading)
        .arrangeLine()
    }

    // Places the column in the middle of the page.
    mtd arrange()
    {
        if .stop == null
        {
            return
        }

        placePageColumn(me, .column, centred: true)
        .arrangeLine()
    }

    // Sets what is being done at the start of its line, and the mono reading at its end.
    mtd arrangeLine()
    {
        let room    = .line.clientRect()
        let reading = Math.min(room.width, Math.ceil(Painter.measureString(.reading.text(), unwrap .reading.font().regular).width))
        .reading.arrange(Math.Rectangle{room.right() - reading, room.y, reading, room.height})
        .what.arrange(Math.Rectangle{room.x, room.y, Math.max(0, room.width - reading - LineGap), room.height})
    }
}

impl IWnd for ProgressPage
{
    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        .arrange()
    }
}
