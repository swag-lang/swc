#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Sound

using Core, Audio, Video

// Whether `head` starts a container that can list chapters.
private func canListChapters(head: [..] const u8)->bool
{
    return hasEbmlHeader(head) or head.count >= 8 and cast(string, head[4 until 8]) == "ftyp"
}

// Returns the chapters of an opened file, on the clock of its first sound track.
func soundChapters(reader: *const Reader)->Film.ChapterMarks
{
    var result = Film.readChapterMarks(reader)
    if let track = reader.audioTrack(0)
    {
        // A sound can start late on the timeline of its file, where chapters are placed.
        let origin = track.timelineStartSeconds()
        for ref edition in result.editions
        {
            for ref chapter in edition
            {
                chapter.startSeconds = Math.max(chapter.startSeconds - origin, 0.0)
                chapter.endSeconds   = Math.max(chapter.endSeconds - origin, chapter.startSeconds)
            }
        }
    }

    return result
}

// Returns the chapters of a sound file that no movie reader plays. A file whose chapters cannot be
// read still plays, and has none.
func readSoundChapters(fileName: string)->Film.ChapterMarks
{
    var head: [8] u8
    var file  = catch File.openReadLive(fileName) { return {} }
    let count = catch file.read(head) orelse 0
    if not canListChapters(head[until count])
    {
        return {}
    }

    // The sound plays as the file stores it, whatever order an edition asks for.
    let reader = catch Reader.open(fileName, storedOrder: true) { return {} }
    return soundChapters(ref reader)
}

impl FileMarks
{
    // Adds the chapters of the default edition to the markers of a sound of `frameCount` frames.
    mtd addChapters(chapters: *const Film.ChapterMarks, sampleRate: u32, frameCount: u64)
        where ends .landmarks
    {
        .hasOmitted = .hasOmitted or chapters.hasSkippedChapters
        let duration = cast(f64, frameCount) / cast(f64, Math.max(sampleRate, 1))
        for ref chapter in chapters.list()
        {
            if chapter.startSeconds >= duration or .landmarks.count == MaxFileMarkers
            {
                .hasOmitted = true
                break
            }

            let length = Math.min(chapter.endSeconds, duration) - chapter.startSeconds
            .landmarks.add(Landmark{seconds: chapter.startSeconds, label: chapter.title, source: .Embedded,
                                    frameCount: cast(u64, Math.round(length * cast(f64, sampleRate)))})
        }
    }
}
