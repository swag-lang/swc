#global internal

using Core

// Only the foreground document speculates, after a quiet interval. No texture, file handle or
// disk cache survives a decode. A miss never waits for the worker on the navigation path.
struct NextPicture
{
    using operation: Viewer.BackgroundOperation
    path:            String
    version:         File.Version
    content:         Viewers.Picture.ViewerContent
    armedAt:         u64
    discarded:       bool
}

impl NextPicture
{
    mtd discardPicture()
    {
        .armedAt = 0
        .discarded = true
        if .started and not .isDone()
        {
            .task.cancel()
            return
        }

        if not .started and .path.isEmpty()
        {
            return
        }

        .wait()
        .path.clear()
        .content = {}
    }

    mtd start(path: string)
    {
        .discardPicture()
        if .started or Utf8.startsWith(path, "//") or Utf8.startsWith(path, "\\\\") or
           not (Path.hasExtension(path, ".jpg") or Path.hasExtension(path, ".jpeg") or Path.hasExtension(path, ".png"))
        {
            return
        }

        .path = path
        .discarded = false
        let slot = me
        .submit(func|slot|()
        {
            let memory = Swag.availablePhysicalMemory()
            if not memory.valid or memory.bytes < 512 * 1024 * 1024 or Swag.isCancelled()
            {
                return
            }

            catch
            {
                let info = try File.info(slot.path)
                if not info.size or info.size > 4 * 1024 * 1024 or
                   info.attributes.has(.ReparsePoint) or info.attributes.has(.Offline) or
                   info.attributes.has(.RecallOnOpen) or info.attributes.has(.RecallOnDataAccess) or Swag.isCancelled()
                {
                    return
                }

                let before = try File.version(slot.path)
                var picture = try Viewers.Picture.decodeNeighbor(slot.path)
                if not Swag.isCancelled() and picture.image.isValid() and before.sameVersion(try File.version(slot.path))
                {
                    slot.version = before
                    slot.content = #move picture
                }
            }
        }, priority: .Background)
    }

    mtd take(path: string, version: File.Version, result: *Viewers.Picture.ViewerContent)->bool
    {
        if .discarded or .path != path
        {
            return false
        }

        if not .isDone()
        {
            .discardPicture()
            return false
        }

        .wait()
        defer .discardPicture()
        if not .content.image.isValid() or not .version.sameVersion(version)
        {
            return false
        }

        deref result = #move .content
        return true
    }

    mtd opDrop()
    {
        .discardPicture()
        .wait()
    }
}

impl ViewerWindow
{
    mtd prepareNextPicture(now: u64)
    {
        if not .nextPicture.started and not .nextPicture.armedAt
        {
            return
        }

        if .nextPicture.discarded and .nextPicture.started
        {
            if not .nextPicture.isDone()
            {
                return
            }

            let armed = .nextPicture.armedAt
            .nextPicture.discardPicture()
            .nextPicture.armedAt = armed
        }

        if not .isWorkspaceActive() or .isExploring() or .hasFileRequest() or not (.currentView is Viewers.Picture.Panel)
        {
            if .nextPicture.started or .nextPicture.armedAt
            {
                .nextPicture.discardPicture()
            }
            return
        }

        if not .nextPicture.armedAt or now < .nextPicture.armedAt + 200_000
        {
            return
        }

        .nextPicture.armedAt = 0
        let sequence = .fileSequence()
        let next = sequence.neighbor(1)
        if next < sequence.files.count and not sequence.container
        {
            .nextPicture.start(sequence.files[next])
        }
    }
}

// Use the revision already observed by the foreground classification worker.
func takeNextPicture(host: Viewer.Host, content: *Viewers.Picture.ViewerContent)->bool
{
    if host is ViewerPluginHost as source
    {
        if let window = source.window
        {
            let observation = ref window.openingFile.observed
            if window.openingRequest and observation.hasVersion and not source.embedded
            {
                return window.nextPicture.take(source.sourceFileName, observation.version, content)
            }
        }
    }

    return false
}
