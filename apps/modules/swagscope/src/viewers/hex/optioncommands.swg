#global internal
#global namespace Viewers.Hex

using Core, Gui

const ConfigureReading  = "scope.hex.configureReading"
const ConfigureAnalysis = "scope.hex.configureAnalysis"

private enum NumberFormat { Hex, Unsigned, Signed, Float }
const ByteRows    = [0_u32, 8, 16, 32, 64]
const ValueWidths = [8_u32, 16, 32, 64]
const Formats     = [NumberFormat.Hex, .Unsigned, .Signed, .Float]

struct HexOptions
{
    #[CommandLine.ArgParams(help: "Bytes on a row.")]
    rowWidth: u32

    #[CommandLine.ArgParams(help: "Bytes in a value.")]
    valueWidth: u32

    #[CommandLine.ArgParams(help: "How a value is written.")]
    format: NumberFormat

    #[CommandLine.ArgParams(help: "Read the most significant byte first.")]
    bigEndian: bool
}

func rowWidthOption(index: u32)->String     => Format.toString("rowWidth: %", ByteRows[index])
func valueWidthOption(index: u32)->String   => Format.toString("valueWidth: %", ValueWidths[index])
func numberFormatOption(index: u32)->String => Viewer.enumOption("format", Formats[index])

impl Panel
{
    mtd setNamedReadingOptions(arguments: [..] const string)
    {
        var options: HexOptions
        let parsed = catch Commands.parse(ref options, arguments)
        {
            return
        }
        var row    = .rowWidthIndex
        var width  = .valueWidthIndex
        if parsed.isSet(ref options.rowWidth)
        {
            let index = Slice.findLinear(ByteRows, options.rowWidth)
            if index >= ByteRows.count
            {
                return
            }

            row = cast(u32, index)
        }

        if parsed.isSet(ref options.valueWidth)
        {
            let index = Slice.findLinear(ValueWidths, options.valueWidth)
            if index >= ValueWidths.count
            {
                return
            }

            width = cast(u32, index)
        }

        if parsed.isSet(ref options.format) and options.format == .Float and width < 2
        {
            return
        }

        if parsed.isSet(ref options.rowWidth)
        {
            .setRowWidth(row)
        }

        if parsed.isSet(ref options.valueWidth)
        {
            .setValueWidth(width)
        }

        if parsed.isSet(ref options.format)
        {
            .setFormat(cast(u32, options.format))
        }

        if parsed.isSet(ref options.bigEndian)
        {
            .setBigEndian(options.bigEndian)
        }
    }

    mtd describeReadingCommands(entries: *Viewer.LensEntries)
        where entries.invoke keeps me
    {
        let local = texts()
        entries.addArgumentCommand(ConfigureReading, appStrings().cmd_Options, .Options, func|view = me|(args) { view.setNamedReadingOptions(args) }, list: false, argumentHelp: "Use rowWidth: and valueWidth: with a supported byte count, format: with a number format, or bigEndian: true or false.", argumentType: HexOptions)
        entries.addArgumentCommand(ConfigureAnalysis, local.ui_AnalysisTip, .Options, func|view = me|(args) { view.analysisView.setNamedAlgorithms(args) }, list: false, argumentHelp: "Name an algorithm (crc32, crc64, md5, sha1, sha256...) with =true or =false to include it in the analysis or leave it out.")
        if entries.query.isEmpty() and entries.prefix == .None
        {
            return
        }

        for index in cast(u32, ByteRows.count)
        {
            let option = rowWidthOption(index)
            let title  = Format.toString("% · %", local.ui_RowWidth, rowWidthName(index))
            entries.addInvocation(ConfigureReading, [option.toString()], title, .FitWidth, checked: .rowWidthIndex == index)
        }

        for index in cast(u32, ValueWidths.count)
        {
            let option = valueWidthOption(index)
            let title  = Format.toString("% · %", local.ui_ValueWidth, valueWidthName(index))
            entries.addInvocation(ConfigureReading, [option.toString()], title, .ActualSize, checked: .valueWidthIndex == index)
        }

        for index in .formatCount()
        {
            let option = numberFormatOption(index)
            let title  = Format.toString("% · %", local.ui_Representation, formatName(index))
            entries.addInvocation(ConfigureReading, [option.toString()], title, .FileCode, checked: .formatIndex == index)
        }

        entries.addInvocation(ConfigureReading, ["bigEndian: false"], local.ui_EndianLittle, .Sort, checked: not .bigEndian)
        entries.addInvocation(ConfigureReading, ["bigEndian: true"], local.ui_EndianBig, .Sort, checked: .bigEndian)
        .analysisView.describeAlgorithmCommands(entries)
    }
}

impl AnalysisView
{
    mtd setNamedAlgorithms(arguments: [..] const string)
    {
        var options = .algorithms
        discard catch Commands.parse(ref options, arguments)
        {
            return
        }
        .algorithms = options
    }

    mtd describeAlgorithmCommands(entries: *Viewer.LensEntries)
    {
        let local = texts()
        addAlgorithmCommand(entries, "crc32", local.ui_AnalysisCrc32, .algorithms.crc32)
        addAlgorithmCommand(entries, "crc64", local.ui_AnalysisCrc64, .algorithms.crc64)
        addAlgorithmCommand(entries, "md5", local.ui_AnalysisMd5, .algorithms.md5)
        addAlgorithmCommand(entries, "sha1", local.ui_AnalysisSha1, .algorithms.sha1)
        addAlgorithmCommand(entries, "sha256", local.ui_AnalysisSha256, .algorithms.sha256)
        addAlgorithmCommand(entries, "sha512", local.ui_AnalysisSha512, .algorithms.sha512)
        addAlgorithmCommand(entries, "blake2s", local.ui_AnalysisBlake2s, .algorithms.blake2s)
        addAlgorithmCommand(entries, "blake2b", local.ui_AnalysisBlake2b, .algorithms.blake2b)
    }
}

private func addAlgorithmCommand(entries: *Viewer.LensEntries, name, label: string, enabled: bool)
{
    let option = Format.toString("%: %", name, enabled ? "false" : "true")
    let title  = Format.toString("% · %", texts().ui_AnalysisTip, label)
    entries.addInvocation(ConfigureAnalysis, [option.toString()], title, .Options, checked: enabled)
}
