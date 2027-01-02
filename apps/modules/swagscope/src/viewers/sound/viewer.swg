#global internal
#global namespace Viewers.Sound

using Core, Pixel, Gui, Audio, Video, Core.Errors, Threading

// Describes the waveform player to the host.
//
// It offers itself for every extension the audio module can decode, so a codec added there reaches
// the player without a list to update here.
func viewerPlugin()->Viewer.Plugin
{
    with var result: #returntype
    {
        .key          = "sound"
        .staticName   = "Sound"
        .resolveName  = func()->string => texts().ui_Name
        .attach       = ref registerTexts
        .iconAtlas    = viewerIcons()
        .iconIndex    = cast(s32, ViewerIcons.Sound)
        .create       = ref createViewer
        .realtime     = true
        .probe        = func(content: Viewer.ProbeContent)->bool => SoundFile.tryDetectFormat(content.head)
        .thumbnail    = ref loadThumbnail
        .smokeFixture = "wav/pacman-beginning.wav"
    }

    let extensions = SoundFile.decodableExtensions()
    result.addSelectors(extensions.toSlice())
    return result
}

func hasEbmlHeader(head: [..] const u8)->bool => head.count >= 4 and Slice.equals(head[until 4], [0x1A_u8, 0x45, 0xDF, 0xA3])

// Tells an ISO movie from a sound file that borrowed its extension, by the type of its first box.
private func isIsoMovie(fileName: string, head: [..] const u8)->bool
{
    if head.count < 8 or not isIsoMovieName(fileName)
    {
        return false
    }

    let box = cast(string, head[4 until 8])
    return box == "ftyp" or
           box == "moov" or
           box == "mdat" or
           box == "wide" or
           box == "free" or
           box == "skip"
}

// Whether the extension is one that films in an ISO container have.
private func isIsoMovieName(fileName: string)->bool
{
    for extension in [".mp4", ".m4v", ".mov", ".3gp", ".f4v"] where Path.hasExtension(fileName, extension)
    {
        return true
    }

    return false
}

// Whether `head` starts a film container that the sound decoders do not claim by its name.
private func isMovieContainer(fileName: string, head: [..] const u8)->bool
{
    return not SoundFile.canLoad(fileName) and
           (hasEbmlHeader(head) or isIsoMovie(fileName, head) or Reader.tryDetectFormat(head))
}

// Whether sound is all that the tracks of a movie offer.
private func hasSoundAlone(fileName: string)->bool
{
    var isHeard = false
    let tracks  = catch Reader.readTracks(fileName) orelse {}
    for ref track in tracks where track.isPlayable
    {
        if track.kind == .Picture
        {
            return false
        }

        isHeard = isHeard or track.kind == .Sound
    }

    return isHeard
}

// Checks whether a movie container can be opened as sound. Its track table is read from the file only
// by callers that run the file classification off the UI thread.
func hasMovieSound(fileName: string, head: [..] const u8, readLateTracks: bool)->bool
{
    if not isMovieContainer(fileName, head)
    {
        return false
    }

    if not hasEbmlHeader(head)
    {
        return readLateTracks and hasSoundAlone(fileName)
    }

    let support = Video.Matroska.probeTrackSupport(head)
    if support != .Unknown or not readLateTracks
    {
        return support == .Sound
    }

    return (catch Video.Matroska.readTrackSupport(fileName) orelse .Unknown) == .Sound
}

private struct MovieSound
{
    reader:   Reader     // Owns the map of the file that the sounds read through.
    unavailablePictureCodec: String
    tracks:   Array!{SoundFile}
    chapters: Film.ChapterMarks     // Those of the file, on the clock of its sound.
}

// Opens the recording with the audio module or its container demuxer, which stays in `movie`.
//
// The interactive viewer needs the whole recording, with the alternate tracks so the reader can choose what to
// hear. `beginsOnly` leaves them out, and the end of a long file.
private func openSound(fileName: string, movie: *MovieSound, beginsOnly = false)->SoundFile fail
{
    var head: [Viewer.ProbeHeadSize] u8
    var source = try File.openReadLive(fileName)
    let count  = try source.read(head)
    if not isMovieContainer(fileName, head[until count])
    {
        let sound = try SoundFile.load(fileName, preloadData: false)
        if not beginsOnly
        {
            movie.chapters = readSoundChapters(fileName)
        }

        return sound
    }

    movie.reader = try Reader.open(fileName)

    // A long file opens on its beginning.
    while not beginsOnly and movie.reader.isIndexing() and not Swag.isCancelled()
    {
        Thread.sleep(1_ms)
    }

    let track = movie.reader.audioTrack(0)
    if not track
    {
        fail BadParameterError{"The file holds no audio track."}
    }

    if not beginsOnly
    {
        movie.chapters = soundChapters(ref movie.reader)
        movie.unavailablePictureCodec = movie.reader.streamInfo().unavailablePictureCodec
        let trackCount = movie.reader.audioTrackCount()
        for index in trackCount where trackCount > 1
        {
            movie.tracks.add(deref unwrap movie.reader.audioTrack(index))
        }
    }

    return deref track
}

// Returns embedded artwork for the album presentation.
func coverThumbnail(fileName: string, side: u32)->Image
{
    var tags = SoundTags.read(fileName, withPicture: true)
    return embeddedSleeve(ref tags, cast(s32, side))
}

private func loadThumbnail(fileName: string, side: u32)->Image fail
{
    var colors: ThemeColors
    colors.setLight()
    return try renderThumbnail(fileName, side, ref colors)
}

func renderThumbnail(fileName: string, side: u32, colors: *const ThemeColors)->Image fail
{
    if not side or Swag.isCancelled()
    {
        return {}
    }

    var movie: MovieSound
    var sound  = try openSound(fileName, ref movie, beginsOnly: true)
    let frames = Math.min(sound.sampleFrameCount(), cast(u64, sound.sampleRateHz()) * 10)
    if not frames
    {
        return {}
    }

    var tags   = SoundTags.read(fileName, withPicture: true)
    var sleeve = embeddedSleeve(ref tags)
    if not sleeve.isValid()
    {
        sleeve = localSleeve(fileName)
    }

    return try renderViewerThumbnail(side, colors, func|fileName, ref sound, ref tags, ref sleeve, frames|(root)
    {
        var session: ViewerSession
        var context = ViewerPluginHost{thumbnail: true, session: ref session, documentParent: root, sidePanelParent: root,
                                       actionParent: root, infoParent: root, commandParent: root, sourceFileName: fileName}
        let host: Viewer.Host = ref context
        let panel = Panel.create(host, load: false)
        panel.dockStyle = .Center
        panel.sound     = #move sound
        panel.tags      = #move tags
        if sleeve.isValid()
        {
            panel.cover = root.app().renderer.addImage(sleeve)
        }

        panel.duration          = panel.sound.durationInSeconds()
        panel.waveform.duration = panel.duration
        panel.openFinished      = true
        panel.opened            = true
        panel.waveform.samples.resize(Math.min(frames, WaveformPointCount))
        panel.buildWaveformInBackground(frames)
        panel.syncWaveform()
        root.applyLayout()
        panel.arrangeWave()
    })
}

const TransportHeight = 72.0

private
{
    const SeekSeconds  = 10.0
    const CommandWidth = 720.0

    // Slices the payload is reduced to. It is read back one column of pixels at a time, so it only
    // has to stay ahead of the widest plot a window can give it; past that the columns repeat.
    const WaveformPointCount  = 4096_u64
    const WaveformDetailLimit = 1024_u64
    const StereoSpeakerMask   = 0x0003_u32     // WAVE front-left and front-right positions.

    // The page of a recording, after `scope.sound`: the cover, the name and who made it, then the
    // wave as a row of bars, with a band under it that keeps the bars clear of the transport.
    internal const CoverSize = 180.0      // Side of the cover.
    const CoverTop           = 88.0       // Distance from the strip to the cover.
    const MinCoverTop        = 24.0       // Distance a short window keeps between the strip and the cover.
    const CoverCorner        = 12.0       // Corner of the cover, the one of a floating surface.
    const TitleSize          = 28_u32     // Size of the name of the recording.
    const TitleGap           = 24.0       // Air between the cover and the name.
    const CreditGap          = 6.0        // Air between the name and who made it.
    const CreditSize         = 15_u32     // Size of who made it.
    const WaveWidth          = 1000.0     // Widest the wave stands.
    const WaveBottom         = 84.0       // Distance from the bottom of the page to the bottom of the wave's band.
    const WaveHeight         = 110.0      // Height of the bars at their loudest.
    const BarWidth           = 4.0        // Width of one bar of the wave.
    const BarGap             = 3.5        // Air between two bars.
    const TimesGap           = 14.0       // Air between the bars and the band under them.
    const TimesHeight        = 26.0       // Height of the band under the bars.
    const WaveGap            = 32.0       // Least air between who made it and the wave.
}

private func paintRecord(painter: *Painter, cover: Math.Rectangle, ground, ring, groove, center: Color)
{
    let scale  = cover.width / CoverSize
    let corner = CoverCorner * scale
    painter.fillRoundRect(cover, corner, corner, ground)
    let point  = cover.center()
    let radius = cover.width * 0.32
    painter.drawCircle(point.x, point.y, radius, ring, Math.max(scale * 1.5, 1))
    painter.drawCircle(point.x, point.y, radius * 0.68, groove)
    painter.fillCircle(point.x, point.y, 5 * scale, center)
}

// Loudness of a slice, in the two readings a level meter carries: the transient that clips and the
// body the ear hears. Drawing both is what separates a waveform from a silhouette.
struct WaveformPoint
{
    peak:         f32         // Loudest absolute level of the slice.
    body:         f32         // Mean absolute level of the slice.
    channelPeaks: [2] f32     // Peaks of the two decoded channels when collected.
}

private var g_EngineUsers:      u32
private var g_ViewerOwnsEngine: bool

// Creation of the audio engine started ahead of the first voice, on a runtime worker.
private var g_EngineWarmUp:  Swag.Task
private var g_EngineWarming: bool

// Starts creating the audio engine without waiting for it.
//
// Opening the output device is the better part of a second, and a player that only asks for
// the engine once its first picture is ready to be shown adds that second to the wait for
// the picture. Starting it here lets the device come online while the file is being opened
// and its first picture decoded; [[acquireEngine]] then joins the work instead of doing
// it. Call it from the GUI thread, which is the only one that acquires the engine.
func warmEngine()
{
    if g_EngineWarming or g_EngineUsers or isEngineCreated()
    {
        return
    }

    g_EngineWarming = true
    g_EngineWarmUp.submit(func()
    {
        discard catch createEngine()
    })
}

// Takes a reference on the shared audio engine, creating it on first use, and reports whether the engine is available.
//
// Call [[releaseEngine]] once for every successful acquisition.
func acquireEngine(kind = DriverKind.Default)->bool
{
    if g_EngineUsers
    {
        g_EngineUsers += 1
        return true
    }

    if g_EngineWarming
    {
        g_EngineWarmUp.wait()
        g_EngineWarming = false
        if isEngineCreated()
        {
            g_ViewerOwnsEngine = true
        }
    }

    if not isEngineCreated()
    {
        catch createEngine(kind) { return false }
        g_ViewerOwnsEngine = true
    }

    g_EngineUsers = 1
    return true
}

// Drops a reference taken by [[acquireEngine]], destroying the engine with the last one when a viewer created it.
func releaseEngine()
{
    if not g_EngineUsers
    {
        return
    }

    g_EngineUsers -= 1
    if g_EngineUsers or not g_ViewerOwnsEngine
    {
        return
    }

    destroyEngine()
    g_ViewerOwnsEngine = false
}

// Formats the length of a sound for the host summary: milliseconds below one second, seconds with two decimals from there on.
func durationText(seconds: f32)->String
{
    if seconds < 1
    {
        return Format.toString("% ms", cast(u32, Math.max(Math.round(seconds * 1000), 1)))
    }

    return Format.toString("%{f2} s", seconds)
}

// Returns the established technical name of an audio payload encoding, the way the information
// sheets of a recording and of the sound tracks of a film write it.
func encodingText(encoding: SoundFileEncoding)->string
{
    switch encoding
    {
    case .Pcm8, .Pcm8Signed:     return "PCM 8-bit"
    case .Pcm16:                 return "PCM 16-bit"
    case .Pcm24:                 return "PCM 24-bit"
    case .Pcm16Be:               return "PCM 16-bit BE"
    case .Pcm24Be:               return "PCM 24-bit BE"
    case .Pcm32:                 return "PCM 32-bit"
    case .Pcm32Be:               return "PCM 32-bit BE"
    case .PcmDvd:                return "DVD PCM"
    case .PcmAes3:               return "AES3 PCM"
    case .PcmPlanar:             return "PCM"
    case .Float32, .Float32Be:   return "PCM float32"
    case .Float64, .Float64Be:   return "PCM float64"
    case .ALaw:                  return "G.711 A-law"
    case .MuLaw:                 return "G.711 mu-law"
    case .AacLc, .AacLatm:       return "AAC-LC"
    case .Ac3:                   return "AC-3"
    case .Eac3:                  return "E-AC-3"
    case .Dts:                   return "DTS"
    case .Flac:                  return "FLAC"
    case .Mp3:                   return "MP3"
    case .Mp2:                   return "MP2"
    case .Vorbis:                return "Vorbis"
    case .Opus:                  return "Opus"
    case .AdpcmMs:               return "ADPCM"
    case .AdpcmIma, .AdpcmImaQt: return "IMA ADPCM"
    case .Alac:                  return "ALAC"
    default:                     return "Audio"
    }
}

struct WaveformAction {}

impl WaveformAction
{
    const ToggleChannels = "scope.sound.waveformChannels"
    const InspectRange   = "scope.sound.waveformRange"
    const FullWaveform   = "scope.sound.waveformFull"
}

// The portion of the recording mapped to the width of the waveform, in source seconds.
struct WaveformAxis
{
    start: f32
    span:  f32
}

impl WaveformAxis
{
    mtd fraction(seconds: f64)->f32 => .span > 0 ? cast(f32, (seconds - cast(f64, .start)) / cast(f64, .span)) : 0
    mtd seconds(fraction: f32)->f32 => .start + fraction * .span
}

struct WaveformFrameRange
{
    first: u64
    count: u64
}

impl WaveformFrameRange
{
    mtd const matches(other: WaveformFrameRange)->bool => .first == other.first and .count == other.count
}

struct WaveformDetail
{
    frames:     WaveformFrameRange
    sampleRate: u32
    channels:   u32
    samples:    Array!{f32}     // Signed, interleaved amplitudes relative to full scale.
}

impl WaveformDetail
{
    func canRead(encoding: SoundFileEncoding)->bool
    {
        return encoding == .Pcm16 or encoding == .Pcm16Be or encoding == .Pcm24 or encoding == .Pcm24Be
    }

    // Reads a bounded fixed-width window at the source precision. Division by a power of two
    // keeps every signed 16- or 24-bit integer amplitude exact in single precision.
    func read(sound: *const SoundFile, frames: WaveformFrameRange)->WaveformDetail fail
    {
        var result = WaveformDetail{frames: frames, sampleRate: sound.sampleRateHz(), channels: sound.numChannels()}
        let count  = frames.count * result.channels
        result.samples.resize(count)
        switch sound.sampleEncoding()
        {
        case .Pcm16, .Pcm16Be:
            var samples: Array!{s16}
            samples.resize(count)
            try sound.decodePcm16(frames.first, samples.toSlice())
            for sample, index in samples
            {
                result.samples[index] = cast(f32, sample) / 32768
            }

        case .Pcm24, .Pcm24Be:
            const SampleBytes = 3_u64
            let payload = try sound.readPayload(frames.first * result.channels * SampleBytes, count * SampleBytes)
            if payload.count != count * SampleBytes
            {
                fail Core.Errors.InvalidFormatError{"truncated PCM24 waveform samples"}
            }

            let bigEndian = sound.sampleEncoding() == .Pcm24Be
            for index in count
            {
                let at     = index * SampleBytes
                let high   = payload[bigEndian ? at : at + 2]
                let low    = payload[bigEndian ? at + 2 : at]
                let packed = Math.make32(0, high, payload[at + 1], low)
                let sample = cast #wrap(s32, packed << 8) >> 8
                result.samples[index] = cast(f32, sample) / 8388608
            }

        default:
            fail Core.Errors.UnsupportedFormatError{"unsupported waveform sample encoding"}
        }

        return result
    }
}

// Plots peak bars or individual samples, with the played part apart from the rest.
struct WaveformView
{
    using wnd:        Wnd
    panel:            maybe *Panel     // Player the wave seeks, when a click chooses a place.
    samples:          Array!{WaveformPoint}
    canSeparate:      bool
    separateChannels: bool
    namedStereo:      bool     // The decoder reports the front-left and front-right speaker mask.
    readyCount:       u64      // Points the builder has published so far.
    duration:         f32
    sceneStart:       f32
    sceneSpan:        f32
    inspection:       WaveformAxis       // A local time window, suspended while a scene supplies its own axis.
    detail:           WaveformDetail     // The bounded, decoded portion inside the current inspection.
    sourcePosition:   f32
    seekPosition:     f32
    seekPresence:     f32
    loopStart:        f64 = -1              // Source seconds, negative without a loop start.
    loopEnd:          f64 = -1              // Source seconds, negative while only the start is set.
    marks:            Array!{WaveMark}      // Markers of the recording, by time.
    loops:            Array!{WaveLoop}      // Loops of the file, whether or not one plays.
    labels:           Array!{WaveLabel}     // Labels that the last paint had room for.
    loopsArea:        Math.Rectangle        // Row on which the last paint drew the loops.
}

impl WaveformView
{
    // Mark the point chosen by the reader. Playback continues on its own clock.
    mtd indicateSeek(seconds: f32)
    {
        if not .isVisible() or .app().isReducedMotion()
        {
            return
        }

        .seekPosition = seconds
        var options: AnimationOptions
        options.duration = Time.Duration.fromSeconds(.themeMetrics().motion_PanelSeconds)
        options.easing   = .EaseIn
        let channel = AnimationChannel.from("Scope.Sound.Seek")
        discard .app().animator.animateF32(me, channel, 1, 0, func(wave, value) { wave.seekPresence = value }, options,
            func|wave = me|(_) { wave.seekPresence = 0 })
    }

    // Returns how many bars the wave stands as across its width.
    mtd barCount()->u64 => cast(u64, Math.max(Math.floor((.clientRect().width + BarGap) / (BarWidth + BarGap)), 1))

    // Returns how many bars stand in Arc at the given portion of the displayed range.
    mtd playedBars(progress: f32)->f32 => Math.ceil(Math.clamp(progress, 0, 1) * cast(f32, .barCount()))

    mtd channelCommand()->string => .separateChannels ? texts().cmd_CombineWaveform : texts().cmd_SeparateWaveforms

    mtd toggleChannels()
    {
        if .canSeparate
        {
            .separateChannels = not .separateChannels
            .invalidate()
        }
    }

    mtd canInspectRange()->bool => .duration > 0 and .sceneSpan <= 0
    mtd showsInspection()->bool => .canInspectRange() and .inspection.span > 0

    mtd axis()->WaveformAxis
    {
        if .sceneSpan > 0
        {
            return {.sceneStart, .sceneSpan}
        }

        return .showsInspection() ? .inspection : WaveformAxis{0, .duration}
    }

    mtd setInspection(start, end: f32)->bool
    {
        if not .canInspectRange() or start < 0 or end <= start or end > .duration
        {
            return false
        }

        .inspection = {start, end - start}
        .panel?.syncWaveformDetail()
        .invalidate()
        return true
    }

    mtd clearInspection()
    {
        .inspection = {}
        .panel?.syncWaveformDetail()
        .invalidate()
    }

    private mtd showWaveformMenu(at: Math.Point)
    {
        let menu     = MenuCtrl.createPopup(me, owner: me)
        let iconSize = .themeMetrics().menuPopup_IconSize
        if .canSeparate
        {
            menu.addItem(.channelCommand(), WaveformAction.ToggleChannels, .theme().icon(.AudioTracks, iconSize))
        }

        if .canInspectRange()
        {
            menu.addItem(texts().cmd_InspectWaveformRange, WaveformAction.InspectRange, .theme().icon(.ZoomIn, iconSize))
            if .showsInspection()
            {
                menu.addItem(texts().cmd_ShowFullWaveform, WaveformAction.FullWaveform, .theme().icon(.ZoomOut, iconSize))
            }
        }

        if not .marks.isEmpty()
        {
            menu.addItem(texts().cmd_PreviousLandmark, SoundCommands.PreviousLandmark, .theme().icon(.ChevronLeft, iconSize))
            menu.addItem(texts().cmd_NextLandmark, SoundCommands.NextLandmark, .theme().icon(.ChevronRight, iconSize))
        }

        if not .loops.isEmpty()
        {
            let label = .loopEnd > .loopStart ? texts().cmd_LoopClear : texts().cmd_PlayLoop
            menu.addItem(label, SoundCommands.PlayLoop, .theme().icon(.RepeatAll, iconSize))
        }

        discard menu.doModal(at, autoDestroy: true)
    }

    private mtd channelLabel(channel: u32)->String
    {
        if .namedStereo
        {
            return String.from(channel == 0 ? texts().ui_LeftChannel : texts().ui_RightChannel)
        }

        return Format.toString(texts().ui_NumberedChannel, channel + 1)
    }

    mtd setSceneAxis(start, span: f32)
    {
        if .sceneStart == start and .sceneSpan == span
        {
            return
        }

        .sceneStart = start
        .sceneSpan  = span
        .invalidate()
    }

    // Stores source time so a different viewport can map the current playhead without seeking.
    mtd setSourcePosition(seconds: f32)
    {
        let axis    = .axis()
        let repaint = .playedBars(axis.fraction(seconds)) != .playedBars(axis.fraction(.sourcePosition))
        .sourcePosition = seconds
        if repaint
        {
            .invalidate()
        }
    }
}

// Levels of a whole recording, measured on the 16-bit samples its waveform is built from.
struct SoundLevels
{
    peak:      u32             // Largest sample magnitude, 32,768 at full scale.
    squares:   f64             // Sum of the squared samples.
    samples:   u64             // Samples measured, every channel counted.
    fullScale: u64             // Samples at the top or bottom of the scale, where a louder signal clips.
    ceiling:   s16 = 32767     // Highest value the source can store, once widened to 16 bits.
}

impl SoundLevels
{
    // Folds one sample into the levels.
    #[Swag.Inline]
    mtd add(sample: s16)
    {
        let value     = cast(s32, sample)
        let magnitude = cast(u32, value < 0 ? -value : value)
        .peak    = Math.max(.peak, magnitude)
        .squares += cast(f64, value) * cast(f64, value)
        .samples += 1
        if sample == -32768 or sample >= .ceiling
        {
            .fullScale += 1
        }
    }

    // Returns the sample peak in decibels below full scale.
    mtd const peakDecibels()->f64 => decibels(cast(f64, .peak) / 32768)

    // Returns the root mean square level in decibels below full scale.
    mtd const rmsDecibels()->f64 => .samples ? decibels(Math.sqrt(.squares / cast(f64, .samples)) / 32768) : decibels(0)
}

// Converts an amplitude relative to full scale into the `dBFS` reading the sheet writes, with
// one decimal; silence has no finite level.
func decibelsText(value: f64)->String
{
    if value == Swag.F64.NegInf
    {
        return String.from("−∞ dBFS")
    }

    return Format.toString("%{f1} dBFS", value > -0.05 ? 0_f64 : value)
}

// Converts an amplitude relative to full scale into decibels; zero is minus infinity.
func decibels(amplitude: f64)->f64 => amplitude > 0 ? 20 * Math.log10(amplitude) : Swag.F64.NegInf

// Reduces successive interleaved PCM16 chunks without retaining their borrowed storage.
struct WaveformReducer
{
    points:             *Array!{WaveformPoint}
    frameCount:         u64
    pointCount:         u64
    channels:           u32
    frameOffset:        u64
    currentPoint:       u64
    peak:               f32
    sum:                f64
    sampleCount:        u64
    readyCount:         u64
    levels:             SoundLevels
    nextBoundary:       u64     // First frame past the current point; the target is only worked out again there.
    gatherChannelPeaks: bool
    channelPeaks:       [2] f32
}

impl WaveformReducer
{
    // Folds interleaved `samples` into the waveform points, keeping for each point the peak and
    // mean level of its frames mixed to mono. A point is ready once the frames move past it.
    mtd consume(samples: [..] const s16)
    {
        let frames         = samples.count / .channels
        let gatherChannels = .gatherChannelPeaks and .channels == 2
        for frame in frames
        {
            // Frame `f` belongs to point `f * pointCount / frameCount`, which only changes at the
            // boundary where that quotient grows, so it is worked out once per point, not per frame.
            if .frameOffset >= .nextBoundary
            {
                let target = Math.min(.frameOffset * .pointCount / .frameCount, .pointCount - 1)
                if target != .currentPoint
                {
                    .storePoint()
                    .currentPoint = target
                    .peak         = 0
                    .sum          = 0
                    .sampleCount  = 0
                    .channelPeaks = [0_f32, 0_f32]
                }

                // The last point takes every frame left, however many the decoder hands over.
                .nextBoundary = target + 1 < .pointCount ? ((target + 1) * .frameCount + .pointCount - 1) / .pointCount : Swag.U64.Max
            }

            var mixed = 0_f32
            for channel in .channels
            {
                let sample = samples[frame * .channels + channel]
                .levels.add(sample)
                let normalized = cast(f32, sample) / 32768
                mixed += normalized
                if gatherChannels
                {
                    .channelPeaks[channel] = Math.max(.channelPeaks[channel], Math.abs(normalized))
                }
            }

            let level = Math.abs(mixed / .channels)
            .peak        = Math.max(.peak, level)
            .sum         += level
            .sampleCount += 1
            .frameOffset += 1
        }
    }

    // Stores the point the last frames were folded into, which no later frame moved past.
    mtd finish()
    {
        if not .sampleCount or .currentPoint >= .pointCount
        {
            return
        }

        .storePoint()
    }

    private mtd storePoint()
    {
        let body = .sampleCount ? cast(f32, (.sum / cast(f64, .sampleCount))) : 0
        (deref .points)[.currentPoint] = WaveformPoint{.peak, body, .channelPeaks}
        .readyCount = .currentPoint + 1
    }
}

private func paintWaveBar(painter: *Painter, lane: Math.Rectangle, x, peak: f32, ink: Color)
{
    // Quiet slices still stand as dots, so a lane reads as one continuous waveform.
    let height = Math.min(lane.height, Math.max(peak * lane.height, BarWidth))
    painter.fillRoundRect(Math.Rectangle{x, lane.vertCenter() - height * 0.5, BarWidth, height}, BarWidth * 0.5, BarWidth * 0.5, ink)
}

private impl WaveformView
{
    // A stem runs from zero to its signed sample without interpolating another value.
    mtd paintDetailLane(painter: *Painter, lane: Math.Rectangle, axis: WaveformAxis, channel: u32)
    {
        let colors   = .themeColors()
        let center   = lane.center().y
        let gain     = lane.height * 0.5
        let markDots = lane.width >= cast(f32, .detail.frames.count) * 4
        painter.drawLine(lane.x, center, lane.right(), center, colors.line, 1)

        let samples = .detail.samples.toSlice()
        for frame in .detail.frames.count
        {
            let first = frame * .detail.channels
            var value = samples[first + channel]
            if not .separateChannels and .detail.channels == 2
            {
                value = (value + samples[first + 1]) * 0.5
            }

            let time     = cast(f64, .detail.frames.first + frame) / cast(f64, .detail.sampleRate)
            let fraction = Math.clamp(cast(f32, ((time - axis.start) / axis.span)), 0, 1)
            let x        = lane.x + fraction * lane.width
            let y        = center - value * gain
            let ink      = time < .sourcePosition ? colors.arc : colors.softText
            painter.drawLine(x, center, x, y, ink, 1)
            if markDots
            {
                painter.fillCircle(x, y, 1.25, ink)
            }
        }
    }
}

private impl IWnd for WaveformView
{
    // Draws the wave as a row of bars, the played ones in Arc, over the band of a looped passage.
    // The times are the transport's to read.
    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter     = evt.paintContext.painter
        let colors      = .themeColors()
        let room        = .clientRect()
        let axis        = .axis()
        let inspect     = .showsInspection()
        let subset      = .sceneSpan > 0 or inspect
        let font        = .theme().createDefaultFontFs(.themeMetrics().defaultFixedFontSize)
        let ruler       = inspect and room.height >= font.height * 3 ? font.height + 5 : 0
        let thumbnail   = .panel?.thumbnail orelse false
        let rows        = .markRowsHeight(room.height - ruler)
        let barsRoom    = room.height - ruler - rows.loops - rows.labels
        let height      = .separateChannels or thumbnail ? barsRoom : Math.min(barsRoom, WaveHeight)
        let bars        = Math.Rectangle{room.x, room.y, room.width, height}
        let count       = .barCount()
        let stride      = inspect ? room.width / cast(f32, count) : BarWidth + BarGap
        let played      = .playedBars(axis.fraction(.sourcePosition))
        let unplayedInk = thumbnail ? colors.softText : colors.strongLine

        painter.setParams(.Antialiased)

        // A looped passage stands as a faint band behind its bars, its start alone as a line.
        if .loopStart >= 0 and axis.span > 0
        {
            let first = axis.fraction(.loopStart)
            let last  = axis.fraction(.loopEnd)
            let left  = bars.x + Math.clamp(first, 0, 1) * bars.width
            if .loopEnd > .loopStart and last > 0 and first < 1
            {
                var band = colors.arc
                band.a = 48
                let right = bars.x + Math.clamp(last, 0, 1) * bars.width
                painter.fillRect(Math.Rectangle{left, bars.y, right - left, bars.height}, band)
            }
            else if .loopEnd <= .loopStart and first >= 0 and first <= 1
            {
                painter.fillRect(Math.Rectangle{Math.min(left, bars.right() - 1), bars.y, 1, bars.height}, colors.arc)
            }
        }

        var topLane    = bars
        var bottomLane = Math.Rectangle{}
        if .separateChannels
        {
            let laneHeight  = bars.height * 0.5
            let labelHeight = laneHeight >= font.height + BarWidth ? font.height : 0
            topLane    = {bars.x, bars.y + labelHeight, bars.width, laneHeight - labelHeight}
            bottomLane = {bars.x, bars.y + laneHeight + labelHeight, bars.width, laneHeight - labelHeight}
            if labelHeight > 0
            {
                painter.drawString(bars.x, bars.y, .channelLabel(0), font, colors.softText)
                painter.drawString(bars.x, bars.y + laneHeight, .channelLabel(1), font, colors.softText)
            }
        }

        let showDetail = inspect and not .detail.samples.isEmpty() and cast(f32, .detail.frames.count) <= bars.width
        if showDetail
        {
            .paintDetailLane(painter, topLane, axis, 0)
            if .separateChannels
            {
                .paintDetailLane(painter, bottomLane, axis, 1)
            }
        }
        else if not .samples.isEmpty()
        {
            for bar in count
            {
                var first = bar * .samples.count / count
                var last  = (bar + 1) * .samples.count / count
                if subset and .duration > 0
                {
                    let begin = axis.seconds(cast(f32, bar) / cast(f32, count))
                    let end   = axis.seconds(cast(f32, bar + 1) / cast(f32, count))
                    if end <= 0
                    {
                        continue
                    }

                    if begin >= .duration
                    {
                        break
                    }

                    let endPoint = Math.min(.duration, end) / .duration * cast(f32, .samples.count)
                    first = cast(u64, Math.max(0, begin) / .duration * cast(f32, .samples.count))
                    last  = cast(u64, inspect ? Math.ceil(endPoint) : endPoint)
                }

                last = Math.max(last, first + 1)
                if first >= .readyCount
                {
                    break
                }

                var peaks: [2] f32
                if .separateChannels
                {
                    for index in first until Math.min(last, .readyCount)
                    {
                        let channels = .samples[index].channelPeaks
                        peaks[0] = Math.max(peaks[0], channels[0])
                        peaks[1] = Math.max(peaks[1], channels[1])
                    }
                }
                else
                {
                    for index in first until Math.min(last, .readyCount)
                    {
                        peaks[0] = Math.max(peaks[0], .samples[index].peak)
                    }
                }

                let x     = bars.x + cast(f32, bar) * stride + (inspect ? (stride - BarWidth) * 0.5 : 0)
                let color = cast(f32, bar) < played ? colors.arc : unplayedInk
                paintWaveBar(painter, topLane, x, peaks[0], color)
                if .separateChannels
                {
                    paintWaveBar(painter, bottomLane, x, peaks[1], color)
                }
            }
        }

        if .seekPresence > 0 and axis.span > 0 and bars.width > 0
        {
            let at = axis.fraction(.seekPosition)
            if at >= 0 and at <= 1
            {
                let width = .themeMetrics().wnd_BorderSize
                let x     = bars.x + at * Math.max(0, bars.width - width)
                painter.fillRect({x, bars.y, width, bars.height}, colors.arc.withAlphaF32(.seekPresence))
            }
        }

        .loopsArea = {bars.x, bars.bottom(), bars.width, rows.loops}
        if rows.loops > 0
        {
            .paintLoops(painter, bars)
        }

        .paintMarks(painter, bars, rows.loops, rows.labels)
        if ruler > 0
        {
            let format = showDetail or axis.span < 0.001 ? "%{f6} s" : "%{f3} s"
            let start  = Format.toString(format, axis.start)
            let end    = Format.toString(format, axis.seconds(1))
            let length = Format.toString(format, axis.span)
            let span   = showDetail ? Format.toString(texts().ui_WaveformDetailSpan, length, .detail.frames.count) :
                         Format.toString(texts().ui_WaveformRangeSpan, length)
            let startW = Painter.measureString(start, font).width
            let endW   = Painter.measureString(end, font).width
            let spanW  = Painter.measureString(span, font).width
            let y      = bars.bottom() + rows.loops + rows.labels + 5
            if room.width >= startW + endW + 8
            {
                painter.drawString(room.x, y, start, font, colors.softText)
                painter.drawString(room.right() - endW, y, end, font, colors.softText)
            }

            if room.width >= spanW + 2 * Math.max(startW, endW) + 16
            {
                painter.drawString(room.center().x - spanW * 0.5, y, span, font, colors.softText)
            }
        }
    }

    // A click on the wave plays from the place it chose, or from the marker or the loop under it.
    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        if evt.kind == .Pressed and
           evt.button == .Right and
           .panel != null and
           (.canSeparate or .canInspectRange())
        {
            .showWaveformMenu(evt.surfacePos)
            return
        }

        if evt.kind != .Pressed or evt.button != .Left or .panel == null or .duration <= 0
        {
            evt.accepted = false
            return
        }

        let position = .surfaceToLocal(evt.surfacePos)
        if .chooseMark(position)
        {
            return
        }

        let fraction = Math.clamp(position.x / Math.max(.clientRect().width, 1), 0, 1)
        .panel.jumpTo(.axis().seconds(fraction))
    }
}

// Plays a sound file over its waveform, with the transport in the host's command bar.
// Every output from background opening is returned together and installed on the GUI thread.
struct SoundOpenResult
{
    sound:           SoundFile
    fileVersion:     File.Version
    tags:            SoundTags
    coverImage:      Image
    landmarks:       Array!{Landmark}
    landmarkWarning: bool
    marks:           FileMarks
    movie:           MovieSound
}

#[Swag.ReflectPublic]
struct Panel
{
    using wnd: Wnd

    late
    {
        commands:       *Wnd
        optionsButton:  *IconButton
        playModeButton: *Viewer.PlaybackButton
        playButton:     *IconButton
        stopButton:     *IconButton
        backwardButton: *IconButton
        forwardButton:  *IconButton
        timeline:       *Slider
        timeLabel:      *Label
        volumeControl:  *Viewer.VolumeControl
        waveform:       *WaveformView
    }

    // Opening runs in the background; its end arrives as a task event.
    sound:        SoundFile
    fileVersion:  File.Version
    openFileName: String
    openTask:     Swag.Task!{SoundOpenResult}
    openFinished: bool
    opened:       bool
    movie:        MovieSound
    audioTrack:   u32
    pendingTrack: u64 = Swag.U64.Max

    waveformTask:          Swag.Task
    waveformDetailTask:    Swag.Task!{WaveformDetail}
    waveformDetailRequest: WaveformFrameRange
    waveformLock:          Swag.Mutex
    waveformBuilt:         u64
    levels:                SoundLevels     // Written by the waveform worker; read once it has finished.
    levelsRead:            bool            // Whether the whole recording was measured, set with `levels`.
    levelsShown:           bool            // Whether the sheet has been told the levels are known.

    voice:             maybe *Voice
    timer:             maybe *Timer
    duration:          f32
    elapsed:           f32
    engineReady:       bool
    thumbnail:         bool
    playing:           bool
    compactTransport:  bool
    transportInset:    f32     // Foot of the page the host's held transport covers.
    sceneSilent:       bool
    sceneManaged:      bool
    sceneToggle:       maybe func||()->bool
    sceneStop:         maybe func||()->bool
    silentOrigin:      f32
    silentClock:       Time.Stopwatch
    sceneSeek:         maybe func||(f32)
    sceneTimeLinked:   maybe func||()->bool
    keepPlayingHidden: bool
    muted:             bool
    volume:            f32 = 1
    playbackRate:      f64 = 1      // Source seconds played per second; the pitch follows it.
    loopStart:         f64 = -1     // Second the looped passage starts at, negative without one.
    loopEnd:           f64 = -1     // Second it ends at, negative while only its start is set.

    landmarks:          Array!{Landmark}     // Read-only file markers and sidecar cues, then markers made in this panel.
    marks:              FileMarks            // Loops of the file, and what was left out of its marks.
    landmarkWarning:    bool                 // A sidecar cue was malformed or outside this recording.
    sessionMarkerCount: u32                  // Number used to name temporary markers in this session.
    backHistory:        Array!{f32}          // Bounded session-only seek destinations before the current one.
    forwardHistory:     Array!{f32}          // Bounded session-only seek destinations after the current one.

    // What the transport last showed, so a tick that would not change it pushes nothing.
    clockSecond:   s64 = -1     // Whole second the clock was written at.
    timelinePixel: s32 = -1     // Pixel column the timeline thumb was pushed to.

    retireRequested: bool
    retired:         bool

    tags:       SoundTags     // Written by the open worker; read only once it has finished.
    coverImage: Image         // The sleeve found beside the file, decoded by the open worker.
    cover:      Texture       // That sleeve, uploaded once the open has finished.
    details:    String
    services:   Viewer.HostServices
}

impl Panel
{
    // Reports whether work remains whose result has not reached the waveform or the sheet yet.
    //
    // The worker can publish its last waveform point before it ends, so the waveform may look
    // complete while the levels it measures last are still unknown to the sheet.
    mtd isLoading()->bool
    {
        if not .openFinished
        {
            return true
        }

        let built = .publishedWaveformCount()
        return .waveformTask.isPending() or
               .waveform.readyCount < built or
               (.waveform.samples.count != 0 and not .levelsShown)
    }

    // Reports whether the host should cover the view, which is until the sound has opened.
    mtd needsLoadingOverlay()->bool => not .openFinished or (.thumbnail and .isLoading())

    // Publishes the file opened in the background and initializes playback on the GUI thread.
    mtd completeOpen() fail
    {
        if .openFinished
        {
            return
        }

        .openFinished = true
        var opened = try .openTask.take()
        .sound           = #move opened.sound
        .fileVersion     = opened.fileVersion
        .tags            = #move opened.tags
        .coverImage      = #move opened.coverImage
        .landmarks       = #move opened.landmarks
        .landmarkWarning = opened.landmarkWarning
        .marks           = #move opened.marks
        .movie           = #move opened.movie
        .duration        = .sound.durationInSeconds()
        .validateSidecarLandmarks()
        .marks.landmarks.add(.landmarks.toSlice())
        .landmarks = #move .marks.landmarks
        .refreshMarks()
        if .coverImage.isValid() and not .thumbnail
        {
            .cover      = .app().renderer.addImage(.coverImage)
            .coverImage = {}
        }

        .opened = true
        .waveform.duration = .duration
        .arrangeWave()     // The tags read beside the sound may add a line of credits.
        if .duration > 0
        {
            .timeline.setBounds(0, .duration, Math.min(0.01_f32, .duration / 100))
        }

        .startWaveform()

        .engineReady = not .thumbnail and acquireEngine()
        if .engineReady
        {
            .playButton.enable(true)
        }

        .backwardButton.enable(.engineReady and .duration > 0)
        .forwardButton.enable(.engineReady and .duration > 0)
        .timeline.enable(.engineReady and .duration > 0)
        .volumeControl.setReady(.engineReady)
        .refreshTransport()
        if not .engineReady
        {
            .playButton.toolTip = texts().ui_NoEngine
        }

        .refreshDetails()
        .fitTransport()
        .services.loadingChanged(me)
    }

    // Rebuilds the host summary in the active language and reports it: how the recording is
    // stored. What it is stands on the page.
    mtd refreshDetails()
    {
        .details = Format.toString(texts().ui_Details,
                                   .sound.sampleRateHz(),
                                   channelCountText(.sound.numChannels()),
                                   .sound.sampleStorageBits())
        if not .movie.unavailablePictureCodec.isEmpty()
        {
            .details = Format.toString("% · %", Format.toString(texts().ui_PictureUnavailable, .movie.unavailablePictureCodec), .details)
        }

        // An adjusted rate and a looped passage are part of what the reader hears, so the summary
        // declares them.
        if .playbackRate != 1
        {
            .details = Format.toString("% · %", .details, Viewer.playbackRateText(.playbackRate))
        }

        if .loopEnd > .loopStart and .loopStart >= 0
        {
            .details = Format.toString("% · %", .details, .loopText())
        }

        if not .landmarks.isEmpty()
        {
            let count = .landmarks.count
            .details = Format.toString("% · %", .details, count == 1 ? String.from(texts().ui_OneLandmark) : Format.toString(texts().ui_Landmarks, count))
        }

        if .marks.isDamaged
        {
            .details = Format.toString("% · %", .details, texts().ui_DamagedMarkers)
        }

        if .marks.hasOmitted
        {
            .details = Format.toString("% · %", .details, texts().ui_OmittedMarkers)
        }

        if .landmarkWarning
        {
            .details = Format.toString("% · %", .details, texts().ui_InvalidCues)
        }

        .services.showDetails(me, .details)
        .invalidate()
    }

    // Returns the name the page writes: the title the tags give, or the name of the file.
    mtd title()->String
    {
        if not .tags.title.isEmpty()
        {
            return String.from(.tags.title)
        }

        return String.from(Path.fileNameWithoutExtension(.openFileName) orelse .openFileName)
    }

    // Returns who made the recording and where it belongs, the way the page writes it under the
    // name: the artist, the album and the year the tags give.
    mtd credits()->String
    {
        var result: #returntype
        let artist = .tags.artist.isEmpty() ? .tags.albumArtist.toString() : .tags.artist.toString()
        for name in [artist, .tags.album.toString(), .tags.year.toString()] where name.count
        {
            if not result.isEmpty()
            {
                result += " · "
            }

            result += name
        }

        return result
    }

    // Returns where the page stands: the cover centered under the strip, the top of the name
    // under it, and the top of the wave's band.
    //
    // The wave keeps to the foot of the page and the name never runs into it: a short window
    // gives up the air above the cover first.
    mtd pageLayout()->struct {cover: Math.Rectangle, titleTop: f32, titleSize: u32, showCredits: bool, wave: Math.Rectangle}
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
    {
        var room = .clientRect()
        room.height = Math.max(0, room.height - .transportInset)
        let theme = .theme()
        var result: #returntype
        if .thumbnail
        {
            let inset      = theme.metrics.floating_Inset
            let cover      = .cover.isValid() ? Math.min(CoverSize, room.height / 3) : 0
            let waveHeight = room.height * (cover ? 0.32 : 0.62)
            result.titleSize   = .tags.title.isEmpty() ? 0 : TitleSize
            result.showCredits = not .credits().isEmpty()

            var textHeight: f32
            if result.titleSize
            {
                textHeight = theme.createDefaultFont(TitleSize, .Bold).height + WaveGap
            }

            if result.showCredits
            {
                textHeight += CreditGap + theme.createDefaultFont(CreditSize).height
            }

            let imageHeight = cover ? cover + TitleGap : 0
            let top         = Math.max(inset, (room.height - imageHeight - textHeight - waveHeight) * 0.5)
            if cover
            {
                result.cover = {Math.round((room.width - cover) * 0.5), top, cover, cover}
            }

            result.titleTop = top + imageHeight
            result.wave     = {inset, result.titleTop + textHeight, Math.max(1, room.width - 2 * inset), waveHeight}
            return result
        }

        if .compactTransport
        {
            // Give the waveform the middle of the cell, above the floating transport.
            let inset = theme.metrics.floating_Inset
            let area  = Math.max(0, room.height - .stripInset())
            result.titleSize = area >= 4 * themeActionButtonSize(ref theme.metrics) ? theme.metrics.defaultFontSize + 2 : 0
            let titleHeight = result.titleSize ? theme.createDefaultFont(result.titleSize, .Bold).height + CreditGap : 0
            let waveHeight  = Math.min(WaveHeight, area * 0.25)
            let top         = .stripInset() + Math.max(0, (area * 0.8 - titleHeight - waveHeight) * 0.5)
            result.titleTop = top
            result.wave     = {inset, top + titleHeight, Math.max(1, room.width - 2 * inset), waveHeight}
            return result
        }

        let hasCredits = not .credits().isEmpty()
        var words      = TitleGap + theme.createDefaultFont(TitleSize, .Bold).height
        if hasCredits
        {
            words += CreditGap + theme.createDefaultFont(CreditSize).height
        }

        let wave  = WaveHeight + TimesGap + TimesHeight
        let strip = .stripInset()
        let spare = room.height - strip - CoverSize - words - WaveGap - wave - WaveBottom

        result.titleSize   = TitleSize
        result.showCredits = hasCredits
        var side   = CoverSize
        var top    = strip + Math.clamp(spare, MinCoverTop, CoverTop)
        var gap    = TitleGap
        var inset  = 48_f32
        var height = wave
        var waveY  = Math.max(room.height - WaveBottom - wave, top + side + words + WaveGap)
        if waveY + WaveHeight > room.bottom()
        {
            let available = Math.max(0, room.height - strip)
            gap    = Math.min(.themeMetrics().miniBar_Distance, available * 0.08)
            inset  = .themeMetrics().floating_Inset
            height = Math.min(WaveHeight, available * 0.28)
            waveY  = room.bottom() - gap - height
            let smallTitle = cast(f32, .themeMetrics().defaultFontSize + 2)
            result.titleSize   = cast(u32, Math.clamp(Math.round(available * 0.075), smallTitle, cast(f32, TitleSize)))
            result.showCredits = result.showCredits and available >= CoverSize
            words = theme.createDefaultFont(result.titleSize, .Bold).height
            if result.showCredits
            {
                words += CreditGap + theme.createDefaultFont(CreditSize).height
            }

            side = Math.max(0, Math.min(Math.min(CoverSize, room.width - 2 * inset), waveY - strip - words - 3 * gap))
            top  = strip + (waveY - strip - side - words - gap) * 0.5
        }

        result.cover    = {Math.round((room.width - side) * 0.5), top, side, side}
        result.titleTop = result.cover.bottom() + gap
        let width = Math.min(WaveWidth, Math.max(room.width - 2 * inset, 1))
        result.wave = {Math.round((room.width - width) * 0.5), waveY, width, Math.min(height, Math.max(0, room.bottom() - waveY))}
        return result
    }

    // Places the wave across the lower part of the page.
    mtd arrangeWave()
    {
        .waveform.setPosition(.pageLayout().wave)
    }

    // Keeps the page above the `height` of transport the host holds over its foot.
    mtd layoutAroundTransport(height: f32)
    {
        let inset = height > 0 ? height + .themeMetrics().miniBar_Distance : 0
        if .transportInset == inset
        {
            return
        }

        .transportInset = inset
        .invalidate()
        if .waveform != null
        {
            .arrangeWave()
        }
    }

    mtd retranslate()
    {
        .playButton.toolTip     = .playing ? texts().ui_TipPause : texts().ui_TipPlay
        .stopButton.toolTip     = texts().ui_TipStop
        .backwardButton.toolTip = texts().ui_TipBackward
        .forwardButton.toolTip  = texts().ui_TipForward
        .optionsButton.toolTip  = appStrings().ui_Options
        .timeline.toolTip       = texts().ui_TipSeek
        if not .opened
        {
            return
        }

        if not .engineReady
        {
            .playButton.toolTip = texts().ui_NoEngine
        }

        .refreshDetails()
        .waveform.invalidate()
    }

    // Finishes teardown once no worker can touch the sound or waveform storage.
    mtd finishRetire()
    {
        if .retired
        {
            return
        }

        .openTask.wait()
        .waveformTask.wait()
        .waveformDetailTask.wait()
        .retired = true
    }

    // Requests teardown without waiting on the GUI thread, and reports whether deferred GUI destruction may release this view.
    mtd retire()->bool
        where ends any Application
    {
        if .retired
        {
            return true
        }

        if not .retireRequested
        {
            .retireRequested = true
            .stopTimer(ref .timer)

            if .voice
            {
                catch .voice.stop()
                .voice.destroy()
                .voice = null
            }

            if .engineReady
            {
                releaseEngine()
                .engineReady = false
            }

            .openTask.cancel()
            .waveformTask.cancel()
            .waveformDetailTask.cancel()
        }

        if .openTask.isPending() or .waveformTask.isPending() or .waveformDetailTask.isPending()
        {
            return false
        }

        .finishRetire()
        return true
    }

    // Tears the view down for window destruction, which can wait for the workers.
    mtd retireBlocking()
        where ends any Application
    {
        discard .retire()
        .finishRetire()
    }

    // Publishes the first `count` waveform points to the GUI thread.
    //
    // The worker never changes a published point, so the painter can read that prefix after taking
    // this one synchronized count without copying the whole wave.
    mtd publishWaveform(count: u64)
    {
        Sync.scopedLock(ref .waveformLock)
        .waveformBuilt = count
    }

    // Returns how many waveform points the worker has published.
    mtd publishedWaveformCount()->u64
    {
        Sync.scopedLock(ref .waveformLock)
        return .waveformBuilt
    }

    // Decodes the sound independently from voice streaming and reduces it to the waveform budget.
    //
    // Successive PCM16 chunks are reduced as they arrive; the callback never retains the decoder's
    // borrowed storage.
    mtd buildWaveformInBackground(limit = Swag.U64.Max)
    {
        let frameCount = Math.min(.sound.sampleFrameCount(), limit)
        let pointCount = .waveform.samples.count
        let channels   = .sound.numChannels()
        if not frameCount or not pointCount or not channels
        {
            return
        }

        var reducer = WaveformReducer{ref .waveform.samples, frameCount, pointCount, channels}
        reducer.gatherChannelPeaks = channels == 2

        // A source narrower than 16 bits is widened by shifting, so its top value sits lower.
        let storage = .sound.sampleStorageBits()
        reducer.levels.ceiling = storage < 16 ? cast(s16, 32767 - ((1 << (16 - storage)) - 1)) : 32767
        var decoded = true
        var published: u64
        catch .sound.decodePcm16(0, frameCount, func|reducer = ref reducer, published = ref published, view = me|(samples: [..] const s16)->bool
        {
            reducer.consume(samples)
            if reducer.readyCount > deref published
            {
                view.publishWaveform(reducer.readyCount)
                deref published = reducer.readyCount
            }

            return not Swag.isCancelled()
        })
        {
            decoded = false
        }

        reducer.finish()
        if decoded and not Swag.isCancelled() and reducer.levels.samples
        {
            Sync.scopedLock(ref .waveformLock)
            .levels     = reducer.levels
            .levelsRead = true
        }

        .publishWaveform(reducer.readyCount)
    }

    // Starts the background task that reduces the sound to its waveform. The playback timer shows
    // the points as they are published.
    mtd startWaveform()
        where ends any WaveformView.samples
    {
        let pointCount = Math.min(.sound.sampleFrameCount(), WaveformPointCount)
        if not pointCount
        {
            return
        }

        .waveform.samples.resize(pointCount)
        .waveform.canSeparate = .sound.numChannels() == 2
        .waveform.namedStereo = .sound.speakerChannelMask() == StereoSpeakerMask
        .waveformTask.submit(func|view = me|() { view.buildWaveformInBackground() }, .taskNotifier(ref .waveformTask), .Background)
    }

    mtd syncWaveform()
    {
        // Once the worker has measured the whole recording, the sheet can state its levels.
        if not .levelsShown and .waveform.samples.count and not .waveformTask.isPending()
        {
            .levelsShown = true
            .services.informationChanged(me)
        }

        let ready = .publishedWaveformCount()
        if ready == .waveform.readyCount
        {
            return
        }

        .waveform.readyCount = ready
        .waveform.invalidate()
    }

    // Snaps a supported mono or stereo inspection to decoded sample-frame boundaries.
    private mtd waveformDetailWindow()->WaveformFrameRange
    {
        let channels = .sound.numChannels()
        if not .waveform.showsInspection() or
           not WaveformDetail.canRead(.sound.sampleEncoding()) or
           not channels or
           channels > 2
        {
            return {}
        }

        let axis  = .waveform.inspection
        let rate  = cast(f64, .sound.sampleRateHz())
        let first = cast(u64, Math.round(cast(f64, axis.start) * rate))
        let last  = Math.min(.sound.sampleFrameCount(), cast(u64, Math.round(cast(f64, axis.seconds(1)) * rate)))
        if last <= first or last - first > WaveformDetailLimit
        {
            return {}
        }

        return {first, count: last - first}
    }

    // Keeps one small range in flight. A result for an old range cannot replace the visible one.
    mtd syncWaveformDetail()
    {
        if .retireRequested or .pendingTrack != Swag.U64.Max
        {
            return
        }

        let wanted = .waveformDetailWindow()
        let same   = .waveformDetailRequest.matches(wanted)
        if not .waveform.detail.samples.isEmpty() and not .waveform.detail.frames.matches(wanted)
        {
            .waveform.detail = {}
            .waveform.invalidate()
        }

        if .waveformDetailTask.isDone()
        {
            var detail = catch .waveformDetailTask.take()
            {
                return
            }

            if same
            {
                .waveform.detail = #move detail
                .waveform.invalidate()
            }
        }

        if same or .waveformDetailTask.isPending()
        {
            return
        }

        .waveformDetailRequest = wanted
        if not wanted.count
        {
            return
        }

        .waveformDetailTask.submit(func|view = me, wanted|()->WaveformDetail fail
        {
            let version   = view.fileVersion
            let versioned = version.sameFile(version)
            if versioned and not version.sameVersion(try File.version(view.openFileName))
            {
                return {}
            }

            let detail = try WaveformDetail.read(ref view.sound, wanted)
            if versioned and not version.sameVersion(try File.version(view.openFileName))
            {
                return {}
            }

            return detail
        },
                                   priority: .Background)
    }

    // Shows the state of the transport after a gesture or a change of state, then where playback stands.
    mtd refreshTransport()
    {
        // Changing the icon lays the command bar out again, so it is changed only with the state.
        let icon = .playing ? ThemeIcons.Pause : ThemeIcons.Play
        if .playButton.icon.index != cast(s32, icon)
        {
            .playButton.setIcon(.theme().icon(icon, themeActionIconSize(.themeMetrics())))
            .playButton.toolTip = .playing ? texts().ui_TipPause : texts().ui_TipPlay
        }

        .stopButton.enable(.playing or .playbackPosition() > 0)
        .clockSecond   = -1
        .timelinePixel = -1
        .refreshTime()
    }

    // Shows where playback stands: the clock, the timeline and the played part of the wave.
    //
    // The timer calls this thirty times a second while the sound plays, so each part is touched
    // only when it would visibly change: the clock once a second, the timeline when its thumb
    // reaches another pixel, and the wave when another bar is played.
    mtd refreshTime()
    {
        let second = cast(s64, Math.floor(Math.max(.elapsed, 0)))
        if second != .clockSecond
        {
            .clockSecond = second
            .timeLabel.setText(Viewer.timeRangeText(.elapsed, .duration))
        }

        let width = .timeline.position.width
        let pixel = .duration > 0 and width > 1 ? cast(s32, .elapsed / .duration * width) : -1
        if pixel < 0 or pixel != .timelinePixel
        {
            .timelinePixel = pixel
            .timeline.setValueWithoutGesture(.elapsed)
        }

        .waveform.setSourcePosition(.elapsed)
    }

    mtd ensureVoice()->bool
    {
        if .voice
        {
            return true
        }

        catch
        {
            let track = .movie.tracks.isEmpty() ? ref .sound : ref .movie.tracks[.audioTrack]
            .voice = try .createTrackVoice(track)
            return true
        }

        return false
    }

    private mtd createTrackVoice(track: *const SoundFile)->*Voice fail
    {
        let result = .fileVersion.sameFile(.fileVersion) ? try Voice.createForVersion(track, .fileVersion) : try Voice.create(track)
        catch result.setVolume(.muted or .sceneSilent ? 0 : .volume)
        if .playbackRate != 1
        {
            catch result.setFrequencyRatio(cast(f32, .playbackRate))
        }

        .holdLoop(result)
        return result
    }

    // Let waveform workers release the current sound and its samples before replacing either.
    mtd requestAudioTrack(index: u64)
    {
        if index >= .movie.tracks.count or (index == .audioTrack and .pendingTrack == Swag.U64.Max)
        {
            return
        }

        .pendingTrack = index
        .waveformTask.cancel()
        .waveformDetailTask.cancel()
        discard .completeAudioTrackSelection()
    }

    private mtd completeAudioTrackSelection()->bool
    {
        if .pendingTrack == Swag.U64.Max or .waveformTask.isPending() or .waveformDetailTask.isPending()
        {
            return false
        }

        let index = cast(u32, .pendingTrack)
        .pendingTrack = Swag.U64.Max
        var failure: Swag.Error
        if index != .audioTrack
        {
            catch .applyAudioTrack(index) into failure
        }

        if .waveformDetailTask.isDone()
        {
            discard catch .waveformDetailTask.take()
        }

        .publishWaveform(0)
        .waveform.readyCount   = 0
        .waveform.inspection   = {}
        .waveform.detail       = {}
        .waveformDetailRequest = {}
        .levelsRead            = false
        .levelsShown           = false
        .startWaveform()
        .waveform.invalidate()
        .services.informationChanged(me)
        let surface = .surface
        let error   = failure.value()
        if surface and error != null
        {
            MessageDlg.error(surface, Viewer.failureText(error), options: {title: Film.texts().cmd_AudioTrack})
        }

        return true
    }

    // Keep the old track until the replacement's device setup and seek have succeeded.
    private mtd applyAudioTrack(index: u32) fail
    {
        let track      = ref .movie.tracks[index]
        let duration   = track.durationInSeconds()
        let position   = Math.clamp(.playbackPosition(), 0, duration)
        let shouldPlay = .playing and not .sceneSilent and position < duration
        let oldVoice   = .voice
        var nextVoice: maybe *Voice
        var paused:    bool
        defer #fail
        {
            nextVoice?.destroy()
            if paused
            {
                catch oldVoice!.play()
            }
        }

        if oldVoice or shouldPlay
        {
            nextVoice = try .createTrackVoice(track)
            let frame = cast(u64, Math.round(cast(f64, position) * cast(f64, track.sampleRateHz())))
            try nextVoice.seekSampleFrame(frame)
            if shouldPlay
            {
                if oldVoice
                {
                    try oldVoice.pause()
                    paused = true
                }

                try nextVoice.play()
            }
        }

        oldVoice?.destroy()
        .voice             = nextVoice
        .sound             = deref track
        .audioTrack        = index
        .duration          = duration
        .elapsed           = position
        .silentOrigin      = position
        .playing           = .playing and position < duration
        .waveform.duration = duration
        .silentClock.restart()
        .timeline.setBounds(0, duration, Math.min(0.01_f32, duration / 100))
        if .loopStart >= cast(f64, duration) or .loopEnd > cast(f64, duration)
        {
            .clearLoop()
        }
        else
        {
            .refreshDetails()
        }

        .refreshTransport()
    }

    mtd seekSeconds(seconds: f32, remember = true)
        where ends .backHistory
    {
        let origin = .playbackPosition()
        let target = Math.clamp(seconds, 0, .duration)
        if .sceneSilent
        {
            if remember and Math.abs(target - origin) >= 0.25
            {
                .rememberNavigation(origin)
            }

            .silentOrigin = target
            .elapsed      = target
            .silentClock.restart()
            .refreshTransport()
            return
        }

        let frame = cast(u64, Math.round(target * cast(f32, .sound.sampleRateHz())))
        discard .seekVoiceFrame(frame, origin, target, remember)
    }

    // Applies the decoded frame to the voice and seconds to the existing transport presentation.
    private mtd seekVoiceFrame(frame: u64, origin, target: f32, remember: bool)->bool
    {
        if not .engineReady or not .ensureVoice()
        {
            return false
        }

        catch .voice!.seekSampleFrame(frame)
        {
            return false
        }

        // The voice stops playing once it has handed the device its last buffer, a moment before
        // that buffer is heard, and a seek leaves a stopped voice where it lands. A jump made in
        // that moment, such as the return of a passage looped up to the end, would park the sound
        // while the transport still plays, so the voice is started again.
        if .playing and not .voice!.isPlaying()
        {
            catch .voice!.play()
            {
                .playing = false
            }
        }

        if remember and Math.abs(target - origin) >= 0.25
        {
            .rememberNavigation(origin)
        }

        .elapsed = target
        .refreshTransport()
        return true
    }

    // Retains only recent positions, in this panel's memory. Opening another file starts a new session.
    mtd rememberNavigation(seconds: f32)
        where ends .backHistory
    {
        if not .backHistory.isEmpty() and Math.abs(.backHistory.back() - seconds) < 0.25
        {
            return
        }

        if .backHistory.count >= 128
        {
            .backHistory.removeAtOrdered(0)
        }

        .backHistory.add(seconds)
        .forwardHistory.clear()
    }

    mtd navigateBack()
        where ends .backHistory
        where ends .forwardHistory
    {
        if .backHistory.isEmpty()
        {
            return
        }

        if .forwardHistory.count >= 128
        {
            .forwardHistory.removeAtOrdered(0)
        }

        .forwardHistory.add(.playbackPosition())
        .jumpTo(.backHistory.popBack(), remember: false)
    }

    mtd navigateForward()
        where ends .backHistory
    {
        if .forwardHistory.isEmpty()
        {
            return
        }

        if .backHistory.count >= 128
        {
            .backHistory.removeAtOrdered(0)
        }

        .backHistory.add(.playbackPosition())
        .jumpTo(.forwardHistory.popBack(), remember: false)
    }

    // Drops cue entries that do not belong to the decoded recording's audible timeline.
    mtd validateSidecarLandmarks()
    {
        var accepted: Array!{Landmark}
        var previous = -1_f64
        for ref mark in .landmarks where mark.source == .Sidecar
        {
            if .frameAt(mark.seconds) > .sound.sampleFrameCount() or mark.seconds < previous
            {
                .landmarkWarning = true
                continue
            }

            accepted.add(mark)
            previous = mark.seconds
        }

        .landmarks = #move accepted
    }

    mtd addSessionMarker()
        where ends .landmarks
    {
        let seconds = .secondsAt(Math.min(.playbackFrame(), .sound.sampleFrameCount()))
        for ref mark in .landmarks where mark.source == .Session and Math.abs(mark.seconds - seconds) < 0.25
        {
            return
        }

        .sessionMarkerCount += 1
        .landmarks.add(Landmark{seconds: seconds, label: Format.toString(texts().word_Marker, .sessionMarkerCount), source: .Session})
        .refreshMarks()
    }

    // Validates a direct-time prompt against the captured playback position and recording length.
    // Capturing the origin keeps relative jumps stable while a modal is open over active playback.
    mtd createTimeDialog()->*EditDlg
        where ends any Surface
    {
        let strings = texts()
        return Viewer.createTimeDialog(me, .playbackPosition(), .duration, strings.cmd_GoToTime, strings.ui_TimeHelp, strings.ui_TimeError, strings.ui_Go, func(view, target) { view.jumpTo(cast(f32, target)) })
    }

    // Opens the prompt only for a playable recording; seeking leaves its paused/playing state in force.
    mtd promptGoToTime()
        where ends any Surface
    {
        if not .surface or not .engineReady or .duration <= 0
        {
            return
        }

        discard .createTimeDialog().doModal()
    }

    // A linked or silent scene uses a shared clock in seconds. Only a local voice can seek
    // to an exact decoded sample frame and report its playback position with that precision.
    mtd canGoToSampleFrame()->bool => .opened and
                                      .engineReady and
                                      not .sceneSilent and
                                      not (.sceneTimeLinked and .sceneTimeLinked()) and
                                      .sound.sampleFrameCount() != 0

    mtd goToSampleFrame(frame: u64, remember = true)->bool
        where ends .backHistory
    {
        if not .canGoToSampleFrame() or frame >= .sound.sampleFrameCount()
        {
            return false
        }

        let target = cast(f32, cast(f64, frame) / cast(f64, .sound.sampleRateHz()))
        return .seekVoiceFrame(frame, .playbackPosition(), target, remember)
    }

    private func sampleFrameAddress(text: string)->u64
    {
        let typed = Latin1.trim(text)
        for character in typed where not Latin1.isDigit(character)
        {
            return Swag.U64.Max
        }

        let frame = catch StrConv.toU64(typed) { return Swag.U64.Max }
        return frame
    }

    mtd createSampleFrameDialog()->*EditDlg
        where ends any Surface
    {
        let strings = texts()
        let count   = .sound.sampleFrameCount()
        let current = .voice ? Math.min(.voice.playbackSampleFrame(), count - 1) : 0
        let message = Format.toString(strings.ui_SampleFrameHelp, count - 1, .sound.sampleRateHz())
        let dialog  = EditDlg.createSingleLine(unwrap .surface, {title: strings.cmd_GoToSampleFrame, message: message,
                                                                 text: Format.toString("%", current), confirmButtonText: strings.ui_Go})
        dialog.edit!.setValidator(func|count|(field)->EditBoxCheckResult
        {
            return sampleFrameAddress(field.text()) < count ? .Valid : .InvalidVisible
        })

        dialog.validateResult = func|view = me, dialog|(_, result)->bool
        {
            return result != Dialog.BtnOk or view.goToSampleFrame(sampleFrameAddress(dialog.text()))
        }

        return dialog
    }

    mtd promptGoToSampleFrame()
        where ends any Surface
    {
        if .surface and .canGoToSampleFrame()
        {
            discard .createSampleFrameDialog().doModal()
        }
    }

    // Edits the viewport independently of the transport, keeping the opening playhead as the
    // origin of any relative address entered while the recording is playing.
    mtd createWaveformRangeDialog()->struct {dialog: *FormDlg, start: *EditBox, end: *EditBox}
    {
        let strings = texts()
        let origin  = .playbackPosition()
        let length  = .duration
        let initial = .waveform.showsInspection() ? .waveform.inspection : WaveformAxis{Math.min(origin, Math.max(length - 2, 0)), Math.min(2, length)}
        let last    = Math.floor(cast(f64, initial.seconds(1)) * 1_000_000) / 1_000_000
        let dialog  = FormDlg.create(unwrap .surface, {title: strings.cmd_InspectWaveformRange, confirmButtonText: strings.ui_ShowWaveformRange})
        let start   = dialog.form.addTextField(strings.ui_WaveformRangeStart, Format.toString("%{f6}", initial.start), help: strings.ui_WaveformRangeStartHelp)
        let end     = dialog.form.addTextField(strings.ui_WaveformRangeEnd, Format.toString("%{f6}", last), help: strings.ui_WaveformRangeEndHelp)
        dialog.form.computeLayout()

        start.setValidator(func|origin, length|(field)->EditBoxCheckResult
        {
            return Viewer.parseTimeAddress(field.text(), origin, length) >= 0 ? .Valid : .InvalidVisible
        })
        end.setValidator(func|start, origin, length|(field)->EditBoxCheckResult
        {
            let first = cast(f32, Viewer.parseTimeAddress(start.text(), origin, length))
            let last  = cast(f32, Viewer.parseTimeAddress(field.text(), origin, length))
            return last >= 0 and last > first ? .Valid : .InvalidVisible
        })
        start.sigTextChanged += func|end|(_)
        {
            discard end.revalidate()
        }

        dialog.validateResult = func|wave = .waveform, start, end, origin, length|(_, result)->bool
        {
            if result != Dialog.BtnOk
            {
                return true
            }

            if start.revalidate() != .Valid
            {
                start.setFocus()
                return false
            }

            if end.revalidate() != .Valid
            {
                end.setFocus()
                return false
            }

            let first = cast(f32, Viewer.parseTimeAddress(start.text(), origin, length))
            let last  = cast(f32, Viewer.parseTimeAddress(end.text(), origin, length))
            return wave.setInspection(first, last)
        }

        start.selectAll()
        start.setFocus()
        return {dialog, start, end}
    }

    mtd promptWaveformRange()
    {
        if .surface and .waveform.canInspectRange()
        {
            discard .createWaveformRangeDialog().dialog.doModal()
        }
    }

    // Gives the lens the transport and the sound of the recording.
    mtd describeLens(entries: *Viewer.LensEntries)
        where entries.invoke keeps me
        where entries.positionInvoke keeps me
    {
        entries.addPositionCommand(SoundCommands.GoToLandmark,
                                   Sound.texts().cmd_GoToLandmark,
                                   .GoTo,
                                   func|view = me|(position)
                                   {
                                       let index = catch StrConv.toU64(position)
                                       {
                                           return
                                       }
                                       if index and index <= view.landmarks.count
                                       {
                                           view.seekLandmark(index - 1)
                                       }
                                   },
                                   list: false)

        let texts   = appStrings()
        let strings = Sound.texts()
        let ready   = .playButton.isEnabled()

        entries.addPositionCommand("scope.sound.goToTime",
                                   strings.cmd_GoToTime,
                                   .GoTo,
                                   func|view = me|(position)
                                   {
                                       if not position.count
                                       {
                                           view.promptGoToTime()
                                           return
                                       }

                                       let target = Viewer.parseTimeAddress(position, cast(f64, view.elapsed), cast(f64, view.duration))
                                       if target >= 0
                                       {
                                           view.jumpTo(cast(f32, target))
                                       }
                                   },
                                   disabled: not ready,
                                   defaultKey: {modifiers: .Control, key: .G})

        // `:` and an instant, or a displacement in seconds, go there.
        if entries.prefix == .Line
        {
            let target = ready ? Viewer.parseTimeAddress(entries.query.toString(), cast(f64, .elapsed), cast(f64, .duration)) : -1
            if target >= 0
            {
                entries.addOptionInvocation("scope.sound.goToTime", "position", entries.query, Viewer.timeJumpText(target, entries.query), .GoTo)
                return
            }
        }

        entries.add(.playing ? texts.cmd_Pause : texts.cmd_Play, .playing ? .Pause : .Play, func|view = me|() { view.requestPlaybackToggle() }, disabled: not ready, defaultKey: {modifiers: .None, key: .Space}, bindId: "scope.sound.playPause")
        entries.add(texts.cmd_Stop, .Stop, func|view = me|() { view.requestPlaybackStop() }, disabled: not .stopButton.isEnabled(), bindId: "scope.sound.stop")
        entries.add(texts.cmd_SeekBackward, .SeekBackward, func|view = me|() { view.seekRelative(-SeekSeconds) }, disabled: not .backwardButton.isEnabled(), defaultKey: {modifiers: .None, key: .Left}, bindId: "scope.sound.seekBackward")
        entries.add(texts.cmd_SeekForward, .SeekForward, func|view = me|() { view.seekRelative(SeekSeconds) }, disabled: not .forwardButton.isEnabled(), defaultKey: {modifiers: .None, key: .Right}, bindId: "scope.sound.seekForward")
        entries.add(strings.cmd_GoToBeginning, .GoTo, func|view = me|() { view.goToBeginning() }, disabled: not .canGoToBeginning(), defaultKey: {key: .Home}, bindId: "scope.sound.goToBeginning")

        entries.add(strings.cmd_GoToSampleFrame, .GoTo, func|view = me|() { view.promptGoToSampleFrame() }, disabled: not .canGoToSampleFrame(), bindId: "scope.sound.goToSampleFrame")
        if .movie.tracks.count > 1
        {
            entries.add(Film.texts().cmd_AudioTrack, .AudioTracks, func|view = me|() { view.showAudioTracks() }, bindId: "scope.sound.audioTrack")
        }

        if .waveform.canSeparate
        {
            entries.add(.waveform.channelCommand(), .AudioTracks, func|view = me|() { view.waveform.toggleChannels() }, bindId: "scope.sound.waveformChannels")
        }

        if .waveform.canInspectRange()
        {
            entries.add(strings.cmd_InspectWaveformRange, .ZoomIn, func|view = me|() { view.promptWaveformRange() }, bindId: "scope.sound.waveformRange")
            if .waveform.showsInspection()
            {
                entries.add(strings.cmd_ShowFullWaveform, .ZoomOut, func|view = me|() { view.waveform.clearInspection() }, bindId: "scope.sound.waveformFull")
            }
        }

        entries.add(strings.cmd_NavigationBack, .GoTo, func|view = me|() { view.navigateBack() }, disabled: .backHistory.isEmpty(), bindId: "scope.sound.navigationBack")
        entries.add(strings.cmd_NavigationForward, .GoTo, func|view = me|() { view.navigateForward() }, disabled: .forwardHistory.isEmpty(), bindId: "scope.sound.navigationForward")
        entries.add(strings.cmd_PreviousLandmark, .ChevronLeft, func|view = me|() { view.seekPreviousLandmark() }, disabled: .landmarks.isEmpty(), defaultKey: {modifiers: .None, key: .PageUp}, bindId: SoundCommands.PreviousLandmark)
        entries.add(strings.cmd_NextLandmark, .ChevronRight, func|view = me|() { view.seekNextLandmark() }, disabled: .landmarks.isEmpty(), defaultKey: {modifiers: .None, key: .PageDown}, bindId: SoundCommands.NextLandmark)
        entries.add(strings.cmd_AddMarker, .GoTo, func|view = me|() { view.addSessionMarker() }, disabled: not ready, bindId: "scope.sound.addMarker")
        .describeLandmarks(entries)
        .describeLoops(entries, ready)

        entries.add(texts.cmd_Mute, .VolumeMute, func|view = me|() { view.setMuted(not view.muted) }, checked: .muted, disabled: not .volumeControl.muteButton.isEnabled(), defaultKey: {modifiers: .None, key: .M}, bindId: "scope.sound.mute")
        entries.add(strings.cmd_VolumeUp, .Volume, func|view = me|() { view.stepVolume(1) }, disabled: not .volumeControl.canStep(1), defaultKey: {key: .Up}, bindId: "scope.sound.volumeUp")
        entries.add(strings.cmd_VolumeDown, .Volume, func|view = me|() { view.stepVolume(-1) }, disabled: not .volumeControl.canStep(-1), defaultKey: {key: .Down}, bindId: "scope.sound.volumeDown")

        entries.add(texts.cmd_Options, .Options, func|view = me|() { view.showCompactOptions() }, bindId: "scope.sound.options")
        entries.add(texts.cmd_PlayMode,
                    .RepeatAll,
                    func|view = me|()
                    {
                        view.playModeButton.showOptions(view.optionsButton.isLocallyVisible() ? view.optionsButton : null)
                    },
                    bindId: "scope.sound.playMode")

        // The rate is stepped like a film's, and the row reads the rate in force.
        let faster = entries.add(strings.cmd_Faster, .PlaybackSpeed, func|view = me|() { view.setPlaybackRate(Viewer.playbackRateStep(view.playbackRate, 1)) }, disabled: .playbackRate >= Viewer.PlaybackRates[Viewer.PlaybackRates.count - 1], bindId: "scope.sound.faster")
        if faster
        {
            faster.detail     = Viewer.playbackRateText(.playbackRate)
            faster.monoDetail = true
            faster.shortcut   = Input.formatKeyShortcut(.Shift, .Right)
        }

        let slower = entries.add(strings.cmd_Slower, .PlaybackSpeed, func|view = me|() { view.setPlaybackRate(Viewer.playbackRateStep(view.playbackRate, -1)) }, disabled: .playbackRate <= Viewer.PlaybackRates[0], bindId: "scope.sound.slower")
        if slower
        {
            slower.detail     = Viewer.playbackRateText(.playbackRate)
            slower.monoDetail = true
            slower.shortcut   = Input.formatKeyShortcut(.Shift, .Left)
        }

        entries.add(Format.toString(texts.cmd_CopyTime, Viewer.timeText(cast(f64, .playbackPosition()))), .Copy, func|view = me|() { Clipboard.setString(Viewer.timeText(cast(f64, view.playbackPosition()))) }, disabled: not ready, bindId: "scope.sound.copyTime")

        // A passage is looped between two points the reader marks while listening.
        entries.add(strings.cmd_LoopStart, .RepeatAll, func|view = me|() { view.setLoopStart() }, disabled: not ready, defaultKey: {modifiers: .None, key: .Oem4}, bindId: "scope.sound.loopStart")
        entries.add(strings.cmd_LoopEnd, .RepeatAll, func|view = me|() { view.setLoopEnd() }, disabled: not ready, defaultKey: {modifiers: .None, key: .Oem6}, bindId: "scope.sound.loopEnd")
        if .loopStart >= 0
        {
            entries.add(strings.cmd_LoopClear, .RepeatAll, func|view = me|() { view.clearLoop() }, bindId: SoundCommands.LoopClear)
        }
    }

    // Plays the recording at `rate` source seconds per second, the pitch following it. Positions
    // and times stay in source seconds: the voice reports where it is in the recording. A voice
    // that refuses the ratio keeps its own rate.
    mtd setPlaybackRate(rate: f64)
    {
        if rate == .playbackRate
        {
            return
        }

        if .sceneSilent
        {
            .silentOrigin = .playbackPosition()
            .silentClock.restart()
        }

        .playbackRate = rate
        if .voice
        {
            catch .voice.setFrequencyRatio(cast(f32, rate))
        }

        .refreshDetails()
    }

    // Starts the looped passage where playback stands; an end before it no longer holds. A
    // recording that cannot play has no passage to repeat.
    mtd setLoopStart()
    {
        if not .engineReady
        {
            return
        }

        .loopStart = .secondsAt(.playbackFrame())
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
        if not .engineReady
        {
            return
        }

        let position = .secondsAt(.playbackFrame())
        let start    = .loopStart >= 0 ? .loopStart : 0
        if position <= start
        {
            return
        }

        .loopStart = start
        .loopEnd   = position
        .refreshLoop()
    }

    // Plays the recording through again, without a looped passage.
    mtd clearLoop()
    {
        .loopStart = -1
        .loopEnd   = -1
        .refreshLoop()
    }

    // Gives the voice the looped passage, and shows it on the wave and in the summary.
    mtd refreshLoop()
    {
        if .voice
        {
            .holdLoop(.voice)
        }

        .waveform.loopStart = .loopStart
        .waveform.loopEnd   = .loopEnd
        .waveform.invalidate()
        .refreshDetails()
    }

    // Plays a looped passage again from its start once playback has reached its end; reports
    // whether it did.
    //
    // The voice repeats the passage by itself. This brings back a playback that a seek put past the
    // end, and one that only follows the clock of a scene.
    mtd followLoop()->bool
        where ends .backHistory
    {
        let frames = .loopFrames()
        let ended  = .sceneSilent and .elapsed >= .duration
        if not frames.end or .playbackFrame() < frames.end and not ended
        {
            return false
        }

        if .sceneSilent or not .seekVoiceFrame(frames.start, .elapsed, cast(f32, .loopStart), remember: false)
        {
            .seekSeconds(cast(f32, .loopStart), remember: false)
        }

        return true
    }

    // Returns where playback stands in the recording, in seconds.
    mtd playbackPosition()->f32
    {
        if .sceneSilent
        {
            let seconds = .playing ? cast(f64, .silentClock.elapsedMicroseconds()) / 1_000_000.0 * .playbackRate : 0
            return Math.min(.duration, .silentOrigin + cast(f32, seconds))
        }

        return .voice ? cast(f32, .voice.playbackPositionSeconds()) : .elapsed
    }

    // User navigation follows a linked clock. Internal seeks and loop restarts stay local.
    mtd jumpTo(seconds: f32, remember = true)
        where ends .backHistory
    {
        .seekSeconds(seconds, remember)
        if .waveform != null and .elapsed == Math.clamp(seconds, 0, .duration)
        {
            .waveform.indicateSeek(.elapsed)
        }

        if .sceneSeek
        {
            .sceneSeek(seconds)
        }
    }

    mtd seekRelative(seconds: f32)
        where ends .backHistory => .jumpTo(.playbackPosition() + seconds)

    mtd canGoToBeginning()->bool => .duration > 0 and
                                    (.engineReady or .sceneSilent) and
                                    (.sceneSeek != null or .playbackPosition() > 0)

    mtd goToBeginning()
        where ends .backHistory
    {
        if .canGoToBeginning()
        {
            .jumpTo(0)
        }
    }

    mtd setSceneSilent(silent: bool)
        where ends .backHistory
    {
        if .sceneSilent == silent
        {
            return
        }

        let pos = .playbackPosition()
        .sceneSilent = silent
        if silent
        {
            if .voice
            {
                catch .voice.pause()
            }

            .silentOrigin = pos
            .silentClock.restart()
        }
        else
        {
            // The level or the mute may have changed while the scene held the sound.
            if .voice
            {
                catch .voice.setVolume(.muted ? 0 : .volume)
            }

            .seekSeconds(pos, remember: false)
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

    // Sets the playback volume, from 0 to 1, and shows it on the volume slider.
    mtd setVolume(volume: f32)
    {
        .volume = Math.clamp(volume, 0, 1)
        .volumeControl.showVolume(.volume)
        if .voice and not .muted and not .sceneSilent
        {
            catch .voice.setVolume(.volume)
        }
    }

    mtd stepVolume(direction: s32)
    {
        if .volumeControl.canStep(direction)
        {
            .setVolume(.volume + cast(f32, direction) * Viewer.VolumeStep)
        }
    }

    // Pauses or plays the sound, creating its voice on first use. Does nothing until the sound
    // engine is ready, or when the device refuses.
    mtd requestPlaybackToggle()
    {
        if not .sceneToggle or not .sceneToggle()
        {
            .togglePlayback()
        }
    }

    mtd requestPlaybackStop()
        where ends any Voice
    {
        if not .sceneStop or not .sceneStop()
        {
            .stopPlayback()
        }
    }

    mtd togglePlayback()
    {
        if .sceneSilent
        {
            .silentOrigin = .playbackPosition()
            .playing      = not .playing
            if .playing and .silentOrigin >= .duration
            {
                .silentOrigin = 0
            }

            .silentClock.restart()
            .refreshTransport()
            return
        }

        if not .engineReady or not .ensureVoice()
        {
            return
        }

        if .playing
        {
            catch .voice!.pause()
            {
                return
            }

            .playing = false
        }
        else
        {
            catch .voice!.play()
            {
                return
            }

            .playing = true
        }

        .refreshTransport()
    }

    mtd stopPlayback()
        where ends any Voice
    {
        if .voice
        {
            catch .voice.stop()
            {
                return
            }

            // A seek may have parked a voice whose buffers were never started.
            if .voice.playbackSampleFrame() != 0
            {
                catch .voice.seekSampleFrame(0)
                {
                    return
                }
            }
        }

        .playing      = false
        .elapsed      = 0
        .silentOrigin = 0
        .silentClock.reset()
        .refreshTransport()
    }

    // Applies what the window's play mode calls for once the sound has been played through.
    //
    // Stopping rewinds the transport either way: a sound has no last picture to park on, and
    // one that is to be replayed starts again from its first sample.
    mtd finishPlayback()
    {
        let continuation = .services.finished(me)
        .stopPlayback()
        if continuation == .Replay
        {
            .togglePlayback()
        }
    }
}

impl IWnd for Panel
{
    mtd impl onCommandEvent(evt: *CommandEvent)
    {
        evt.accepted = Utf8.startsWith(evt.id, "scope.sound.") and
                       Viewer.executeCommand(func|view = me|(entries) { view.describeLens(entries) }, .theme(), evt)
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .LanguageChanged
        {
            .retranslate()
        }

        .wnd.IWnd.onNotifyEvent(evt)
    }

    // The host keeps a viewer the reader switched away from, to bring it back as it was, so a
    // hidden player pauses: neither its sound nor its end may go on behind another viewer.
    mtd impl onStateEvent(evt: *StateEvent)
    {
        if evt.kind == .Hide and .playing and not .keepPlayingHidden
        {
            .togglePlayback()
        }
    }

    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if evt.task != ref .openTask or not .openTask.isDone()
        {
            evt.accepted = false
            return
        }

        if .retireRequested
        {
            discard catch .openTask.take()
            return
        }

        catch .completeOpen() as e { .services.failed(me, Viewer.failureText(e)) }
    }

    mtd impl onTimerEvent(evt: *TimerEvent)
    {
        if evt.timer != .timer
        {
            evt.accepted = false
            return
        }

        if not .openFinished
        {
            return
        }

        if .completeAudioTrackSelection()
        {
            return
        }

        .syncWaveform()
        .syncWaveformDetail()
        if not .playing or (not .voice and not .sceneSilent)
        {
            return
        }

        .elapsed = .playbackPosition()

        if .followLoop()
        {
            return
        }

        if .elapsed >= .duration and not .repeats()
        {
            if .sceneManaged
            {
                .playing      = false
                .silentOrigin = .duration
                .elapsed      = .duration
                .refreshTransport()
            }
            else
            {
                .finishPlayback()
            }

            return
        }

        .refreshTime()
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .retireBlocking()
        if .cover.isValid()
        {
            .app().renderer.removeTexture(ref .cover)
        }
    }

    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        if .waveform != null
        {
            .arrangeWave()
        }
    }

    // Crop the sleeve square or draw the same record motif as the explorer for a missing cover.
    private mtd paintCover(painter: *Painter, cover: Math.Rectangle)
    {
        let colors = .themeColors()
        .theme().drawFloatingShadow(painter, cover, CoverCorner)
        if .cover.isValid()
        {
            let width  = cast(f32, .cover.width)
            let height = cast(f32, .cover.height)
            let side   = Math.min(width, height)
            var brush  = Brush.createTexture(.cover)
            brush.uvMode = .FillSubRect
            brush.uvRect = Math.Rectangle{(width - side) * 0.5, (height - side) * 0.5, side, side}
            painter.fillRoundRect(cover, CoverCorner, CoverCorner, brush)
        }
        else
        {
            paintRecord(painter, cover, colors.raised, colors.faintText, colors.line, colors.softText)
        }
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        let colors  = .themeColors()
        let room    = .clientRect()
        let layout  = .pageLayout()
        painter.setParams(.Antialiased)
        if not layout.cover.isEmpty()
        {
            .paintCover(painter, layout.cover)
        }

        let textWidth = Math.max(0, room.width - 2 * .themeMetrics().floating_Inset)
        var y         = layout.titleTop
        if layout.titleSize
        {
            let titleFont = .theme().createDefaultFont(layout.titleSize, .Bold)
            let title     = Painter.elideString(.title(), titleFont, textWidth, .deviceScale())
            painter.drawString(Math.round((room.width - Painter.measureString(title, titleFont).width) * 0.5), y, title, titleFont, colors.text)
            y += titleFont.height + CreditGap
        }

        if layout.showCredits
        {
            let font    = .theme().createDefaultFont(CreditSize)
            let credits = Painter.elideString(.credits(), font, textWidth, .deviceScale())
            painter.drawString(Math.round((room.width - Painter.measureString(credits, font).width) * 0.5), y, credits, font, colors.softText)
        }
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        if evt.kind == .Pressed and evt.modifiers == .Control and evt.key == .G
        {
            .sendCommandEvent("scope.sound.goToTime")
            return
        }

        if evt.kind == .Pressed and evt.modifiers == .Alt and evt.key == .Left
        {
            .sendCommandEvent("scope.sound.navigationBack")
            return
        }

        if evt.kind == .Pressed and evt.modifiers == .Alt and evt.key == .Right
        {
            .sendCommandEvent("scope.sound.navigationForward")
            return
        }

        // Shift and an arrow step the rate, as they do over a film.
        if evt.kind == .Pressed and evt.modifiers == .Shift and (evt.key == .Left or evt.key == .Right)
        {
            .sendCommandEvent(evt.key == .Right ? "scope.sound.faster" : "scope.sound.slower")
            return
        }

        if evt.kind != .Pressed or evt.modifiers != .None
        {
            evt.accepted = false
            return
        }

        switch evt.key
        {
        case .Space, .MediaPlayPause: .sendCommandEvent("scope.sound.playPause")
        case .Left:                   .sendCommandEvent("scope.sound.seekBackward")
        case .Right:                  .sendCommandEvent("scope.sound.seekForward")
        case .M, .VolumeMute:         .sendCommandEvent("scope.sound.mute")
        case .Up:                     .sendCommandEvent("scope.sound.volumeUp")
        case .Down:                   .sendCommandEvent("scope.sound.volumeDown")
        case .Home:                   .sendCommandEvent("scope.sound.goToBeginning")
        case .PageUp:                 .sendCommandEvent(SoundCommands.PreviousLandmark)
        case .PageDown:               .sendCommandEvent(SoundCommands.NextLandmark)
        case .L:                      .sendCommandEvent(SoundCommands.PlayLoop)
        case .Oem4:                   .sendCommandEvent("scope.sound.loopStart")
        case .Oem6:                   .sendCommandEvent("scope.sound.loopEnd")
        case .MediaStop:              .sendCommandEvent("scope.sound.stop")
        default:                      evt.accepted = false
        }
    }
}

impl Panel
{
    // Uses the shared media arrangement: timeline above, play and clock at the left,
    // secondary transport after them, then the play mode and the volume at the right.
    //
    // Every control starts disabled; opening the sound enables what the engine can serve.
    mtd createTransportBar()
    {
        .volumeControl = Viewer.VolumeControl.create(.commands,
                                                     func|view = me|() { view.sendCommandEvent("scope.sound.mute") },
                                                     func|view = me|(volume) { view.setVolume(volume) },
                                                     func|view = me|(step) { view.sendCommandEvent(step > 0 ? "scope.sound.volumeUp" : "scope.sound.volumeDown") })
        .volumeControl.dockStyle = .Right
        .volumeControl.margin.x  = .themeMetrics().action_Gap

        with .optionsButton = Viewer.createOptionsButton(.commands)
        {
            .dockStyle  = .Right
            .sigPressed += func|view = me|(_) { view.sendCommandEvent("scope.sound.options") }
            .hide()
        }

        .playModeButton = Viewer.PlaybackButton.create(.commands, me, .services.playback)
        .playModeButton.dockStyle = .Right

        with .playButton = Viewer.createActionButton(.commands, .Play)
        {
            .dockStyle = .Left
            .toolTip   = texts().ui_TipPlay
            .enable(false)
            .sigPressed += func|view = me|(_) { view.sendCommandEvent("scope.sound.playPause") }
        }

        with .stopButton = Viewer.createActionButton(.commands, .Stop)
        {
            .dockStyle = .Left
            .toolTip   = texts().ui_TipStop
            .enable(false)
            .sigPressed += func|view = me|(_) { view.sendCommandEvent("scope.sound.stop") }
        }

        with .backwardButton = Viewer.createActionButton(.commands, .SeekBackward)
        {
            .dockStyle = .Left
            .setToolTip(texts().ui_TipBackward, Input.formatKeyShortcut(.None, .Left))
            .enable(false)
            .sigPressed += func|view = me|(_) { view.sendCommandEvent("scope.sound.seekBackward") }
        }

        with .forwardButton = Viewer.createActionButton(.commands, .SeekForward)
        {
            .dockStyle = .Left
            .setToolTip(texts().ui_TipForward, Input.formatKeyShortcut(.None, .Right))
            .enable(false)
            .sigPressed += func|view = me|(_) { view.sendCommandEvent("scope.sound.seekForward") }
        }

        with .timeLabel = Label.create(.commands, "", {0, 0, 128, 36}, null, .SecondaryText)
        {
            .dockStyle = .Left
            .margin.x  = 12
            .style.setFont(me.theme().createDefaultFontFs(12), .Regular)
            .setTextAlignment(.Left, .OpticalCenter)
        }

        with .timeline = Slider.create(.commands, {0, 0, 0, 28})
        {
            .dockStyle = .Top
            .margin    = {12, 0, 12, 8}
            .toolTip   = texts().ui_TipSeek
            .enable(false)
            .sigEndChange += func|view = me|(slider) { view.jumpTo(slider.value()) }
        }

        .timeLabel.sendToBack()
        .playButton.sendToBack()
        .timeline.sendToBack()
    }

    mtd setCompactTransport(compact: bool)
    {
        if compact == .compactTransport
        {
            return
        }

        .compactTransport   = compact
        .timeline.dockStyle = compact ? .Center : .Top
        .timeline.margin    = compact ? Math.Vector4{6, 0, 6, 0} : Math.Vector4{12, 0, 12, 8}
        if not compact
        {
            .timeline.resize(.timeline.position.width, 28, computeLayout: false)
        }

        // Only the height changes: the width asked for outlives the narrow cell.
        .commands.resize(.commands.preferredSize.x, compact ? themeActionButtonSize(.themeMetrics()) : TransportHeight)
        .arrangeWave()
        .invalidate()
    }

    mtd fitTransport()
    {
        let width   = .commands.position.width
        let action  = themeActionButtonSize(.themeMetrics())
        let buttons = 3 * action + .volumeControl.margin.x
        // A compact row keeps enough track to seek even with the longest clock.
        let clock = buttons + .timeLabel.position.width + .timeLabel.margin.x
        .timeLabel.show(width >= clock + (.compactTransport ? 80.0 : 0.0))
        .stopButton.show(width >= (.compactTransport ? 260 : 520))
        .backwardButton.show(not .compactTransport and width >= 520)
        .forwardButton.show(not .compactTransport and width >= 520)

        // The play mode and the options take the same cell, so either can stand for the measure.
        if .compactTransport
        {
            .volumeControl.hide()
        }
        else
        {
            .volumeControl.fitRow()
        }

        let options = not .volumeControl.showsSlider() or .movie.tracks.count > 1
        .optionsButton.show(options)
        .playModeButton.show(not options)
    }

    mtd showCompactOptions()
        where ends any IconButton
        where ends any SurfaceWnd
        where ends me
    {
        let sheet = OptionSheet.View.create(.optionsButton, func|view = me|(page) { view.describeOptions(page) }, owner: me)
        sheet.doModal(.optionsButton, autoDestroy: true)
    }

    // Describes what the bar leaves to its options: the track, and the controls it has no room for.
    mtd describeOptions(page: *OptionSheet.Page)
    {
        let size = themeRowIconSize(.themeMetrics())
        if .movie.tracks.count > 1
        {
            page.addLink(Film.texts().ui_OptionAudio,
                         Film.audioTrackName(.audioTrack, ref .sound),
                         func|view = me|(tracks) { view.describeAudioTracks(tracks) },
                         .theme().icon(.AudioTracks, size))
        }

        page.addAction(appStrings().cmd_Stop,
                       func|view = me|() { view.sendCommandEvent("scope.sound.stop") },
                       disabled: not .stopButton.isEnabled(),
                       icon: .theme().icon(.Stop, size))
        .volumeControl.addOptionRows(page)
        .services.playback.addOptionRows(page, me)
    }

    private mtd showAudioTracks()
    {
        let sheet = OptionSheet.View.create(.optionsButton, func|view = me|(page) { view.describeAudioTracks(page) }, owner: me)
        sheet.doModal(.optionsButton, autoDestroy: true)
    }

    mtd describeAudioTracks(page: *OptionSheet.Page)
    {
        let selected = .pendingTrack == Swag.U64.Max ? .audioTrack : .pendingTrack
        for ref track, index in .movie.tracks
        {
            page.addChoice(Film.audioTrackTitle(cast(u32, index), track),
                           index == selected,
                           func|view = me, index|() { view.requestAudioTrack(index) },
                           note: Film.audioTrackLanguage(track))
        }
    }

    // Builds the sound panel: commands, transport bar and waveform view, then opens the file in
    // the background.
    func create(host: Viewer.Host, load = true)->*Panel
    {
        let services = host.services()

        with let result = Wnd.create!{Panel}(host.contentParent(), "scope.sound")
        {
            .backgroundStyle = .View
            .services        = services
            .thumbnail       = host.isThumbnail()
        }

        if load
        {
            result.commands = host.createCommandGroup(CommandWidth)
            result.commands.resize(CommandWidth, TransportHeight)
            result.createTransportBar()
            result.commands.hookOnEvent = func|view = result|(_, evt)->bool
            {
                if evt is ResizeEvent
                {
                    view.fitTransport()
                }

                return false
            }
        }

        with result.waveform = Wnd.create!{WaveformView}(result, "scope.sound.waveform")
        {
            .panel = result
            .backgroundStyle = .Transparent
        }

        if load
        {
            result.refreshTransport()
        }

        result.applyLayout()
        result.arrangeWave()
        result.openFileName = host.fileName()
        if not load
        {
            return result
        }

        result.timer = result.addTimer(33_ms)

        // A worker allocates with the default allocator, so the owned packet table it builds can
        // be handed to the GUI thread.
        let view = result
        result.openTask.submit(func|view|()->SoundOpenResult fail
        {
            var opened: SoundOpenResult
            opened.tags = SoundTags.read(view.openFileName, SoundTagReadFlags.Picture | .OggComments | .BroadcastWave | .FlacComments)
            let cueSidecar = readCueSidecar(view.openFileName)
            opened.landmarks       = #move cueSidecar.markers
            opened.landmarkWarning = cueSidecar.invalid
            opened.coverImage      = embeddedSleeve(ref opened.tags)
            if not opened.coverImage.isValid()
            {
                opened.coverImage = localSleeve(view.openFileName)
            }

            let before = catch File.version(view.openFileName) orelse {}
            opened.sound = try openSound(view.openFileName, ref opened.movie)
            let after = catch File.version(view.openFileName) orelse {}
            if before.sameVersion(after)
            {
                opened.fileVersion = after
            }

            opened.marks = FileMarks.read(view.openFileName, opened.sound.sampleRateHz(), opened.sound.sampleFrameCount())
            opened.marks.addChapters(ref opened.movie.chapters, opened.sound.sampleRateHz(), opened.sound.sampleFrameCount())
            return opened
        },
                               result.taskNotifier(ref result.openTask))
        return result
    }
}

// Creates the integrated sound playback and waveform view and connects it to the host.
impl Panel
{
    // Describes the recording in the information sheet: its length, then how it is stored.
    mtd describeInformation(sheet: *InfoSheet)
    {
        var data: MediaInfoData
        if .duration > 0
        {
            data.addFigure(.Duration, durationText(.duration))
        }

        data.add(.Sound, group: true)

        // How the samples are stored, then the throughput of that payload over the length.
        data.add(.Format, encodingText(.sound.sampleEncoding()))
        let bitrate = videoBitrate(.sound.payloadSize(), cast(f64, .duration))
        if bitrate.count
        {
            data.add(.Bitrate, bitrate)
        }

        data.add(.SampleRate, Format.toString("% Hz", .sound.sampleRateHz()))
        data.add(.Channels, channelsText(cast(u32, .sound.numChannels())))
        data.add(.SampleSize, Format.toString("% bit", .sound.sampleStorageBits()))

        if .movie.tracks.count > 1
        {
            data.add(.Track, Film.audioTrackName(.audioTrack, ref .sound))
        }

        if not .movie.unavailablePictureCodec.isEmpty()
        {
            data.add(.Video, group: true)
            data.add(.Codec, Format.toString(texts().ui_PictureUnavailable, .movie.unavailablePictureCodec))
        }

        // What the tags of the file say of the recording, as they spell it.
        if .openFinished and not .tags.isEmpty()
        {
            data.add(.Tags, group: true)
            for row in [{field: MediaInfoField.Title, value: .tags.title.toString()}, {field: MediaInfoField.Artist, value: .tags.artist.toString()},
                        {field: MediaInfoField.Album, value: .tags.album.toString()}, {field: MediaInfoField.AlbumArtist, value: .tags.albumArtist.toString()},
                        {field: MediaInfoField.Year, value: .tags.year.toString()}, {field: MediaInfoField.TrackNumber, value: .tags.track.toString()},
                        {field: MediaInfoField.Disc, value: .tags.disc.toString()}, {field: MediaInfoField.Genre, value: .tags.genre.toString()}] where row.value.count
            {
                data.add(row.field, row.value)
            }
        }

        // The levels are known once the waveform worker has read every sample.
        if .levelsShown and .levelsRead
        {
            data.add(.Levels, group: true)
            data.add(.SamplePeak, decibelsText(.levels.peakDecibels()))
            data.add(.RmsLevel, decibelsText(.levels.rmsDecibels()))
            data.add(.FullScale, sampleCountText(.levels.fullScale))
        }

        data.describe(sheet)
        if .openFinished and .tags.broadcastWave.present
        {
            let strings  = texts()
            let metadata = ref .tags.broadcastWave
            sheet.addSection(strings.ui_BroadcastWave)
            for row in [{label: strings.ui_BroadcastDescription, value: metadata.description.toString()},
                        {label: strings.ui_BroadcastOriginator, value: metadata.originator.toString()},
                        {label: strings.ui_BroadcastOriginatorReference, value: metadata.originatorReference.toString()},
                        {label: strings.ui_BroadcastDate, value: metadata.originationDate.toString()},
                        {label: strings.ui_BroadcastTime, value: metadata.originationTime.toString()}] where row.value.count
            {
                sheet.addReading(row.label, row.value, mono: false, copyValue: row.value)
            }

            let reference = Format.toString("%", metadata.timeReference)
            let version   = Format.toString("%", metadata.version)
            sheet.addReading(strings.ui_BroadcastTimeReference, reference, copyValue: reference)
            sheet.addReading(strings.ui_BroadcastVersion, version, copyValue: version)
        }

        if .openFinished
        {
            .describeLoopFrames(sheet)
            let strings = texts()
            describeSoundComments(sheet, .tags.oggComments.toSlice(), .tags.skippedOggComments, strings.ui_OggSourceComments, strings.ui_OggCommentsOmitted)
            describeSoundComments(sheet, .tags.flacComments.toSlice(), .tags.skippedFlacComments, strings.ui_FlacSourceComments, strings.ui_FlacCommentsOmitted)
        }
    }
}

private func describeSoundComments(sheet: *InfoSheet, comments: [..] const SoundTagComment, skipped: u32, title, omittedText: string)
{
    if not comments.count and not skipped
    {
        return
    }

    sheet.addSection(title)
    for ref comment in comments
    {
        sheet.addReading(comment.name, comment.value, mono: false, copyValue: comment.value)
    }

    if skipped
    {
        sheet.addNote(Format.toString(omittedText, skipped))
    }
}

func createViewer(host: Viewer.Host)
{
    let view = Panel.create(host)
    host.attachView(view)
    host.setDetails(view.details)
    host.setLensSource(func|view|(entries) { view.describeLens(entries) })
    host.setCommandSource(func|view|(catalog, label) fail { try view.registerViewCommands(catalog, label) })
    host.setInformation(func|view|(sheet) { view.describeInformation(sheet) })

    with var lifecycle: Viewer.LifecycleApi
    {
        .retire    = func|view|()->bool => view.retire()
        .isLoading = func|view|()->bool => view.isLoading()
        .needsLoadingOverlay = func|view|()->bool => view.needsLoadingOverlay()
    }

    host.setLifecycle(lifecycle)
}

// Brings `image` down to `side`, by default twice the side of the cover, which is all the page
// ever draws of it.
private func fitSleeve(image: *Image, side = cast(s32, CoverSize * 2))
{
    let largest = Math.max(image.width, image.height)
    if largest <= side
    {
        return
    }

    let scale = cast(f32, side) / cast(f32, largest)
    image.resize(Math.max(1, cast(s32, cast(f32, image.width) * scale)), Math.max(1, cast(s32, cast(f32, image.height) * scale)), .Bilinear)
}

// Returns the sleeve the recording's own tags embed, decoded and fitted, or an invalid image when
// they embed none or it does not decode. The encoded picture is released either way. `side`
// bounds the result, by default to what the page draws.
func embeddedSleeve(tags: *SoundTags, side = cast(s32, CoverSize * 2))->Image
{
    var result: Image
    if not tags.picture.isEmpty()
    {
        result = catch Image.decode(tags.pictureExtension.toString(), tags.picture.toSlice(), {useDisplayColors: true}) orelse {}
        if result.isValid()
        {
            fitSleeve(ref result, side)
        }
    }

    tags.picture.clear()
    return result
}

// Returns the sleeve stored beside `fileName` — `cover`, `folder` or `front`, in JPEG or PNG —
// decoded and fitted, or an invalid image when there is none. A sleeve the recording embeds
// comes first; this one is shared by the folder.
func localSleeve(fileName: string)->Image
{
    const MaxBytes = 16_u64 * 1024 * 1024
    let folder = Path.directoryName(fileName) orelse ""
    for name in ["cover.jpg", "folder.jpg", "front.jpg", "cover.png", "folder.png", "front.png"]
    {
        let candidate = Path.combine(folder, name)
        if not File.exists(candidate)
        {
            continue
        }

        let info = catch File.info(candidate) { continue }
        if info.size > MaxBytes
        {
            continue
        }

        var image = catch Image.load(candidate, {useDisplayColors: true}) { continue }
        fitSleeve(ref image)
        return image
    }

    return {}
}
