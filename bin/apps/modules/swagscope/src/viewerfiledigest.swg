#global internal

using Core, Gui

struct ViewerFileDigestValue
{
    text:    String
    changed: bool
}

struct ViewerFileDigest
{
    load:     Viewer.BackgroundLoad!{ViewerFileDigestValue}
    fileName: String
    version:  File.Version
    value:    ViewerFileDigestValue
    failure:  String
}

impl ViewerFileDigest
{
    const ChunkSize = 64 * 1024_u64

    // Hashes only the requested revision. The open handle pins the source during every read.
    func read(path: string, version: File.Version, continueReading: maybe func||(u64)->bool = null)->ViewerFileDigestValue fail
    {
        var source = try File.openReadRegular(path)
        if not version.sameVersion(try source.version())
        {
            return {changed: true}
        }

        var digest: Hash.Sha256
        var buffer: [ChunkSize] u8
        var offset: u64
        while offset < version.size()
        {
            if Swag.isCancelled() or (continueReading and not continueReading(offset))
            {
                return {}
            }

            let chunk = buffer[until Math.min(buffer.count, version.size() - offset)]
            if not try source.readExact(chunk)
            {
                return {changed: true}
            }

            digest.update(chunk)
            offset += chunk.count
        }

        if Swag.isCancelled()
        {
            return {}
        }

        let current = catch File.version(path) { return {changed: true}; }
        if not version.sameVersion(try source.version()) or not version.sameVersion(current)
        {
            return {changed: true}
        }

        var text: String
        for word in digest.finalize()
        {
            text += Format.toString("%{X08}", word)
        }

        return {text}
    }
}

impl ViewerInformation
{
    mtd canComputeDigest()->bool => not .window.isExploring() and
                                    not .window.isArchivePreview() and
                                    not .window.currentFile.isEmpty() and
                                    .window.pendingFile.isEmpty() and
                                    .window.pendingEmpty.isEmpty() and
                                    .window.fileWatch.availability == .Present and
                                    .window.fileWatch.current.hasVersion

    mtd digestMatchesFile()->bool => .canComputeDigest() and
                                     Path.equals(.digest.fileName, .window.currentFile) and
                                     .digest.version.sameVersion(.window.fileWatch.current.version)

    mtd startDigest()
    {
        if not .canComputeDigest() or .digest.load.started
        {
            return
        }

        let digest = ref .digest
        .digest.fileName = .window.currentFile
        .digest.version  = .window.fileWatch.current.version
        .digest.value    = {}
        .digest.failure.clear()

        // The worker retains its own path until it finishes, even if the sheet closes.
        digest.load.fileName = .digest.fileName
        digest.load.start(func|digest|()->ViewerFileDigestValue fail => try ViewerFileDigest.read(digest.load.fileName, digest.version), me)

        if not .window.infoSheet.isLocallyVisible()
        {
            .window.infoSheet.open()
            .window.sheetToggled(true)
        }

        .window.refreshInformation()
    }

    mtd forgetDigest()
    {
        .digest.load.task.cancel()
        .digest.fileName.clear()
        .digest.value = {}
        .digest.failure.clear()
    }

    mtd finishDigest(evt: *TaskEvent)->bool
    {
        if not .digest.load.claim(evt)
        {
            return false
        }

        let cancelled = .digest.load.task.isCancelled()
        var value: ViewerFileDigestValue
        let failure   = .digest.load.finish(ref value)
        if not cancelled and .digestMatchesFile()
        {
            .digest.value   = #move value
            .digest.failure = failure
        }

        .postRefresh()
        return true
    }

    mtd describeDigest(sheet: *InfoSheet)
    {
        if not .digestMatchesFile() or not Path.equals(.entry.path, .digest.fileName)
        {
            return
        }

        let texts = appStrings()
        if .digest.load.started
        {
            sheet.addReading("SHA-256", texts.ui_ComputingSha256)
            sheet.addLink(texts.cmd_CancelSha256, ViewerCommands.CancelSha256)
        }
        else if .digest.value.changed
        {
            sheet.addNote(texts.ui_SourceChangedForSha256)
        }
        else if not .digest.failure.isEmpty()
        {
            sheet.addNote(.digest.failure)
        }
        else if not .digest.value.text.isEmpty()
        {
            let value = .digest.value.text.toString()
            sheet.addReading("SHA-256", Format.toString("%\n%", value[until 32], value[32 to]))
            sheet.addLink(texts.cmd_CopySha256, ViewerCommands.CopySha256)
        }
    }
}
