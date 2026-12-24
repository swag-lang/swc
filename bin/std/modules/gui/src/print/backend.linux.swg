#global if #os == Swag.TargetOs.Linux
#global internal
#global namespace Print

using Core, Core.Math, Linux.Cups

// Opens the library of the print service, or returns a closed value.
//
// Each thread that calls it keeps memory that its code frees when the thread ends, so it stays loaded.
private func loadCups()->NativeLibrary
{
    discard Linux.dlopen("libcups.so.2".buffer, Linux.RTLD_NOW | Linux.RTLD_LOCAL | Linux.RTLD_NODELETE)
    var library = #move catch NativeLibrary.load("libcups.so.2") orelse NativeLibrary{}
    return library
}

func printers()->Array!{Printer}
{
    var result: #returntype
    var library = loadCups()
    if not library.isOpen()
    {
        return result
    }

    let getDests  = cast(maybe cupsGetDestsFunc, library.symbol("cupsGetDests"))
    let freeDests = cast(maybe cupsFreeDestsFunc, library.symbol("cupsFreeDests"))
    if not getDests or not freeDests
    {
        return result
    }

    var dests: maybe [*] cups_dest_t
    let count = getDests(ref dests)
    if count <= 0 or not dests
    {
        return result
    }

    defer freeDests!(count, dests)

    for i in count
    {
        let dest = ref dests[i]
        let id   = nativeString(dest.name)
        if id.isEmpty()
        {
            continue
        }

        let instance = nativeString(dest.instance)
        let name     = instance.isEmpty() ? id : Format.toString("%/%", id, instance)
        result.add({name, id, instance, dest.is_default != 0})
    }

    return result
}

private func nativeString(value: maybe [*] const u8)->String
{
    if not value
    {
        return {}
    }

    var length = 0_u64
    while value[length] != 0
    {
        length += 1
    }

    return String.from(Swag.makeString(value, length))
}

private func mediaName(paper: Paper)->string
{
    switch paper
    {
    case .A4:     return "iso_a4_210x297mm"
    case .Letter: return "na_letter_8.5x11in"
    case .Legal:  return "na_legal_8.5x14in"
    }
}

func printerSheet(printer: *const Printer, setup: PageSetup)->Sheet fail
{
    var library = loadCups()
    if not library.isOpen()
    {
        fail PrintError{.PrinterUnavailable}
    }

    let getDest  = cast(maybe cupsGetNamedDestFunc, library.symbol("cupsGetNamedDest"))
    let freeDest = cast(maybe cupsFreeDestsFunc, library.symbol("cupsFreeDests"))
    let getInfo  = cast(maybe cupsCopyDestInfoFunc, library.symbol("cupsCopyDestInfo"))
    let freeInfo = cast(maybe cupsFreeDestInfoFunc, library.symbol("cupsFreeDestInfo"))
    let getMedia = cast(maybe cupsGetDestMediaByNameFunc, library.symbol("cupsGetDestMediaByName"))
    if not getDest or not freeDest or not getInfo or not freeInfo or not getMedia
    {
        fail PrintError{.PrinterUnavailable}
    }

    let dest = getDest(null, printer.id.storage(), printer.instance.isEmpty() ? null : printer.instance.storage())
    if not dest
    {
        fail PrintError{.PrinterUnavailable}
    }

    defer freeDest!(1, dest)

    try checkCancelled()
    let info = getInfo(null, ref dest[0])
    if not info
    {
        fail PrintError{.PrinterUnavailable}
    }

    defer freeInfo!(unwrap info)

    try checkCancelled()
    var media: cups_size_t
    if not getMedia(null, ref dest[0], info, mediaName(setup.paper).buffer, CUPS_MEDIA_FLAGS_DEFAULT, ref media)
    {
        fail PrintError{.UnsupportedPaper}
    }

    let scale = PointsPerInch / (100 * MillimetersPerInch)
    var size  = Point{media.width * scale, media.length * scale}
    var rect  = Rectangle{media.left * scale, media.top * scale,
                          (media.width - media.left - media.right) * scale,
                          (media.length - media.top - media.bottom) * scale}
    if setup.landscape
    {
        rect = {rect.y, size.x - rect.right(), rect.height, rect.width}
        size = {size.y, size.x}
    }

    return {size, rect}
}

// An unsubmitted result carries the geometry the caller needs to preview.
func printNative(printer: *const Printer, layout: *const Layout, options: JobOptions)->Submission fail
{
    try checkCancelled()
    let sheet = try printerSheet(printer, options.setup)
    try checkCancelled()
    if not layout.fitsPrinter(sheet)
    {
        return {sheet: sheet}
    }

    var library = loadCups()
    if not library.isOpen()
    {
        fail PrintError{.PrinterUnavailable}
    }

    let send   = cast(maybe cupsPrintFileFunc, library.symbol("cupsPrintFile"))
    let cancel = cast(maybe cupsCancelJobFunc, library.symbol("cupsCancelJob"))
    if not send or not cancel
    {
        fail PrintError{.PrinterUnavailable}
    }

    let temporary = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-print-%.pdf", Guid128.random()))
    defer discard catch File.delete(temporary)
    try writePdf(layout, options, temporary)
    try checkCancelled()

    let copies = Format.toString("%", options.copies)
    let fields: [4] cups_option_t = [
        {"media".buffer,                 mediaName(options.setup.paper).buffer},
        {"copies".buffer,                copies.storage()},
        {"orientation-requested".buffer, (options.setup.landscape ? "4" : "3").buffer},
        {"print-scaling".buffer,         "none".buffer}]
    let title = layout.document.name.isEmpty() ? "Swag".buffer : layout.document.name.storage()
    let job   = send(printer.id.storage(), temporary.storage(), title, 4, ref fields[0])
    if job <= 0
    {
        fail PrintError{.PrinterFailed}
    }

    if Swag.isCancelled()
    {
        if not cancel(printer.id.storage(), job)
        {
            fail PrintError{.PrinterFailed}
        }

        fail PrintError{.Cancelled}
    }

    return {submitted: true}
}
