#global #[Swag.StrictSafety]
#global internal

using Core, Gui

// Copies the byte size and UTC timestamps recorded by one observation of the file.
struct ViewerFileFacts
{
    available: bool
    size:      u64
    modified:  Time.DateTime
    created:   Time.DateTime
    accessed:  Time.DateTime
}

impl ViewerFileFacts
{
    func fromMetadata(info: *const File.FileInfo)->ViewerFileFacts =>
    {available: true, size: info.size, modified: info.lastWriteTime, created: info.creationTime, accessed: info.lastAccessTime}

    func fromOpened(file: *const ViewerFileWatch.Observation)->ViewerFileFacts
    {
        if file.availability != .Present or (not file.hasVersion and file.info.fullName.isEmpty())
        {
            return {}
        }

        var result = fromMetadata(ref file.info)
        result.size = ViewerFileWatch.observedSize(file)
        return result
    }

    private func appendTime(text: *String, title: string, value: Time.DateTime)
    {
        if value.isValid()
        {
            deref text += Format.toString("\n%\t%", title, timeText(value))
        }
    }

    func timeText(value: Time.DateTime)->String
    {
        return value.isValid() ? Format.toString("%{04}-%{02}-%{02}T%Z", value.year, value.month, value.day, value.toString(.TimeIsoMs)) : String{}
    }

    mtd const sizeText()->String => .available ? Format.toString("% B", .size) : String{}

    mtd const clipboardText()->String
    {
        if not .available
        {
            return {}
        }

        let texts  = appStrings()
        var result = Format.toString("%\t%", texts.explore_Size, .sizeText())
        appendTime(ref result, texts.explore_Modified, .modified)
        appendTime(ref result, texts.explore_Created, .created)
        appendTime(ref result, texts.explore_Accessed, .accessed)
        return result
    }
}

impl ViewerInformation
{
    mtd copyableFileFacts()->ViewerFileFacts
    {
        let window = .window
        if not window.pendingFile.isEmpty() or
           not window.pendingEmpty.isEmpty() or
           window.isArchivePreview()
        {
            return {}
        }

        let explorer = window.explorer
        if explorer and (window.isExploring() or (window.currentFile.isEmpty() and window.explorerActive))
        {
            if not window.infoSheet.isLocallyVisible() or
               not .hasSubject or
               explorer.listing.isArchive or
               explorer.selected >= explorer.entries.count or
               not Path.equals(.entry.path, explorer.entries[explorer.selected].path)
            {
                return {}
            }

            return .selectedFileFacts
        }

        return not window.currentFile.isEmpty() ? ViewerFileFacts.fromOpened(ref window.fileWatch.current) : ViewerFileFacts{}
    }
}
