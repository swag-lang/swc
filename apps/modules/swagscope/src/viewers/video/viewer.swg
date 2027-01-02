#global internal
#global namespace Viewers.Film

using Core, Pixel, Gui, Video, Audio, Core.Errors

// Three deliberate playback gestures dismiss the introductory hints across sessions.
var g_PlaybackHintUses: u32

// Describes the movie player to the host.
//
// It offers itself for every container the video module can read, so a demuxer added there reaches
// the player without a list to update here.
func viewerPlugin()->Viewer.Plugin
{
    with var result: #returntype
    {
        .key          = "video"
        .staticName   = "Video"
        .resolveName  = func()->string => texts().ui_Name
        .attach       = ref registerTexts
        .iconAtlas    = viewerIcons()
        .iconIndex    = cast(s32, ViewerIcons.Video)
        .create       = ref createViewer
        .realtime     = true
        .options      = ref addViewerOptions
        .thumbnail    = ref loadThumbnail
        .smokeFixture = "mp4/glint-aac-mjpeg.mp4"
        .probe        = func(content: Viewer.ProbeContent)->bool => Reader.tryDetectFormat(content.head)
    }

    // The audio-only extensions of the containers belong to the sound player.
    for format in Reader.decodableFormats()
    {
        for extension in Core.Tokenize.split(format.extensions, ";") where not isAudioContainerExtension(extension)
        {
            result.addSelectors(extension)
        }
    }

    return result
}

func isAudioContainerExtension(extension: string)->bool => extension == ".m4a" or extension == ".m4b" or extension == ".mka"

private
{
    const SeekSeconds         = 10.0
    internal const NoSubtitle = Swag.U32.Max

    // How far the picture may fall behind the sound before playback jumps to a sync frame.
    //
    // Restarting at a sync frame needs only one decoded picture. A local silent clock can
    // wait for the next picture instead.
    internal const ResyncSeconds = 2.0

    // How far the picture may drift from the sound before the timeline is pulled back onto it.
    //
    // The sound is the master clock, but reading its position on every tick and following it exactly
    // would jitter the presentation by the size of one output buffer. Playback therefore runs its own
    // clock and only re-anchors it when the two have actually separated.
    const AudioDriftSeconds = 0.1

    // A short presentation stall can drain in order while the sound device keeps playing.
    internal const AudioCatchUpSeconds = 0.75
    const BackdropColors = "view_Bk 0xFF000000"

    // How many times the stillness of a resting scroll bar the veils wait before they leave: a
    // film is watched, not read, so the hand is given longer to come back to the controls.
    const VeilRestFactor = 3_u64

    // How far past the clock a resync jump may land.
    //
    // A stream whose sync frames are seconds apart would turn a resync into a scene change; past
    // this bound the player keeps walking below speed instead of teleporting.
    internal const ResyncMaxJumpSeconds = 15.0

    // How many pictures the queue holds again before the clock restarts after a jump.
    //
    // A decoder that has just restarted on a key picture has nothing in hand, and starting the
    // clock on the first one it produces asks it for real time from a standing start: it falls
    // behind within the second and jumps again, which is a stutter that feeds itself. Waiting for a
    // few pictures costs a fraction of a second once and buys a queue to play out of.
    internal const MinRebufferPictures = 4_u32

    // Let intermittent compositor stalls settle before starting the audio clock.
    internal const StartupSteadyPaintUs  = 250_000_u64
    internal const StartupPaintTimeoutUs = 1_500_000_u64

    // How much memory the decoded run-ahead may hold, and how many pictures it may hold at all.
    //
    // A frame-threaded decoder delivers pictures in runs separated by the cost of one key picture,
    // which at 4K is well over a hundred milliseconds. The queue exists to cover exactly that gap,
    // so it is sized in bytes: a 4K stream gets the few pictures that cover it, and a small stream
    // gets a deeper one for the same memory.
    internal const MinPrefetchBytes = 64 * 1024 * 1024_u64
    internal const MinPrefetchPictures = 2_u64
    internal const MinWorkerQueuePictures = 12_u32

    // How many damaged ranges in a row a film can start with before the viewer gives up on it.
    internal const MaxDamagedStart = 8_u32

    // Names the absence of a queue slot.
    internal const NoSlot = Swag.U32.Max

    // What the opening worker publishes in `openState`: still running, opened, or failed.
    const OpenRunning   = 0_u32
    const OpenSucceeded = 1_u32
    const OpenFailed    = 2_u32
}

// Returns the decoded-picture count that fits the run-ahead budget.
func videoPictureBytes(width, height: s32, planar: bool)->u64 => cast(u64, width) * cast(u64, height) * (planar ? 3 : 6) / 2

func prefetchSlotCount(memorySlots, processorSlots: u64)->u32 => cast(u32, Math.max(MinPrefetchPictures, Math.min(memorySlots, Math.min(processorSlots, cast(u64, Swag.U32.Max)))))

// Returns the queue depth required after a seek without exceeding the available slots.
func rebufferPictureCount(slotCount, count: u32)->u64 => Math.min(cast(u64, count), cast(u64, slotCount))

// Reports whether the samples indexed so far reach the movie time `seconds`.
func soundCovers(sound: *const SoundFile, seconds: f64)->bool
{
    let local = seconds - sound.timelineStartSeconds()
    if local < 0
    {
        return false
    }

    let wanted = cast(u64, Math.ceil(local * cast(f64, sound.sampleRateHz())))
    return wanted < sound.sampleFrameCount()
}

// Returns the sample frame that plays at the movie time `seconds`, counted from the sound's own timeline start.
func soundSample(sound: *const SoundFile, seconds: f64)->u64
{
    let local = Math.max(seconds - sound.timelineStartSeconds(), 0)
    return cast(u64, Math.round(local * cast(f64, sound.sampleRateHz())))
}

// One decoded picture of the run-ahead queue.
//
// A codec reconstructs planar 4:2:0 and the renderer converts where it draws, so a queued picture
// is the planes themselves. That is both the cheaper decode and the smaller queue: three planes
// are half the bytes of the packed picture they would have become.
struct Slot
{
    planes:   PlanarFrame
    deep:     DeepFrame     // Used by a high dynamic range stream, whose colors the renderer converts.
    isDeep:   bool
    image:    Image     // Used only by a stream whose codec does not reconstruct planes.
    index:    u64
    shown:    struct {width, height: s32}     // Size the picture is shown at.
    position: FramePosition            // Where a picture past the indexed part stands, provisional then.
}

// Plays a movie with its sound and subtitle tracks, decoding pictures ahead of the clock on a worker thread.
#[Swag.NoCopy, Swag.ReflectPublic]
struct Panel
{
    using wnd: Wnd

    // The picture and subtitle overlay live in the document. Transport belongs to the host's
    // bottom command panel; its controls are named here for playback and option handling.
    late
    {
        imageView:       *ImageView
        subtitleOverlay: *SubtitleOverlay
        commands:        *Wnd
        bottomVeil:      *BottomVeil
        timeline:        *VideoTimeline
        playButton:      *IconButton
        optionsButton:   *IconButton
        tracksButton:    *IconButton
        volumeControl:   *Viewer.VolumeControl
    }

    seekOverlay:   maybe *SeekOverlay
    subtitleToast: maybe *Toast
    frameToast:    maybe *Toast

    // Copy and save share a worker with a reader of its own. A destination selects file output.
    frameExport:     Swag.Task!{Image}
    frameExporting:  bool
    frameExportPath: String

    // Timeline previews: one low-priority decode at a time on a reader of its own.
    preview:          maybe *TimelinePreview
    previewTiles:     PreviewTiles
    previewLoad:      Swag.Task!{PreviewTile}
    previewReader:    Video.Reader     // Owned by the task while it runs.
    previewWanted:    Swag.AtomicValue!{u64}     // Place under the pointer, read by the running task.
    previewLoading:   u64
    previewDecoding:  bool
    previewCost:      u64
    previewRest:      Time.Stopwatch
    previewIdle:      Time.Stopwatch
    previewSeekWait:  Time.Stopwatch
    previewSeekDelay: u64 = 150     // Milliseconds a paused seek waits for its picture before the preview shows.

    subtitleLoad:        Viewer.BackgroundLoad!{LoadedSubtitle}
    pictureLoad:         Viewer.BackgroundLoad!{Subtitle.Picture}
    pictureTrack:        maybe *const Subtitle.PictureTrack     // Track of the subtitle picture shown or being read.
    pictureCue:          u64 = Swag.U64.Max     // Its cue, or none.
    pendingSubtitle:     String
    subtitleDelay:       f64
    manualSubtitleIndex: u32 = Swag.U32.Max
    seekHistory:         Viewer.History!{f64}     // Times the reader left by a deliberate jump.
    loopStart:           f64 = -1     // Second a looped passage starts at, negative without one.
    loopEnd:             f64 = -1     // Second it ends at, negative while only its start is set.
    helpLine:            maybe *HintLine

    chapters:        ChapterMarks
    chapterShown:    u64 = NoChapter     // Chapter named beside the time.
    pendingChapters: ChapterMarks        // Handed to the GUI with the opened reader.

    // The veils leave when the hand rests away from them, unless a timeline is being dragged or
    // an options page is open.
    veilsShown:      bool
    veilsHeld:       bool
    dropHighlight:   maybe *FileDropHighlight
    veilClock:       Time.Stopwatch     // Time since the pointer last moved.
    pointerKnown:    bool
    pointerPosition: Math.Point

    // Opening and decoding run on the same persistent worker, preserving codec allocator and
    // thread affinity. `openState` holds one of the `Open` states.
    openFileName:         String
    requestedProgram:     u32              // Program of a multiplexed stream chosen for this file, zero for the default.
    pendingVideo:         Reader
    fileVersion:          File.Version     // Handed to the GUI with the opened reader.
    openFailure:          Viewer.FailureDiagnostic
    openState:            u32
    openFinished:         bool
    informationReady:     bool
    informationFrames:    u64
    informationAudio:     u32
    informationSubtitles: u32
    information:          MediaInfoData
    presentationCadence:  f64     // Verified from the opened MP4 index before publishing the reader.

    // Opening retains bounded metadata while progressive indexes and payloads stay in the file.
    video:               Reader
    planar:              bool     // The codec hands its pictures over without converting them.
    isDeep:              bool     // The pictures are PQ or HLG and leave the conversion to the renderer.
    audio:               maybe *const SoundFile
    voice:               maybe *Voice
    audioTrackIndex:     u32
    audioEngineAcquired: bool
    subtitleSource:      SubtitleSource
    transportInset:      f32
    subtitleInsetMotion: AnimationHandle
    subtitleTrackIndex:  u32 = NoSubtitle
    subtitleTextCount:   u32     // Text tracks the film had when that index was right.
    subtitleReady:       bool
    subtitleLastSeconds: f64 = -1
    subtitleNextChange:  f64

    // Decoded pictures waiting for their turn on screen.
    //
    // A frame-threaded decoder does not deliver one picture every so many milliseconds: it
    // delivers a run of them and then spends a hundred milliseconds or more on the next key
    // picture, which arrives once a second and blocks every picture that predicts from it.
    // Presenting straight off the decoder therefore stutters even when the average rate is
    // several times what the clock asks for. The run-ahead absorbs that: the decoder fills the
    // queue while it is fast and the clock drains it while the key picture is being decoded.
    slots:     Array!{Slot}
    slotCount: u32

    // Exactly one decode owns `video` and one free slot at a time. It runs on an executor of its
    // own instead of occupying a scheduler worker: the codec can therefore give all global workers
    // to entropy parsing, reconstruction, filtering, and color conversion. Its end reaches this
    // view as a task event, which is what a retirement waits for.
    decode:         Swag.Task
    decodeExecutor: Swag.Executor
    decodeWake:     Sync.Event
    queueLock:      Swag.Mutex

    // Queue state, all read and written under `queueLock`.
    //
    // `ready` holds the slots that carry a decoded picture, oldest first. The order *is* the
    // queue, so taking from the front has to preserve it, which is what `removeAtOrdered` is for:
    // the unstable remove swaps the newest picture to the front, and the ones it steps over are
    // then never taken at all. Playback still looks sequential when that happens, because the
    // front keeps advancing by one — what is lost is the run-ahead itself, which silently shrinks
    // to two pictures however many slots are reported full.
    //
    // Both sides of this queue mutate it. Fixed storage keeps a decoder thread from reallocating
    // an array owned by the GUI allocator when the queue grows from two entries to four.
    ready:       Array!{u32}
    freeSlots:   Array!{u32}
    nextDecode:  u64     // Frame the producer takes next.
    produceFrom: u64     // Frame the producer was last aimed at.
    inFlight:    u32     // Pictures being decoded right now.
    generation:  u32     // Bumped by every reposition, so a stale result is dropped.
    failureText: String
    hasFailure:  bool
    damaged:     FrameRange     // Frames the producer last went past because the film has no picture for them.
    damagedRuns: u32            // Damaged ranges met since the last picture that decoded.
    hasDecoded:  bool           // A picture of this film decoded.
    awaitsIndex: bool           // A provisional picture was decoded: nothing follows before it has its rank.

    // The provisional picture on screen, while the index of the film does not reach it. The clock and
    // the sound wait there.
    provisional: FramePosition

    // Last position read from the sound. Playback re-anchors on it only when it moves, so a
    // stalled output device cannot stop the picture.
    audioClockLast: f64 = -1

    awaitingFrame:        bool
    anchorPending:        bool     // The next published picture re-anchors the playback clock on itself.
    hasFrame:             bool
    resumeAudioAfterSeek: bool
    keepsReplacedTracks:  bool     // A voice that failed to stop may still read a replaced track.
    audioRangePending:    bool     // The progressive sound index does not reach the picture yet.

    timer:              maybe *Timer
    clock:              Time.Stopwatch
    elapsed:            f64
    frameIndex:         u64
    playing:            bool
    thumbnail:          bool
    autoPlayPending:    bool = true
    startupPaintClock:  Time.Stopwatch
    startupPaintTick:   u64
    startupSteadySince: u64
    sceneViewport:      Math.Point
    sceneScratch:       PlanarFrame
    deepScratch:        DeepFrame
    sceneSeconds:       f64  = -1
    sceneSilent:        bool
    keepPlayingHidden:  bool
    sceneManaged:       bool
    sceneOwnsEnd:       bool
    sceneToggle:        maybe func||()->bool
    sceneStop:          maybe func||()->bool
    sceneSeek:          maybe func||(f64)
    muted:              bool
    playbackRate:       f64  = 1
    optionsOpen:        bool
    volume:             f32  = 1
    details:            String        // What the footer reads under the film.
    factsRate:          FrameRate     // The rate the footer and the sheet were last given.
    factsDuration:      f64  = -1     // The length they were last given, negative before the first.
    metadataReady:      bool
    audioReady:         bool
    timelineReady:      bool
    timelineChanging:   bool
    services:           Viewer.HostServices
    retireRequested:    bool
    retired:            bool

    // Pixel column the timeline thumb was last pushed to, so a value that would not move it is
    // not pushed at all.
    timelinePixel: s32 = -1

    // Whole second and length the clock was last written with, for the same reason.
    clockSecond: s64 = -1
    clockLength: f64 = -1
}

private impl Panel
{
    // Finishes teardown after the decoder thread has stopped touching the reader and frame queue.
    mtd finishRetire()
    {
        if .retired
        {
            return
        }

        .decode.wait()
        .frameExport.wait()
        .previewLoad.wait()
        .previewReader.close()
        .previewTiles.clear()
        .decodeExecutor.close()
        if .decodeWake.isValid()
        {
            .decodeWake.release()
        }

        // GUI destruction is deferred until the replacement has a picture to present. Release
        // the run-ahead queue now, but leave the displayed image alive so the content does not
        // flash to its background between two movies.
        .slots.clear()
        .ready.clear()
        .freeSlots.clear()

        if .voice
        {
            catch .voice.stop()
            .voice.destroy()
            .voice = null
        }

        if .audioEngineAcquired
        {
            Sound.releaseEngine()
            .audioEngineAcquired = false
        }

        .pendingVideo.close()
        .video.close()
        .retired = true
    }

    // Requests teardown, and reports whether deferred GUI destruction may release this view.
    mtd retire()->bool
    {
        if .retired
        {
            return true
        }

        if not .retireRequested
        {
            .retireRequested = true
            .stopTimer(ref .timer)

            // A voice borrows its SoundFile from the reader. Release it before the decoder
            // thread closes that reader in the background.
            if .voice
            {
                catch .voice.stop()
                .voice.destroy()
                .voice = null
                .audio = null
            }

            if .audioEngineAcquired
            {
                Sound.releaseEngine()
                .audioEngineAcquired = false
            }

            if .decode.isPending()
            {
                .video.requestCancel()
                .decode.cancel()
                .decodeWake.signal()
            }
        }

        let subtitlesRetired = .subtitleLoad.retire()
        let picturesRetired  = .pictureLoad.retire()
        .frameExport.cancel()
        .previewLoad.cancel()
        if .decode.isPending() or
           .frameExport.isPending() or
           .previewLoad.isPending() or
           not subtitlesRetired or
           not picturesRetired
        {
            return false
        }

        .finishRetire()
        return true
    }

    // Tears the view down for window destruction, which, unlike file selection, may wait for the decoder thread.
    mtd retireBlocking()
    {
        discard .retire()
        .finishRetire()
    }

    mtd retranslate()
    {
        if .retireRequested
        {
            return
        }

        let strings = texts()
        .playButton.toolTip            = .playing ? strings.ui_TipPause : strings.ui_TipPlay
        .timeline.toolTip              = strings.ui_TipSeek
        .tracksButton.toolTip          = strings.ui_TipTracks
        .optionsButton.toolTip         = strings.ui_TipOptions
        .bottomVeil.timeButton.toolTip = strings.ui_TipTime
        .refreshHelp()

        .refreshDetails()
        .refreshControls()
        .refreshChapterMarks()

        // The sheet's snapshot holds words of the interface, such as a channel layout or where an
        // attached subtitle file comes from, so it is written again in the new language.
        .informationReady = false
        .refreshInformation()
    }
}

// Adds what the container declares of one track: its own identity and the flags it carries.
private func addTrackFacts(measures: *Array!{String}, info: maybe *const TrackInfo)
{
    if not info
    {
        return
    }

    let strings = texts()
    if info.id
    {
        measures.add(Format.toString(strings.ui_TrackId, info.id))
    }

    if info.isDefault
    {
        measures.add(String.from(strings.ui_TrackDefault))
    }

    if info.isForced
    {
        measures.add(String.from(strings.ui_TrackForced))
    }
}

private func isoBmffBrandText(id: u32, quotePadding = false)->String
{
    var brand: String
    for index in 4
    {
        let byte = cast(u8, (id >> cast(u32, (3 - index) * 8)) & 0xFF)
        if byte < 0x20 or byte >= 0x7F
        {
            return Format.toString("0x%{X08}", id)
        }

        brand.append(cast(rune, byte))
    }

    if quotePadding and (brand.toString()[0] == ' '_u8 or brand.toString()[3] == ' '_u8)
    {
        return Format.toString("“%”", brand)
    }

    return brand
}

private func describeIsoBmffFileType(sheet: *InfoSheet, fileType: IsoBmffFileType)
{
    if not fileType.present
    {
        return
    }

    let strings = texts()
    let version = Format.toString("%", fileType.minorVersion)
    sheet.addSection(strings.ui_IsoBmffFileType)
    sheet.addReading(strings.ui_IsoBmffMajorBrand, isoBmffBrandText(fileType.majorBrand, quotePadding: true), copyValue: isoBmffBrandText(fileType.majorBrand))
    sheet.addReading(strings.ui_IsoBmffMinorVersion, version, copyValue: version)

    let retained = fileType.retainedBrandCount()
    if not retained
    {
        sheet.addReading(strings.ui_IsoBmffBrands, strings.ui_IsoBmffNoBrands, mono: false)
        return
    }

    var brands: String
    var copy:   String
    for index in retained
    {
        if index
        {
            brands += " · "
            copy   += "\n"
        }

        let brand = fileType.compatibleBrand(index)
        brands += isoBmffBrandText(brand, quotePadding: true)
        copy   += isoBmffBrandText(brand)
    }

    sheet.addReading(strings.ui_IsoBmffBrands, brands, copyValue: copy)
    if retained < fileType.compatibleBrandCount
    {
        sheet.addNote(Format.toString(strings.ui_IsoBmffBrandsOmitted, fileType.compatibleBrandCount - retained))
    }
}

private func sourceColorCodeText(code: u16, name: string)->String
{
    let strings = texts()
    if code == 2
    {
        return Format.toString(strings.ui_AvcColorNamedCode, strings.ui_AvcColorUnspecified, code)
    }

    if name.count
    {
        return Format.toString(strings.ui_AvcColorNamedCode, name, code)
    }

    return Format.toString(strings.ui_AvcColorCode, code)
}

private func describeSourceColorCodes(sheet: *InfoSheet, primaries, transfer, matrix: u16)
{
    let strings       = texts()
    let primariesName = primaries == 1 ? "BT.709" : (primaries == 6 ? "SMPTE 170M" : (primaries == 9 ? "BT.2020" : ""))
    let transferName  = transfer == 1 ? "BT.709" : (transfer == 11 ? "IEC 61966-2-4" : "")
    let matrixName    = matrix == 1 ? "BT.709" : (matrix == 6 ? "SMPTE 170M" : (matrix == 9 ? "BT.2020 NCL" : ""))
    sheet.addReading(strings.ui_AvcColorPrimaries, sourceColorCodeText(primaries, primariesName), mono: false)
    sheet.addReading(strings.ui_AvcColorTransfer, sourceColorCodeText(transfer, transferName), mono: false)
    sheet.addReading(strings.ui_AvcColorMatrix, sourceColorCodeText(matrix, matrixName), mono: false)
}

internal func describeIsoBmffColor(sheet: *InfoSheet, color: IsoBmffColorDescription)
    where ends sheet
{
    if color.kind == .None
    {
        return
    }

    let strings = texts()
    sheet.addSection(strings.ui_IsoBmffColor)
    sheet.addReading(strings.ui_IsoBmffColorKind, color.kind == .Nclx ? "nclx" : "nclc")
    let range = color.range == .Unspecified ? strings.ui_AvcColorUnspecified :
                (color.range == .Full ? strings.ui_AvcColorFull : strings.ui_AvcColorLimited)
    sheet.addReading(strings.ui_AvcColorRange, range, mono: false)
    describeSourceColorCodes(sheet, color.primaries, color.transfer, color.matrix)
}

impl Panel
{
    mtd describeInformation(sheet: *InfoSheet)
        where ends sheet
    {
        .information.describe(sheet)

        let info = .video.streamInfo()
        describeIsoBmffFileType(sheet, info.isoBmffFileType)
        describeIsoBmffColor(sheet, info.isoBmffColor)
        .describeChapterInformation(sheet)

        let color = info.avcColor
        if color.range == .Unspecified
        {
            return
        }

        let strings = texts()
        sheet.addSection(strings.ui_AvcColor)
        sheet.addReading(strings.ui_AvcColorRange, color.range == .Full ? strings.ui_AvcColorFull : strings.ui_AvcColorLimited, mono: false)
        if color.hasColorDescription
        {
            describeSourceColorCodes(sheet, cast(u16, color.primaries), cast(u16, color.transfer), cast(u16, color.matrix))
        }
    }

    mtd frameSeconds(index: u64)->f64 => .retireRequested ? .elapsed : .video.frameTimestamp(index)

    // Reports whether the file is still opening or a requested picture has not reached the screen.
    mtd isLoading()->bool => not .openFinished or .awaitingFrame

    // Reports the opening phase until the first decoded picture reaches the screen.
    mtd readLoadingProgress()->Viewer.LoadingProgress
    {
        if not .openFinished
        {
            return {phase: .Opening}
        }

        if .awaitingFrame and not .hasFrame
        {
            return {phase: .ReadingFirstPage}
        }

        return {}
    }

    // Reports whether the host should cover the view: no picture has been shown yet, or a requested one is still decoding.
    mtd needsLoadingOverlay()->bool => not .hasFrame or .awaitingFrame

    // Returns the playback position in source seconds.
    mtd currentSeconds()->f64
    {
        if .sceneSeconds >= 0
        {
            return .sceneSeconds
        }

        if not .playing or .startupPaintClock.isRunning()
        {
            return .elapsed
        }

        return .elapsed + cast(f64, .clock.elapsedMicroseconds()) / 1_000_000.0 * .playbackRate
    }

    // Changes the playback rate while keeping the current position and time labels in source time.
    //
    // The silent clock and the sound scale together: the voice consumes source samples at this
    // ratio, so the position it reports keeps advancing in source seconds and the ordinary drift
    // correction stays valid. Pitch follows the rate, since the voice resamples without preserving it.
    mtd setPlaybackRate(rate: f64)
    {
        if rate == .playbackRate
        {
            return
        }

        // Re-anchor first, so the time already spent on the old rate is not replayed at the new one.
        .elapsed = .currentSeconds()
        if .playing
        {
            .clock.restart()
        }

        .playbackRate = rate

        // A backend that refuses the ratio keeps playing at 1x, and the audio clock then simply
        // keeps correcting the picture back onto the sound.
        if .voice
        {
            catch .voice.setFrequencyRatio(cast(f32, rate))
        }

        .refreshDetails()
    }

    // Pulls the playback timeline back onto the sound whenever the two have separated.
    //
    // The sound is the master clock: a picture is presented at the time the output device has
    // reached, and the sound timeline is never moved to conceal video decode latency. What the
    // player must not do is *become* that position. A device that reports the same position twice
    // is a clock that has stopped — an output that never consumes what it was given reports zero
    // forever — and a player reading it directly would hold one picture on screen for good.
    // Playback therefore keeps its own clock and lets the sound correct it, which also removes
    // the jitter of following a position that only moves once per output buffer.
    mtd followAudioClock()
    {
        if not .playing or not .voice or .audioRangePending or .resumeAudioAfterSeek
        {
            return
        }

        let position = .audio!.timelineStartSeconds() + .voice.playbackPositionSeconds()
        if position == .audioClockLast
        {
            return
        }

        .audioClockLast = position
        if Math.abs(position - .currentSeconds()) <= AudioDriftSeconds
        {
            return
        }

        .elapsed = position
        .clock.restart()
    }

    // Starts the sound at the current position and takes the clock from it. Waits instead while the
    // decoded audio does not cover that position, and reports a failure when the device cannot seek
    // or play.
    mtd resumeAudio()
    {
        if .startupPaintClock.isRunning()
        {
            return
        }

        if .sceneSilent or not .voice or not .audio
        {
            .resumeAudioAfterSeek = false
            return
        }

        if not soundCovers(.audio, .currentSeconds())
        {
            .audioRangePending = true
            return
        }

        if .resumeAudioAfterSeek
        {
            let sample = soundSample(.audio, .currentSeconds())
            catch .voice.seekSampleFrame(sample) as e
            {
                .resumeAudioAfterSeek = false
                .playing = false
                .audioRangePending    = false
                catch .voice.pause()
                .services.failed(me, Viewer.failureText(e))
                return
            }
        }

        .resumeAudioAfterSeek = false
        .audioRangePending    = false
        catch .voice.play() as e
        {
            .playing = false
            .refreshTransport()
            .services.failed(me, Viewer.failureText(e))
            return
        }

        .audioClockLast = .audio.timelineStartSeconds() + .voice.playbackPositionSeconds()
        .elapsed        = .audioClockLast
        .clock.restart()
    }

    // Shows the state of the transport, then where playback stands. Every presented picture
    // calls this, so the play icon, whose change lays the veil out again, follows only the state.
    mtd refreshTransport()
    {
        let icon = .playing ? ThemeIcons.Pause : ThemeIcons.Play
        if .playButton.icon.index != cast(s32, icon)
        {
            .playButton.setIcon(.theme().icon(icon, themeActionIconSize(.themeMetrics())))
            .playButton.toolTip = .playing ? texts().ui_TipPause : texts().ui_TipPlay
        }

        .playButton.enable(.hasFrame)
        .refreshControls()
        .refreshTime()
    }

    // Updates the time label and the timeline thumb. The thumb moves only by whole pixels and never
    // while the user drags it.
    mtd refreshTime()
    {
        // The decode worker can release the reader as soon as retirement is requested.
        if .retireRequested
        {
            return
        }

        let duration = cast(f64, .video.durationInSeconds())
        let seconds  = Math.clamp(.currentSeconds(), 0, duration)

        // Push the thumb only where it would actually move. A timeline is a couple of thousand
        // pixels at most and a recording is hours long, so one pixel of travel is seconds of
        // playback: pushed on every tick the slider invalidates a hundred times a second for a
        // position nobody can tell apart. What that costs is not the slider — it is that the
        // repainted region then spans from the command bar to the picture, so the surface repaints
        // its whole hierarchy and chrome instead of the one view that changed.
        if not .timelineChanging
        {
            // A timeline not laid out yet has no pixels to tell positions apart by.
            let width = .timeline.position.width
            if duration <= 0 or width <= 1
            {
                .timeline.setValueWithoutGesture(cast(f32, seconds))
            }
            else
            {
                let pixel = cast(s32, (seconds / duration * cast(f64, width)))
                if pixel != .timelinePixel
                {
                    .timelinePixel = pixel
                    .timeline.setValueWithoutGesture(cast(f32, seconds))
                }
            }
        }

        // The clock reads whole seconds, so it is written again only when one of them changes.
        let second = cast(s64, Math.floor(seconds))
        if second != .clockSecond or duration != .clockLength
        {
            .clockSecond = second
            .clockLength = duration
            .bottomVeil.setTime(Viewer.timeText(seconds), Viewer.durationText(duration))
        }

        .refreshChapter()

        // What the index has reached is what the timeline shows as read.
        let known = .video.frameCount()
        if known and duration > 0
        {
            .timeline.setBuffered(cast(f32, Math.min(.frameSeconds(known - 1), duration)))
        }
    }

    // Returns the time the bottom veil writes: played, then the length.
    mtd timeText()->String => .bottomVeil.timeText()

    mtd seekSeconds(seconds: f64)
    {
        let duration = cast(f64, .video.durationInSeconds())
        let target   = Math.clamp(seconds, 0, duration)
        .seekFrame(.video.frameAtTime(target))
    }

    // Remembers one deliberate jump; decoder resync, looping and state restoration bypass it.
    mtd jumpTo(seconds: f64)
        where ends .seekHistory.backVisits
    {
        if not .hasFrame
        {
            return
        }

        .seekHistory.visit(.currentSeconds())
        .moveTo(seconds)
    }

    // Moves the film, and the scene that shares its clock, without recording where it stood.
    private mtd moveTo(seconds: f64)
    {
        .seekSeconds(seconds)
        if .sceneSeek
        {
            .sceneSeek(Math.clamp(seconds, 0, .video.durationInSeconds()))
        }
    }

    // Starts a looped passage where playback stands; an end before it no longer holds.
    mtd setLoopStart()
    {
        if not .hasFrame
        {
            return
        }

        .loopStart = .currentSeconds()
        if .loopEnd <= .loopStart
        {
            .loopEnd = -1
        }

        .refreshLoop()
    }

    // Ends the looped passage where playback stands, from its start, or from the beginning when
    // none was set. A point at or before the start sets nothing.
    mtd setLoopEnd()
    {
        if not .hasFrame
        {
            return
        }

        let position = .currentSeconds()
        let start    = .loopStart >= 0 ? .loopStart : 0
        if position <= start
        {
            return
        }

        .loopStart = start
        .loopEnd   = position
        .refreshLoop()
    }

    // Replaces both endpoints together. Editing the passage does not seek or change playback.
    mtd setLoopRange(start, end: f64)->bool
    {
        if not (.canEditLoopRange() and start >= 0 and end > start and end <= .video.durationInSeconds())
        {
            return false
        }

        .loopStart = start
        .loopEnd   = end
        .refreshLoop()
        return true
    }

    // Plays the film through again, without a looped passage.
    mtd clearLoop()
    {
        .loopStart = -1
        .loopEnd   = -1
        .refreshLoop()
    }

    // Shows the looped passage on the timeline and in the summary.
    mtd refreshLoop()
    {
        .timeline.loopStart = cast(f32, .loopStart)
        .timeline.loopEnd   = cast(f32, .loopEnd)
        .timeline.invalidate()
        .refreshDetails()
    }

    // Plays a looped passage again from its start once playback has reached its end; reports
    // whether it did. The return is not a jump the reader can undo.
    mtd followLoop()->bool
    {
        if .loopStart < 0 or .loopEnd <= .loopStart or .currentSeconds() < .loopEnd
        {
            return false
        }

        .seekSeconds(.loopStart)
        return true
    }

    // Returns to where the last jump left from; [[Panel.redoSeek]] comes back.
    mtd undoSeek()
        where ends .seekHistory.forwardVisits
    {
        if .hasFrame and .seekHistory.canGoBack()
        {
            .moveTo(.seekHistory.back(.currentSeconds()))
        }
    }

    // Comes back to where the last return left from.
    mtd redoSeek()
        where ends .seekHistory.backVisits
    {
        if .hasFrame and .seekHistory.canGoForward()
        {
            .moveTo(.seekHistory.forward(.currentSeconds()))
        }
    }

    mtd seekRelative(seconds: f64)
        where ends .children
        where ends .seekHistory.backVisits
    {
        .jumpTo(.currentSeconds() + seconds)
        .showSeekFeedback(seconds)
    }

    mtd showSeekFeedback(seconds: f64)
        where ends .children
    {
        if not .seekOverlay
        {
            .seekOverlay = SeekOverlay.create(me)
        }

        .seekOverlay.showSeek(seconds)
    }

    mtd setSceneSilent(silent: bool)
    {
        if .sceneSilent == silent
        {
            return
        }

        .elapsed = .currentSeconds()
        .startupPaintClock.reset()
        .clock.restart()
        .sceneSilent = silent
        if not .voice
        {
            return
        }

        catch .voice.setVolume(.muted or .sceneSilent ? 0 : .volume)
        if silent
        {
            catch .voice.pause()
            if .playing
            {
                .clock.restart()
            }
        }
        else if .playing
        {
            .resumeAudioAfterSeek = true
            .resumeAudio()
        }
    }

    mtd setMuted(muted: bool)
    {
        .muted = muted
        .volumeControl.showMuted(muted)
        if .voice
        {
            catch .voice.setVolume(muted or .sceneSilent ? 0 : .volume)
        }
    }

    // Sets the playback volume, from 0 to 1.
    mtd setVolume(volume: f32)
    {
        .volume = Math.clamp(volume, 0, 1)
        .volumeControl.showVolume(.volume)
        if .voice and not .muted and not .sceneSilent
        {
            catch .voice.setVolume(.volume)
        }
    }
}

private impl IWnd for Panel
{
    mtd impl onCommandEvent(evt: *CommandEvent)
    {
        evt.accepted = Utf8.startsWith(evt.id, "scope.video.") and
                       Viewer.executeCommand(func|view = me|(entries) { view.describeLens(entries) }, .theme(), evt)
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        switch evt.kind
        {
        case .LanguageChanged: .retranslate()
        case .ThemeChanged:    .subtitleOverlay.applySettings()
        default: evt.accepted = false
        }
    }

    mtd impl onTimerEvent(evt: *TimerEvent)
    {
        if .retireRequested or evt.timer != .timer
        {
            evt.accepted = false
            return
        }

        if not .sceneManaged
        {
            .updatePlayback()
        }

        if not .retireRequested and not .isPendingDestroy
        {
            if not .pendingSubtitle.isEmpty() and not .subtitleLoad.started
            {
                let path = #move .pendingSubtitle
                .loadSubtitle(path)
            }

            .finishSubtitleLoad()
            .finishFrameExport()
            .finishSubtitles()
            .refreshTime()
            .refreshSubtitle()
            .updatePreview()
            .settleVeils(.veilClock.elapsedMilliseconds())
        }
    }

    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        if .bottomVeil != null
        {
            .arrangeVeils()
        }
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        if evt.kind == .Pressed and
           evt.button == .Right and
           .hasPausedFrame() and
           .imageView.pixelAt(.imageView.surfaceToLocal(evt.surfacePos)).inside
        {
            .showFrameMenu(evt.surfacePos)
            return
        }

        if evt.kind == .Move and evt.delta != {}
        {
            .notePointer(evt.surfacePos, false)
        }

        evt.accepted = false
    }

    // Defer file access until the native drag loop has released its source window.
    mtd impl onDragDropEvent(evt: *DragDropEvent)
    {
        if evt.kind == .Leave
        {
            .dropHighlight?.leave()
            evt.accepted = false
            return
        }

        let fileName = evt.data.singleFile()
        let effect   = pickDropEffect(evt.allowed & (DropEffect.Copy | DropEffect.Link), evt.modifiers)
        if not fileName or not hasSubtitleExtension(fileName) or not .hasFrame or effect == .None
        {
            .dropHighlight?.leave()
            evt.accepted = false
            return
        }

        evt.effect = effect
        if evt.kind == .Drop
        {
            .dropHighlight?.leave()
            .pendingSubtitle = fileName
        }
        else
        {
            if not .dropHighlight
            {
                .dropHighlight = FileDropHighlight.create(me, "")
            }

            .dropHighlight.showTarget(false)
        }
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .showPointer()
        .retireBlocking()
    }

    // The host keeps a viewer the reader switched away from, to bring it back as it was, so a
    // hidden player pauses: neither its sound nor its end may go on behind another viewer.
    mtd impl onStateEvent(evt: *StateEvent)
    {
        if evt.kind == .Hide
        {
            .showPointer()
            if .playing and not .keepPlayingHidden
            {
                .togglePlayback()
            }
        }
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        if evt.kind != .Pressed
        {
            evt.accepted = false
            return
        }

        let direction = Viewer.historyKeyDirection(evt)
        if direction
        {
            evt.accepted = direction < 0 ? .seekHistory.canGoBack() : .seekHistory.canGoForward()
            if evt.accepted
            {
                .sendCommandEvent(direction < 0 ? "scope.video.undoSeek" : FilmCommands.RedoSeek)
            }

            return
        }

        let control = evt.modifiers == .Control
        let shift   = evt.modifiers == .Shift
        let plain   = evt.modifiers == .None
        switch evt.key
        {
        case .G where control:
            .sendCommandEvent("scope.video.goToTime")

        case .Oem4 where plain:
            .sendCommandEvent("scope.video.loopStart")

        case .Oem6 where plain:
            .sendCommandEvent("scope.video.loopEnd")

        case .C where control:
            .sendCommandEvent("scope.video.copyFrame")

        case .Left, .Right where control:
            .sendCommandEvent(evt.key == .Right ? "scope.video.nextFrame" : "scope.video.previousFrame")

        case .Left, .Right where shift:
            let rate = Viewer.playbackRateStep(.playbackRate, evt.key == .Right ? 1 : -1)
            .sendCommand!{SpeedOptions}(FilmCommands.Speed, {rate: Format.toString("%{f2}", rate).toString()})

        case .Space, .MediaPlayPause where plain:
            .sendCommandEvent("scope.video.playPause")

        case .Left where plain:
            .sendCommandEvent("scope.video.seekBackward")

        case .Right where plain:
            .sendCommandEvent("scope.video.seekForward")

        case .M, .VolumeMute where plain:
            .sendCommandEvent("scope.video.mute")

        case .Up where plain:
            .sendCommand!{VolumeOptions}(FilmCommands.Volume, {step: 1})

        case .Down where plain:
            .sendCommand!{VolumeOptions}(FilmCommands.Volume, {step: -1})

        case .Home where plain:
            .sendCommand!{Viewer.PositionOptions}("scope.video.goToTime", {position: 0})

        case .PageUp, .PageDown where plain and .chapters.list().count:
            .sendCommandEvent(evt.key == .PageDown ? FilmCommands.NextChapter : FilmCommands.PreviousChapter)

        case .MediaStop where plain:
            .sendCommandEvent("scope.video.stop")

        default:
            evt.accepted = false
        }

        if evt.accepted and evt.key != .G and evt.key != .C
        {
            .notePlaybackGesture()
        }
    }
}

private impl Panel
{
    // Refreshes the snapshot when progressive indexing discovers stream or track properties, and
    // tells the host, whose sheet gives them. A change the counts do not show, such as a corrected
    // rate or a replaced subtitle file, clears `informationReady` first.
    mtd refreshInformation()
    {
        if not .video.isOpen()
        {
            return
        }

        let frames    = .video.frameCount()
        let audio     = .video.audioTrackCount()
        let subtitles = .embeddedSubtitleCount()
        if .informationReady and
           frames == .informationFrames and
           audio == .informationAudio and
           subtitles == .informationSubtitles
        {
            return
        }

        .informationReady     = true
        .informationFrames    = frames
        .informationAudio     = audio
        .informationSubtitles = subtitles

        // The length and the picture size head the sheet; the window adds the size of the file.
        var data: MediaInfoData
        let duration = .video.durationInSeconds()
        if duration > 0
        {
            data.addFigure(.Duration, Viewer.durationText(duration))
        }

        data.add(.Video, group: true)
        data.add(.Format, .video.streamFormat().name)
        if .video.streamInfo().codecName.count
        {
            data.add(.Codec, .video.streamInfo().codecName)
        }

        data.add(.Dimensions, Format.toString("% × % px", .video.width(), .video.height()))
        let display = presentedVideoSize(ref .video)
        if display.width != .video.width() or display.height != .video.height()
        {
            data.add(.DisplaySize, Format.toString("% × % px", display.width, display.height))
        }

        data.add(.AspectRatio, presentedVideoAspectRatio(ref .video))
        let pixelAspect = videoPixelAspectRatio(ref .video)
        if pixelAspect.count
        {
            data.add(.PixelAspectRatio, pixelAspect)
        }

        let rate    = .video.frameRate()
        let average = videoRateIsAverage(ref .video)
        data.add(average ? .AverageFrameRate : .FrameRate, Format.toString(average ? "%{f3} fps" : "% fps", rate.framesPerSecond()))
        if rate.denominator() > 1
        {
            data.add(.FrameRateRatio, Format.toString("%/%", rate.numerator(), rate.denominator()))
        }

        if .presentationCadence > 0
        {
            data.add(.Cadence, Format.toString("%{f3} fps", .presentationCadence))
        }

        if frames
        {
            data.add(.Frames, Format.toString("%", frames))
        }

        let bitrate = videoBitrate(.video.sourceSizeBytes(), duration)
        if bitrate.count
        {
            data.add(.Bitrate, bitrate)
        }

        // The picture tracks the container declares, numbered apart from its native identities.
        var pictureNumber = 0_u64
        for index in .video.trackCount()
        {
            let track = unwrap .video.track(index)
            if track.kind != .Picture
            {
                continue
            }

            pictureNumber += 1
            var measures: Array!{String}
            let language = knownLanguage(track.language)
            var name     = String.from(track.title)
            if name.isEmpty()
            {
                name = Format.toString(texts().ui_PictureTrackNumber, pictureNumber)
                measures.add(language)
            }

            measures.add(String.from(track.codecId))
            addTrackFacts(ref measures, track)
            data.addTrack(pictureNumber, name, joinMeasures(measures.toSlice()))
        }

        // One row per track: its name, then what it is in mono. An undetermined language says nothing.
        let silent = .unheardTracks()
        if audio or not silent.isEmpty()
        {
            data.add(.Audio, Format.toString("%", audio + silent.count), group: true)
        }

        for index in audio
        {
            let track = .video.audioTrack(index)
            if not track
            {
                continue
            }

            var measures: Array!{String}
            let language = knownLanguage(track.language())
            var name     = String.from(track.displayName())
            if name.isEmpty()
            {
                name = language.isEmpty() ? trackText(index + 1) : language
            }
            else if not language.isEmpty()
            {
                measures.add(language)
            }

            measures.add(String.from(Sound.encodingText(track.sampleEncoding())))
            measures.add(Format.toString("% Hz", track.sampleRateHz()))
            measures.add(channelsText(cast(u32, track.numChannels())))
            addTrackFacts(ref measures, .video.audioTrackInfo(index))
            data.addTrack(index + 1, name, joinMeasures(measures.toSlice()))
        }

        // A track that cannot be heard says why.
        for index, at in silent
        {
            let track    = unwrap .video.track(index)
            let number   = audio + at + 1
            let language = knownLanguage(track.language)
            var name     = String.from(track.title)
            if name.isEmpty()
            {
                name = language.isEmpty() ? trackText(number) : language
            }

            var measures: Array!{String}
            measures.add(String.from(track.codecId))
            measures.add(String.from(obstacleText(track.obstacle)))
            addTrackFacts(ref measures, track)
            data.addTrack(number, name, joinMeasures(measures.toSlice()))
        }

        // The tracks the film carries come first, then the files attached beside it, numbered on
        // as the track menu lists them; an attached file says where it comes from.
        func addSubtitle(data: *MediaInfoData, number: u64, title, languageTag, format, origin: string, info: maybe *const TrackInfo)
        {
            var measures: Array!{String}
            let language = knownLanguage(languageTag)
            var name     = String.from(title)
            if name.isEmpty()
            {
                name = language.isEmpty() ? trackText(number) : language
            }
            else if not language.isEmpty()
            {
                measures.add(language)
            }

            measures.add(String.from(format))
            measures.add(String.from(origin))
            addTrackFacts(ref measures, info)
            data.addTrack(number, name, joinMeasures(measures.toSlice()))
        }

        let sidecars = .subtitleOverlay.sidecars.count
        if subtitles or sidecars
        {
            data.add(.Subtitles, Format.toString("%", subtitles + sidecars), group: true)
        }

        for index in subtitles
        {
            if let track = .video.subtitleTrack(index)
            {
                addSubtitle(ref data, index + 1, track.displayName(), track.languageTag(), subtitleFormatText(track.sourceFormat()), "", .video.subtitleTrackInfo(index))
            }
            else if let pictures = .video.pictureSubtitleTrack(index - .video.subtitleTrackCount())
            {
                addSubtitle(ref data, index + 1, pictures.displayName(), pictures.languageTag(), subtitleFormatText(pictures.sourceFormat()), "", .video.pictureSubtitleTrackInfo(index - .video.subtitleTrackCount()))
            }
        }

        for track, index in .subtitleOverlay.sidecars
        {
            addSubtitle(ref data, subtitles + index + 1, track.displayName(), track.languageTag(), subtitleFormatText(track.sourceFormat()), texts().ui_SubtitleSidecar, null)
        }

        .information = #move data
        .services.informationChanged(me)
    }

    // Returns the places, in the list of the container, of the sound tracks that cannot be heard.
    mtd unheardTracks()->Array!{u32}
    {
        var result: #returntype
        for index in .video.trackCount()
        {
            let track = unwrap .video.track(index)
            if track.kind == .Sound and not track.isPlayable
            {
                result.add(index)
            }
        }

        return result
    }

    // Rebuilds the footer in the active language and reports it: the facts of the film, then what
    // the reader has changed of its playback. An adjusted rate and a looped passage are part of
    // what the reader is watching, so the footer declares them, as it does under a recording.
    mtd refreshDetails()
    {
        .details = .facts()
        if .playbackRate != 1
        {
            .details = Format.toString("% · %", .details, Viewer.playbackRateText(.playbackRate))
        }

        if .loopStart >= 0 and .loopEnd > .loopStart
        {
            .details = Format.toString("% · %", .details, Format.toString(texts().ui_Loop, .loopStart, .loopEnd))
        }

        .services.showDetails(me, .details)
    }

    // Returns the facts for the shared bottom reading line: the picture, its rate and its length.
    mtd facts()->String
    {
        if not .video.isOpen()
        {
            return {}
        }

        let rate = .video.frameRate().framesPerSecond()
        var result = Format.toString("% × % · %{f2} fps", .video.width(), .video.height(), rate)
        if .playablePrograms().count > 1
        {
            result = Format.toString("% · %", result, programTitle(.video.programNumber()))
        }

        return result
    }

    // Publishes the reader opened by the background worker and starts picture production.
    //
    // This method runs only on the GUI timer, so no window or audio object is ever touched off-thread.
    mtd completeOpen() fail
    {
        if .openFinished
        {
            return
        }

        let state = Atomic.get(ref .openState)
        if state == OpenRunning
        {
            return
        }

        if state == OpenFailed
        {
            // Failure exits the worker. Report it only once the worker has ended, so reporting the
            // error can retire the view without ever turning this poll into a wait.
            if .decode.isPending()
            {
                return
            }
        }

        .openFinished = true
        if .openFailure.kind != .None
        {
            .services.failed(me, ref .openFailure)
            return
        }

        .video  = #move .pendingVideo
        .planar = .video.hasPlanarFrames()
        .isDeep = .planar and .video.streamInfo().color.isHighDynamicRange()
        loadSidecars(.openFileName, ref .subtitleOverlay.sidecars)
        .prepareSlots()

        // A stream whose samples are not square is stored with fewer columns than it is shown
        // with; the view stretches the picture back to the shape it was mastered in.
        .imageView.setDisplaySize(.video.displayWidth(), .video.displayHeight())
        .chapters = #move .pendingChapters
        try .finishMetadata()
        .refreshChapterMarks()

        .refreshTransport()
        discard .showFrame(0)
        .services.loadingChanged(me)
    }

    // Applies what progressive indexing has discovered so far to the information panel, the timeline, the summary, and the sound.
    mtd finishMetadata() fail
    {
        let duration  = .video.durationInSeconds()
        let frameRate = .video.frameRate()
        let rate      = frameRate.framesPerSecond()

        // Progressive indexing corrects a rate the container misstated once it has read the times
        // the pictures carry, and the length of a stream can follow the count it learns. The
        // footer and the sheet both give them.
        if frameRate != .factsRate or duration != .factsDuration
        {
            .factsRate        = frameRate
            .factsDuration    = duration
            .informationReady = false
            .refreshDetails()
        }

        .refreshInformation()
        let step  = rate > 0 ? 1 / rate : 0.01
        let count = .video.frameCount()
        if not .timelineReady
        {
            if duration > 0
            {
                .timeline.setBounds(0, duration, cast(f32, Math.min(step, duration / 100)))
            }

            .timeline.enable(duration > 0 and (not count or count > 1))
            .timelineReady = true
        }

        if not .metadataReady and count
        {
            .metadataReady = true
            if duration > 0
            {
                .timeline.setBounds(0, duration, cast(f32, Math.min(step, duration / 100)))
            }

            .timeline.enable(duration > 0 and count > 1)
        }

        let audioCount = .video.audioTrackCount()
        if not .thumbnail and not .audioReady and audioCount
        {
            .audioReady = true
            .volumeControl.setReady(true)
            if not Sound.acquireEngine()
            {
                fail UnsupportedFormatError{texts().err_AudioEngine}
            }

            .audioEngineAcquired = true
            try .selectAudioTrack(0)
        }
        else if .audioReady
        {
            let sound = .video.audioTrack(.audioTrackIndex)
            if sound and sound != .audio
            {
                try .selectAudioTrack(.audioTrackIndex)
            }
        }

        // A long film replaces its tracks as it plays. The worker that reads a subtitle picture still uses one.
        if not .pictureLoad.started and not .keepsReplacedTracks
        {
            .video.releaseReplacedTracks(.audio)
        }
    }

    internal mtd finishSubtitles()
    {
        if .subtitleReady or not .video.isOpen()
        {
            return
        }

        let subtitleCount = .embeddedSubtitleCount()
        if not subtitleCount and .subtitleOverlay.sidecars.isEmpty()
        {
            return
        }

        .subtitleReady       = true
        .subtitleSource      = .subtitleOverlay.sidecars.isEmpty() ? .Embedded : .Sidecar
        .subtitleTrackIndex  = 0
        .subtitleTextCount   = .video.subtitleTrackCount()
        .subtitleLastSeconds = -1
        .refreshControls()
        .refreshInformation()
    }

    // Enables the track choices and the time once a picture is on screen.
    //
    // Every presented picture comes through here, and enabling a control moves nothing, so the
    // veil is not laid out again: its size and the width of the time arrange it.
    mtd refreshControls()
    {
        if .optionsOpen
        {
            return
        }

        .tracksButton.enable(.hasFrame)
        .bottomVeil.timeButton.enable(.hasFrame)
    }

    mtd describeTimeCommand(entries: *Viewer.LensEntries, ready: bool)
    {
        entries.addPositionCommand("scope.video.goToTime",
                                   Film.texts().cmd_GoToTime,
                                   .GoTo,
                                   func|view = me|(position)
                                   {
                                       if not position.count
                                       {
                                           view.promptGoToTime()
                                           return
                                       }

                                       let target = Viewer.parseTimeAddress(position, view.currentSeconds(), view.video.durationInSeconds())
                                       if target >= 0
                                       {
                                           view.jumpTo(target)
                                       }
                                   },
                                   disabled: not ready,
                                   defaultKey: {modifiers: .Control, key: .G})
    }

    mtd describeFrameCommand(entries: *Viewer.LensEntries)
    {
        entries.addPositionCommand("scope.video.goToFrame",
                                   Film.texts().cmd_GoToFrame,
                                   .GoTo,
                                   func|view = me|(position)
                                   {
                                       if not position.count
                                       {
                                           view.promptGoToFrame()
                                           return
                                       }

                                       let count = view.video.frameCount()
                                       let index = Viewer.numberedPage(position, count)
                                       if index < count
                                       {
                                           view.goToFrame(index)
                                       }
                                   },
                                   disabled: not .canGoToFrame())
    }

    // Gives the lens the transport, the frame steps, the sound and the options of the film.
    internal mtd describeLens(entries: *Viewer.LensEntries)
        where entries.invoke keeps me
        where entries.positionInvoke keeps me
    {
        let texts = appStrings()
        let ready = .playButton.isEnabled()
        .describeTrackCommands(entries)
        .describeSubtitleStyleCommands(entries)

        // `:` and an instant, or a displacement in seconds, go there.
        if entries.prefix == .Line
        {
            let target = ready ? Viewer.parseTimeAddress(entries.query.toString(), .currentSeconds(), .video.durationInSeconds()) : -1
            if target >= 0
            {
                entries.addOptionInvocation("scope.video.goToTime", "position", entries.query, Viewer.timeJumpText(target, entries.query), .GoTo)
            }

            return
        }

        // At rest the lens offers what the film can use without a search query.
        if entries.query.isEmpty() and
           not entries.collectingShortcuts and
           not entries.collectingCommands
        {
            let strings = Film.texts()
            if ready
            {
                entries.add(.playing ? texts.cmd_Pause : texts.cmd_Play, .playing ? .Pause : .Play, func|view = me|() { view.requestPlaybackToggle() }, defaultKey: {modifiers: .None, key: .Space}, bindId: "scope.video.playPause")
            }

            entries.add(strings.cmd_Subtitles, .Wrap, func|view = me|() { view.showChoices(view.tracksButton, func|view|(page) { view.describeSubtitles(page) }) }, bindId: "scope.video.subtitles")

            .describeTimeCommand(entries, ready)
            .describeFrameCommand(entries)
            if .audio and .video.audioTrackCount() > 1
            {
                entries.add(strings.cmd_AudioTrack, .AudioTracks, func|view = me|() { view.showChoices(view.tracksButton, func|view|(page) { view.describeAudioTracks(page) }) }, bindId: "scope.video.audioTrack")
            }

            if .tracksButton.isEnabled()
            {
                entries.add(strings.cmd_Tracks, .AudioTracks, func|view = me|() { view.showTracks() }, bindId: "scope.video.tracks")
            }

            entries.add(strings.cmd_Speed, .PlaybackSpeed, func|view = me|() { view.showChoices(view.optionsButton, func|view|(page) { view.describeSpeeds(page) }) }, bindId: "scope.video.speed")
            entries.add(texts.cmd_Options, .Options, func|view = me|() { view.showOptions() }, bindId: "scope.video.options")
            if .playablePrograms().count > 1
            {
                entries.add(strings.cmd_Program, .Rows, func|view = me|() { view.showChoices(view.tracksButton, func|view|(page) { view.describePrograms(page) }) }, bindId: "scope.video.program")
            }

            .describeChapterCommands(entries)
            return
        }

        .describeChapterCommands(entries)

        entries.add(.playing ? texts.cmd_Pause : texts.cmd_Play, .playing ? .Pause : .Play, func|view = me|() { view.requestPlaybackToggle() }, disabled: not ready, defaultKey: {modifiers: .None, key: .Space}, bindId: "scope.video.playPause")
        entries.add(texts.cmd_Stop, .Stop, func|view = me|() { view.requestPlaybackStop() }, disabled: not .hasFrame or (.frameIndex == 0 and not .playing), bindId: "scope.video.stop")
        entries.add(texts.cmd_SeekBackward, .SeekBackward, func|view = me|() { view.seekRelative(-SeekSeconds) }, disabled: not .hasFrame, defaultKey: {modifiers: .None, key: .Left}, bindId: "scope.video.seekBackward")
        entries.add(texts.cmd_SeekForward, .SeekForward, func|view = me|() { view.seekRelative(SeekSeconds) }, disabled: not .hasFrame, defaultKey: {modifiers: .None, key: .Right}, bindId: "scope.video.seekForward")
        entries.add(texts.cmd_PreviousFrame, .ChevronLeft, func|view = me|() { discard view.stepFrame(false) }, disabled: not ready, defaultKey: {modifiers: .Control, key: .Left}, bindId: "scope.video.previousFrame")
        entries.add(texts.cmd_NextFrame, .ChevronRight, func|view = me|() { discard view.stepFrame(true) }, disabled: not ready, defaultKey: {modifiers: .Control, key: .Right}, bindId: "scope.video.nextFrame")
        entries.add(texts.cmd_Mute, .VolumeMute, func|view = me|() { view.setMuted(not view.muted) }, checked: .muted, disabled: not .volumeControl.muteButton.isEnabled(), defaultKey: {modifiers: .None, key: .M}, bindId: "scope.video.mute")
        let strings = Film.texts()
        entries.add(strings.cmd_Subtitles, .Wrap, func|view = me|() { view.showChoices(view.tracksButton, func|view|(page) { view.describeSubtitles(page) }) }, disabled: not ready, bindId: "scope.video.subtitles")
        entries.add(strings.cmd_LoadSubtitles, .OpenFile, func|view = me|() { view.promptSubtitle() }, disabled: not ready or .subtitleLoad.started, bindId: "scope.video.loadSubtitles")

        .describeTimeCommand(entries, ready)
        .describeFrameCommand(entries)
        entries.add(Format.toString(texts.cmd_CopyTime, Viewer.timeText(.currentSeconds())), .Copy, func|view = me|() { Clipboard.setString(Viewer.timeText(view.currentSeconds())) }, disabled: not .hasFrame, bindId: "scope.video.copyTime")
        entries.add(strings.cmd_CopyFrame, .Copy, func|view = me|() { view.copyFrame() }, disabled: not .canCopyFrame(), defaultKey: {modifiers: .Control, key: .C}, bindId: "scope.video.copyFrame")
        entries.add(strings.cmd_SaveFrame, .SaveAs, func|view = me|() { view.promptSaveFrame() }, disabled: not .canSaveFrame(), bindId: "scope.video.saveFrame")
        entries.add(strings.cmd_InspectFrame, .Information, func|view = me|() { view.inspectDisplayedFrame() }, disabled: not .hasFrame, bindId: "scope.video.inspectFrame")
        entries.add(strings.cmd_LoopStart, .RepeatAll, func|view = me|() { view.setLoopStart() }, disabled: not .hasFrame, defaultKey: {modifiers: .None, key: .Oem4}, bindId: "scope.video.loopStart")
        entries.add(strings.cmd_LoopEnd, .RepeatAll, func|view = me|() { view.setLoopEnd() }, disabled: not .hasFrame, defaultKey: {modifiers: .None, key: .Oem6}, bindId: "scope.video.loopEnd")
        entries.add(strings.cmd_EditLoopRange, .RepeatAll, func|view = me|() { view.promptLoopRange() }, disabled: not .canEditLoopRange(), bindId: "scope.video.editLoopRange")
        if .loopStart >= 0
        {
            entries.add(strings.cmd_LoopClear, .RepeatAll, func|view = me|() { view.clearLoop() }, bindId: "scope.video.loopClear")
        }

        entries.add(strings.cmd_UndoSeek, .Undo, func|view = me|() { view.undoSeek() }, disabled: not .seekHistory.canGoBack(), defaultKey: {modifiers: .Alt, key: .Left}, bindId: "scope.video.undoSeek")
        entries.add(strings.cmd_RedoSeek, .Redo, func|view = me|() { view.redoSeek() }, disabled: not .seekHistory.canGoForward(), defaultKey: {modifiers: .Alt, key: .Right}, bindId: FilmCommands.RedoSeek)
        entries.add(strings.cmd_PlaybackHelp, .Information, func|view = me|() { view.showPlaybackHelp() }, bindId: "scope.video.playbackHelp")
        entries.add(strings.cmd_AudioTrack, .AudioTracks, func|view = me|() { view.showChoices(view.tracksButton, func|view|(page) { view.describeAudioTracks(page) }) }, disabled: not .audio or .video.audioTrackCount() < 2, bindId: "scope.video.audioTrack")
        entries.add(strings.cmd_Tracks, .AudioTracks, func|view = me|() { view.showTracks() }, disabled: not .tracksButton.isEnabled(), bindId: "scope.video.tracks")
        entries.add(strings.cmd_Program, .Rows, func|view = me|() { view.showChoices(view.tracksButton, func|view|(page) { view.describePrograms(page) }) }, disabled: .playablePrograms().count < 2, bindId: "scope.video.program")
        entries.add(strings.cmd_Speed, .PlaybackSpeed, func|view = me|() { view.showChoices(view.optionsButton, func|view|(page) { view.describeSpeeds(page) }) }, bindId: "scope.video.speed")
        entries.add(texts.cmd_Options, .Options, func|view = me|() { view.showOptions() }, bindId: "scope.video.options")
    }

    // Creates the transport inside the host's command group.
    mtd createVeils()
    {
        .bottomVeil = BottomVeil.create(.commands,
                                        func|view = me|() { view.sendCommandEvent("scope.video.mute") },
                                        func|view = me|(volume) { view.setVolume(volume) },
                                        func|view = me|(step) { view.sendCommand!{VolumeOptions}(FilmCommands.Volume, {step: step > 0 ? 1 : -1}) })
        .bottomVeil.dockStyle = .Center

        .timeline      = .bottomVeil.timeline
        .playButton    = .bottomVeil.playButton
        .optionsButton = .bottomVeil.optionsButton
        .tracksButton  = .bottomVeil.tracksButton
        .volumeControl = .bottomVeil.volumeControl

        let strings = texts()
        .playButton.setToolTip(strings.ui_TipPlay, Input.formatKeyShortcut(.None, .Space))
        .playButton.enable(false)
        .playButton.sigPressed += func|view = me|(_)
        {
            view.sendCommandEvent("scope.video.playPause")
            view.notePlaybackGesture()
        }

        .timeline.sigPointer += func|view = me|(_)
        {
            view.showPreview()
        }

        .bottomVeil.timeButton.setToolTip(strings.ui_TipTime, Input.formatKeyShortcut(.Control, .G))
        .bottomVeil.timeButton.sigPressed += func|view = me|(_) { view.sendCommandEvent("scope.video.goToTime") }

        .tracksButton.toolTip = strings.ui_TipTracks
        .tracksButton.enable(false)
        .tracksButton.sigPressed += func|view = me|(_) { view.sendCommandEvent("scope.video.tracks") }

        .optionsButton.toolTip    = strings.ui_TipOptions
        .optionsButton.sigPressed += func|view = me|(_) { view.sendCommandEvent("scope.video.options") }

        // A drag may cross hundreds of frames. Decode its final position once instead of
        // serially decoding every intermediate value queued by the pointer movement.
        .timeline.toolTip = strings.ui_TipSeek
        .timeline.enable(false)
        .timeline.sigStartChange += func|view = me|(_)
        {
            view.timelineChanging = true
        }

        .timeline.sigEndChange += func|view = me|(timeline)
        {
            view.timelineChanging = false
            view.jumpTo(timeline.value())
            view.notePlaybackGesture()
        }

        // The veils follow movement over the film and its controls.
        .hookOnChildEvent = func|view = me|(_, evt)->bool
        {
            if evt is FocusEvent as focus
            {
                let target = focus.target
                if not target
                {
                    return false
                }

                if target == view.tracksButton or
                   target == view.optionsButton or
                   target == view.bottomVeil.timeButton
                {
                    if focus.kind == .Gained
                    {
                        view.pointerMoved()
                        view.app().toolTip.show(target, target.surfaceRect().center(), target.toolTip, 0_s)
                    }
                    else
                    {
                        view.app().toolTip.hide()
                    }
                }
            }

            if evt is MouseEvent as mouse where mouse.kind == .Move and mouse.delta != {}
            {
                let target   = mouse.target
                let overVeil = target != null and
                               (target == view.bottomVeil or view.bottomVeil.isAncestorOf(target))
                view.notePointer(mouse.surfacePos, overVeil)
            }

            return false
        }

        .commands.hookOnChildEvent = .hookOnChildEvent
    }

    // Sizes the transport inside its host, independently of the video viewport.
    mtd arrangeVeils()
    {
        .commands.applyLayout()
        .bottomVeil.arrange()
    }

    // Only a change of position counts as movement, even if a control receives another event.
    mtd notePointer(position: Math.Point, overVeil: bool)
    {
        .veilsHeld = overVeil
        if .pointerKnown and position.x == .pointerPosition.x and position.y == .pointerPosition.y
        {
            return
        }

        .pointerKnown    = true
        .pointerPosition = position
        .pointerMoved(revealTransport: false)
    }

    // Restarts the playback hint and lets explicit actions reveal their anchor in the host.
    mtd pointerMoved(revealTransport = true)
    {
        .showPointer()
        .veilClock.restart()
        if not .veilsShown
        {
            .veilsShown = true
            .refreshHelp()
        }

        if revealTransport
        {
            .services.chromeChanged(me)
        }
    }

    // Lets the veils leave once the hand has been still for `stillMs` milliseconds, unless the
    // pointer rests on them, a timeline is being dragged, or a page of the options is open.
    internal mtd settleVeils(stillMs: u64)
    {
        if not .veilsShown or .veilsHeld or .optionsOpen or .timelineChanging
        {
            return
        }

        let rest = cast(u64, .themeMetrics().motion_ScrollRest * 1_000) * VeilRestFactor
        if stillMs < rest
        {
            return
        }

        .hideVeils()
    }

    // Hides the playback hint and reports that the pointer chrome has settled.
    internal mtd hideVeils()
    {
        if not .veilsShown
        {
            return
        }

        .veilsShown = false
        if .helpLine
        {
            discard .app().animator.leave(.helpLine)
        }

        .services.chromeChanged(me)
    }

    // Hides the pointer with the veils and restores it on movement or when the viewer leaves.
    mtd setPointerHidden(hidden: bool)
    {
        .app().setCursorHidden(hidden)
    }

    mtd showPointer() { .setPointerHidden(false) }

    // Opens one page of choices above the button that owns them.
    mtd showChoices(anchor: *IconButton, build: OptionSheet.Builder)
    {
        .pointerMoved()
        let sheet = OptionSheet.View.create(anchor, build, owner: me)
        .optionsOpen = true
        .showPreview()
        sheet.doModal(anchor, autoDestroy: true)
        .optionsOpen = false
        .refreshControls()
        .veilClock.restart()
    }

    // Builds the video panel: commands, media information, transport bar, picture view and subtitle
    // overlay, then starts the decode thread and the playback timer. Fails when the decode thread
    // cannot start.
    func create(host: Viewer.Host)->*Panel fail
    {
        let services = host.services()

        with let result = Wnd.create!{Panel}(host.contentParent(), "scope.video")
        {
            .backgroundStyle = .View
            .focusPolicy     = .Tab
            .services        = services
            .thumbnail       = host.isThumbnail()
            .autoPlayPending = not .thumbnail
        }

        result.imageView = ImageView.create(result)
        result.imageView.dockStyle = .Center
        result.style.setStyleSheetColors(BackdropColors)
        result.imageView.style.setStyleSheetColors(BackdropColors)
        result.subtitleOverlay      = SubtitleOverlay.create(result)
        result.subtitleOverlay.film = result.imageView
        result.commands             = host.createCommandGroup(720)
        result.commands.resize(720, BottomHeight)
        result.createVeils()

        result.refreshTransport()
        result.openFileName = host.fileName()
        result.requestedProgram = chosenProgram(result.openFileName)

        // The sound device comes online while the file opens, so the first picture does not
        // wait for it; see [[Sound.warmEngine]].
        if not host.isThumbnail()
        {
            Sound.warmEngine()
        }

        result.decodeWake.init()
        if Swag.jit()
        {
            // Compile-time executors run a submission on this thread. The persistent
            // producer below waits for wakeups, so open here and decode on GUI ticks.
            discard openViewerReader(result)
        }
        else
        {
            result.decodeExecutor.start()
            result.decode.submit(func|view = result|() { runViewerDecode(view) }, result.taskNotifier(ref result.decode), executor: ref result.decodeExecutor)
        }

        result.timer = result.addTimer(10_ms)
        result.applyLayout()
        result.arrangeVeils()
        result.refreshControls()
        return result
    }
}

// Opens the chosen program, and the default one when the file no longer gives its pictures.
private func openChosenProgram(fileName: string, program: u32)->Reader fail
{
    if program
    {
        var chosen = catch Reader.open(fileName, program: program) orelse {}
        if chosen.width() and chosen.height()
        {
            return #move chosen
        }

        chosen.close()
    }

    return try Reader.open(fileName)
}

// Opens the container and keeps its run-ahead queue full on the same persistent thread, until the
// view cancels it.
//
// Keeping both phases on one runtime context avoids moving codec allocations between thread caches.
private func openViewerReader(view: *Panel)->bool
{
    var video = catch openChosenProgram(view.openFileName, view.requestedProgram) as e
    {
        view.openFailure = Viewer.FailureDiagnostic.fromError(e)
        Atomic.exchange(ref view.openState, OpenFailed)
        return false
    }

    if Swag.isCancelled()
    {
        video.close()
        return false
    }

    if not video.width() or not video.height()
    {
        let codec  = video.streamInfo().unavailablePictureCodec
        let reason = codec.isEmpty() ? "The file holds no playable picture track." :
                     Errors.mkString(Format.toString("The reader cannot decode picture codec '%'.", codec))
        view.openFailure = Viewer.FailureDiagnostic.fromError(UnsupportedFormatError{reason})
        Atomic.exchange(ref view.openState, OpenFailed)
        return false
    }

    view.fileVersion         = catch video.sourceVersion() orelse {}
    view.presentationCadence = distinctPresentationCadence(ref video)
    view.pendingChapters     = readChapterMarks(ref video)

    view.pendingVideo = #move video
    Atomic.exchange(ref view.openState, OpenSucceeded)
    return true
}

private func runViewerDecode(view: *Panel)
{
    if not openViewerReader(view)
    {
        return
    }

    while not Swag.isCancelled()
    {
        view.decodeWake.wait()
        while not Swag.isCancelled() and view.produceOne() {}
    }

    // `Reader.close` joins codec-owned frame and indexing threads. It can take as long as a key
    // picture, so it belongs to this worker rather than the GUI retirement poll.
    view.slots.clear()
    view.ready.clear()
    view.freeSlots.clear()
    if view.openFinished
    {
        view.video.close()
    }
    else
    {
        view.pendingVideo.close()
    }
}

// Creates the integrated video playback view and connects it to the host.
func createViewer(host: Viewer.Host)
{
    registerMediaInfoStrings(ref host.application().resources)
    catch
    {
        let view = try Panel.create(host)
        host.attachView(view)
        host.setDetails(view.facts())
        host.setInformation(func|view|(sheet) { view.describeInformation(sheet) })
        host.setLensSource(func|view|(entries) { view.describeLens(entries) })

        with var lifecycle: Viewer.LifecycleApi
        {
            .retire              = func|view|()->bool => view.retire()
            .isLoading           = func|view|()->bool => view.isLoading()
            .needsLoadingOverlay = func|view|()->bool => view.needsLoadingOverlay()
            .readLoadingProgress = func|view|()->Viewer.LoadingProgress => view.readLoadingProgress()
        }

        host.setLifecycle(lifecycle)
    } as e
    {
        host.reject(Viewer.failureText(e))
    }
}
