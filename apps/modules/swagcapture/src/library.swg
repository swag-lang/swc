using Core, Gui

var g_Library: Library
const VideoRecoveryBatchSize = 4_u64

// The captures and images in the library folder, and the folder itself.
struct Library
{
    files:        Array!{File.FileInfo}
    onDeleteFile: SigArray!{func||(String)}
    rootFolder:   String
    revision:     u64
    loaded:       bool

    // Resolved default folder, kept because the documents folder is a shell lookup and the
    // library grid asks for the folder once per item. See `getDefaultFolder`.
    defaultFolder: String
}

impl Library
{
    // Creates the folder and its trash, with any missing parent: the documents folder of a
    // new account may not exist yet.
    func ensureFolder(folder: String) fail
    {
        try Directory.create(Path.combine(folder, ".trash"), recurse: true)
    }

    func init() fail
    {
        try ensureFolder(getFolder())
    }

    // Returns the stable default folder. Application state stays here even when the user
    // points the capture library somewhere else, so that choice can be found next launch.
    //
    // The answer cannot change while the process runs, and reaching the documents folder is a
    // shell call: resolve it once. The library grid asks for the library folder once per item
    // as it filters, and paying that call per item is what made a large library crawl.
    func getDefaultFolder()->String
    {
        if not g_Library.defaultFolder.isEmpty()
        {
            return g_Library.defaultFolder
        }

        let documents = Env.getSpecialDirectory(.UserDocuments)
        Swag.assert(not documents.isEmpty())

        g_Library.defaultFolder = Path.combine(documents, ProductName)
        return g_Library.defaultFolder
    }

    // Returns the application state file, outside the capture index even though it shares
    // the SCC extension. It stays in the default folder when the library is redirected.
    func getStatePath()->String => Path.combine(getDefaultFolder(), "settings.scc")

    // Returns the configured folder holding captures and browsable images.
    //
    // Nothing here knows about testing: a sandboxed run answers the documents folder inside
    // its own root, so a test naturally gets an empty library of its own.
    func getFolder()->String
    {
        if not g_Library.rootFolder.isEmpty()
        {
            return g_Library.rootFolder
        }

        return getDefaultFolder()
    }

    // Changes the root used for new captures and indexing, creating its private recycle
    // folder and invalidating the in-memory index.
    mtd setFolder(folder: String) fail
        where ends .files
    {
        let target = folder.isEmpty() ? getDefaultFolder() : folder
        try ensureFolder(target)

        .rootFolder = folder
        .files.clear()
        .loaded   = false
        .revision += 1
    }

    // Deleted captures are moved here instead of being erased, so a mistaken delete can
    // be undone. It lives inside the library folder but the (non-recursive) capture
    // enumeration never descends into it, so trashed files stay out of the main list.
    func getTrashFolder()->String => Path.combine(getFolder(), ".trash")

    func enumerateTrash()->Array!{File.FileInfo} fail
    {
        var result: #returntype
        let files = try Directory.enumerateFiles(getTrashFolder())
        for file in files where Capture.isFileName(file.fullName)
        {
            result.add(file)
        }

        return result
    }

    // Lists every item the library understands without pretending an ordinary image is a
    // capture. Sub-folders remain explicit navigation levels: tabs and lens entries.
    func enumerateSupportedFiles(folder: String)->Array!{File.FileInfo} fail
    {
        var result: #returntype
        let files = try Directory.enumerateFiles(folder)
        let state = getStatePath()
        for fi in files where not Path.equals(fi.fullName, state) and
                              (Capture.isFileName(fi.fullName) or CaptureImages.canLoad(fi.fullName))
        {
            result.add(fi)
        }

        return result
    }

    // Recovers playable video fragments left by an interrupted process. Only the application's
    // `video-<capture-stem>.mp4` companions without a document are considered; each document is
    // decoded and written in turn, so the worker retains at most one frame at a time.
    internal func recoverOrphanVideos(folder: String)->Array!{String} fail
    {
        var recovered: #returntype
        let files = try Directory.enumerateFiles(folder, CaptureVideoExtension)
        for fi in files
        {
            let name = Path.fileNameWithoutExtension(fi.fullName) orelse ""
            if not Utf8.startsWith(name, "video-") or name.count <= 6
            {
                continue
            }

            var documentName = String.from(name[6 until name.count])
            documentName += CaptureFileExtension
            let document = Path.combine(folder, documentName)
            if File.exists(document) or not Path.equals(Capture.mediaPathOf(document, .Video), fi.fullName)
            {
                continue
            }

            let capture = Memory.new!{Capture}()
            capture.file       = document
            capture.capturedAt = fi.lastWriteTime
            catch capture.adoptVideo()
            {
                Memory.delete(capture)
                continue
            }

            capture.preview = capture.backImg
            resizeLibraryPreview(ref capture.preview)
            catch capture.saveRecoveredDocument()
            {
                Memory.delete(capture)
                continue
            }

            Memory.delete(capture)
            recovered.add(document)
            if recovered.count == VideoRecoveryBatchSize
            {
                break
            }
        }

        return recovered
    }

    // Picks a destination inside `folder` for `name` that does not collide with an
    // existing file, nor with the frame file of a capture, prefixing "<n>_" as needed.
    // Both the trash and the restore paths must stay unique so one delete/restore never
    // overwrites another capture.
    func uniqueName(folder: String, name: String)->String
    {
        let base = Path.fileName(name) orelse ""
        var dst  = Path.combine(folder, base)
        var n    = 1
        while File.exists(dst) or
              File.exists(Capture.mediaPathOf(dst)) or
              File.exists(Capture.mediaPathOf(dst, .Video))
        {
            // Build "<n>_<base>" without passing the name through a formatted `any` arg,
            // then combine (Path.combine wants a plain string, so convert the String).
            var candidate = Format.toString("%_", n)
            candidate += base
            dst       = Path.combine(folder, candidate)
            n         += 1
        }

        return dst
    }

    // Moves `srcFile` to a free name of `dstFolder` and returns it, empty when the move failed
    // and the source stayed. The files are renamed, which costs nothing whatever the length of a
    // recording, and copied when the folder is on another file system. A timed capture moves with
    // its frame file.
    func moveFile(dstFolder: String, srcFile: String)->String
    {
        let dst = uniqueName(dstFolder, srcFile)

        catch Capture.renameFiles(dst, srcFile)
        {
            catch Capture.transferFiles(dst, srcFile)
            {
                return ""
            }
        }

        return dst
    }

    func emptyTrash()
    {
        let files = catch enumerateTrash()
        {
            return
        }

        for fi in files
        {
            discard catch Capture.deleteFiles(fi.fullName)
        }
    }

    // Brings a trashed capture back into the library folder. Returns the restored path
    // (empty on failure) so the caller can register it again.
    func restoreFile(trashFile: String)->String => moveFile(getFolder(), trashFile)

    func newFileName()->String
    {
        let t        = Time.DateTime.now()
        var fileName = Format.toString("%_%_%_%_%_%_%", t.month, t.day, t.year, t.hour, t.minute, t.second, Guid64.random())
        fileName += CaptureFileExtension
        return Path.combine(getFolder(), fileName)
    }

    mtd fill()
    {
        .files    = catch enumerateSupportedFiles(getFolder()) orelse {}
        .loaded   = true
        .revision += 1
    }

    // Soft-delete: move the capture to the recycle bin rather than erasing it. The
    // observers (recent strip, library grid) still see it leave the library through
    // onDeleteFile; it can be brought back from the trash view. Returns false if the source
    // is invalid, is absent from the library index, or could not be moved.
    mtd removeFile(name: string)->bool
        where ends .files
    {
        // An observer can destroy the object that supplied `name` (the recent strip does
        // exactly that). Take a view, whose borrow does not cover the text, and keep an owned
        // path alive until every observer has returned.
        let stableName = String.from(name)

        // A background save may still be writing this capture; if the move happened
        // first, the save would land its temporary right back at the removed path. The first save
        // of a capture has no file at all before it lands.
        discard g_CaptureSaves.flush(stableName)
        if not Capture.isFile(stableName)
        {
            return false
        }

        // The editor may hold its frame file open, which Windows would not let go of.
        g_Main?.releaseCaptureMedia(stableName)

        for fi, idx in .files
        {
            if fi.fullName == stableName
            {
                let trashed = moveFile(getTrashFolder(), stableName)
                if not trashed.isEmpty()
                {
                    .files.removeAtOrdered(idx)
                    .revision += 1
                    .onDeleteFile.call(stableName)
                    return true
                }

                break
            }
        }

        return false
    }

    // Moves the capture or the image `name` to `folder` and returns where it went, empty when it
    // could not move. A file of the library leaves it through `onDeleteFile`, and comes back in
    // when `folder` is the library itself. `name` must outlive the observers of `onDeleteFile`,
    // which may destroy the item it was read from: the caller passes a copy it owns.
    mtd moveTo(name: String, folder: String)->String
        where ends .files
    {
        discard g_CaptureSaves.flush(name)
        g_Main?.releaseCaptureMedia(name)
        let dst = moveFile(folder, name)
        if dst.isEmpty()
        {
            return dst
        }

        for fi, idx in .files where fi.fullName == name
        {
            .files.removeAtOrdered(idx)
            .revision += 1
            .onDeleteFile.call(name)
            break
        }

        if folder == getFolder()
        {
            .addFile(dst)
        }

        return dst
    }

    // Registers `name` in the index, or refreshes its entry when it is already there. The recent
    // strip registers each capture it shows, so that a delete from the strip finds it, and the
    // index may already hold it: a fill, or the video recovery, can run while the strip loads.
    mtd addFile(name: String)
        where ends .files
    {
        let file = catch File.info(name)
        {
            return
        }

        .revision += 1
        for ref fi in .files where fi.fullName == name
        {
            deref fi = file
            return
        }

        .files.add(file)
    }
}
