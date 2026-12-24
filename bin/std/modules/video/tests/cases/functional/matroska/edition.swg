#global private

using Core, Core.Errors

const FixtureName = "ordered-edition.mkv"

// What the edition of the fixture plays, in seconds: the media from `stored`, at `start`. The media holds
// eight seconds of pictures at 25 a second, and 8.6 seconds of sound.
struct PlayedPart
{
    stored: f64
    end:    f64
    start:  f64
}

const Parts = [
    PlayedPart{4, 6, 0},
    PlayedPart{0, 2.2, 2},
    PlayedPart{4.5, 5.02, 4.2},
    PlayedPart{7, 8.5, 4.72},
    PlayedPart{0.2, 0.6, 6.22}]

const EditionSeconds = 6.62

// Returns the stored rank of every picture the edition shows. A reader that has not met the end of the
// pictures repeats the last one, `asStill`, while a part goes on without them.
func playedPictures(asStill: bool)->Array!{u64}
{
    var result: #returntype
    for part in Parts
    {
        let first = cast(u64, Math.ceil(part.stored * 25 - 0.02))
        for index in first until cast(u64, Math.ceil(part.end * 25 - 0.02))
        {
            if index < 200 or asStill
            {
                result.add(Math.min(index, 199_u64))
            }
        }
    }

    return result
}

func requirePictures(reader: *Reader, stored: [..] const PlanarFrame, played: [..] const u64, step, offset: u64)
{
    var picture: PlanarFrame
    for index in played.count
    {
        let rank = (index * step + offset) % played.count
        expect reader.decodeFramePlanesInto(ref picture, rank)
        Swag.require(picture.luma.toSlice() == stored[played[rank]].luma.toSlice(), Format.toString("rank %", rank))
        Swag.require(picture.chromaB.toSlice() == stored[played[rank]].chromaB.toSlice())
    }
}

func samplesOf(sound: *const Audio.SoundFile, first, count: u64)->Array!{s16}
{
    var result: #returntype
    result.resize(count * sound.numChannels())
    expect sound.decodePcm16(first, result.toSlice())
    return result
}

// Requires `sound` to play the parts of `stored`, a track of the media, without a sample too many or too few.
func requireJoinedSound(sound, stored: *const Audio.SoundFile)
{
    let rate  = cast(f64, sound.sampleRateHz())
    let whole = samplesOf(stored, 0, stored.sampleFrameCount())
    let first = cast(u64, Math.round(sound.timelineStartSeconds() * rate))
    let heard = samplesOf(sound, 0, sound.sampleFrameCount())
    Swag.require(stored.timelineStartSeconds() == 0 and stored.numChannels() == 1 and heard.count != 0)
    for part in Parts
    {
        let begin  = cast(u64, Math.round(part.start * rate))
        let source = cast(u64, Math.round(part.stored * rate))
        for index in cast(u64, Math.round((part.start + part.end - part.stored) * rate)) - begin
        {
            let at = begin + index
            if at >= first and at - first < heard.count
            {
                let expected = source + index < whole.count ? whole[source + index] : 0_s16
                Swag.require(heard[at - first] == expected, Format.toString("sample %", at))
            }
        }
    }
}

func requireEditionCues(reader: *const Reader)
{
    const Cues = [
        {text: "three", start: 0.0,  end: 1.2},
        {text: "one",   start: 2.5,  end: 3.0},
        {text: "two",   start: 3.9,  end: 4.2},
        {text: "three", start: 4.2,  end: 4.72},
        {text: "four",  start: 5.62, end: 6.12},
        {text: "one",   start: 6.52, end: 6.62}]
    let track = unwrap reader.subtitleTrack(0)
    Swag.require(track.cues.count == Cues.count)
    for expected, index in Cues
    {
        let cue = ref track.cues[index]
        Swag.require(track.cueContent(index) == expected.text)
        Swag.require(Math.abs(cue.startSeconds - expected.start) < 0.0015 and Math.abs(cue.endSeconds - expected.end) < 0.0015)
    }

    // The subtitle pictures are shown from 0.4, 2.1 and 4.3 seconds of the media, for 0.8, 0.7 and 1 second.
    const Pictures = [
        {start: 0.3,  end: 1.32},
        {start: 2.4,  end: 3.2},
        {start: 4.1,  end: 4.2},
        {start: 4.2,  end: 4.72},
        {start: 6.42, end: 6.62}]
    let pictures = unwrap reader.pictureSubtitleTrack(0)
    Swag.require(pictures.cueCount() == Pictures.count, Format.toString("% cues", pictures.cueCount()))
    for expected, index in Pictures
    {
        let cue = unwrap pictures.cue(index)
        Swag.require(Math.abs(cue.startSeconds - expected.start) < 0.012 and Math.abs(cue.endSeconds - expected.end) < 0.012, Format.toString("% %", cue.startSeconds, cue.endSeconds))
    }

    let first = expect pictures.decode(1)
    let again = expect pictures.decode(4)
    let other = expect pictures.decode(2)
    Swag.require(first.parts.count == 1 and first.parts[0].image.pixels.toSlice() == again.parts[0].image.pixels.toSlice())
    Swag.require(first.parts[0].image.pixels.toSlice() != other.parts[0].image.pixels.toSlice())
}

struct ExpectedPlace
{
    id:         u64
    start, end: f64
}

func waitForSound(reader: *Reader)
{
    let decoder = cast(*Matroska.Decoder, (unwrap reader.decoder).buffer)
    for 20_000 where not Atomic.get(ref decoder.fileIndex!.soundStage)
    {
        Threading.Thread.sleep(1_ms)
    }

    Swag.require(reader.audioTrackCount() == 2)
}

func readStoredPictures(reader: *Reader)->Array!{PlanarFrame}
{
    var result: #returntype
    result.resize(200)
    for index in result.count
    {
        expect reader.decodeFramePlanesInto(ref result[index], index)
    }

    return result
}

// An ordered edition is one timeline: pictures, times, sound, subtitles and chapters follow the order of its
// chapters. Some of them repeat, skip or overlap parts of the media.
#test
{
    let path   = videoFixturePath(FixtureName)
    let bytes  = expect File.readAllBytes(path)
    var media  = expect Reader.open(path, storedOrder: true)
    let stored = readStoredPictures(ref media)
    var file   = expect Reader.open(path)
    var memory = expect Reader.openMemory(FixtureName, bytes.toSlice())
    for reader, index in [ref file, ref memory]
    {
        let played = playedPictures(asStill: index == 0)
        Swag.require(played.count == (index ? 153 : 166))
        requirePictures(reader, stored.toSlice(), played.toSlice(), 1, 0)
        requirePictures(reader, stored.toSlice(), played.toSlice(), 37, 150)
        Swag.require(reader.frameCount() == played.count or (not index and not reader.frameCount()))
        Swag.require(Math.abs(reader.durationInSeconds() - EditionSeconds) < 0.001)

        var last = -0.04_f64
        for part in Parts
        {
            // The picture of the edition at a time is the one the media has there.
            for back in [0.025, 0.25, 0.39]
            {
                let rank = reader.frameAtTime(part.start + back)
                Swag.require(played[rank] == Math.min(cast(u64, (part.stored + back) * 25 + 0.001), 199))
            }
        }

        for rank in played.count
        {
            let time = reader.frameTimestamp(rank)
            Swag.require(time > last and time - last < (index and played[rank] == 5 ? 0.6 : 0.0815))
            Swag.require(played[reader.frameAtTime(time + 0.0005)] == played[rank], Format.toString("% %", rank, time))
            last = time
        }

        Swag.require(reader.frameAtTime(EditionSeconds) == played.count)
        Swag.require(reader.syncFrameAt(0) == 20 and
                     reader.syncFrameAt(21) == 50 and
                     reader.syncFrameAt(51) == 112)
        requireError(try reader.decodeFrame(played.count), BadParameterError)
    }

    waitForSound(ref file)
    requireEditionCues(ref file)
    requireEditionCues(ref memory)
}

// The sound goes on across every join, to the sample. A chapter that ends after the sound is silent there.
#test
{
    let path  = videoFixturePath(FixtureName)
    var media = expect Reader.open(path, storedOrder: true)
    var file  = expect Reader.open(path)
    waitForSound(ref media)
    waitForSound(ref file)
    for index in 2_u32
    {
        let sound = unwrap file.audioTrack(index)
        Swag.require(sound.timelineStartSeconds() == 0)
        Swag.require(sound.sampleFrameCount() == cast(u64, Math.round(EditionSeconds * 8000)))
        requireJoinedSound(sound, unwrap media.audioTrack(index))

        // A range that starts at a join needs the packet before it.
        let begin = samplesOf(sound, 33_600, 500)
        let whole = samplesOf(sound, 0, sound.sampleFrameCount())
        Swag.require(begin.toSlice() == whole.toSlice()[33_600 until 34_100])
    }

    // Until the whole file is indexed, a window around the wanted time holds the same sound.
    let decoder = cast(*Matroska.Decoder, (unwrap file.decoder).buffer)
    let index   = unwrap decoder.fileIndex
    for seconds in [0.0, 1.9, 3.0, 4.7, 6.3]
    {
        let target = cast(u64, seconds * 1_000_000_000.0)
        Atomic.exchange(ref index.soundPause, 1)
        Matroska.selectSoundWindow(index, target)
        expect Matroska.buildEditionWindow(index, target)
        Swag.require(Atomic.get(ref index.currentSeekSound) != 0 and file.audioTrackCount() == 2)
        for track in 2_u32
        {
            let sound = unwrap file.audioTrack(track)
            Swag.require(Math.abs(sound.timelineStartSeconds() - seconds) < 0.001)
            Swag.require(Math.abs(sound.timelineStartSeconds() + sound.durationInSeconds() - EditionSeconds) < 0.001)
            requireJoinedSound(sound, unwrap media.audioTrack(track))
        }
    }
}

// The chapters stand where they play. One that plays another file, or that is disabled, is still listed.
#test
{
    const Presented = [
        ExpectedPlace{1, 0.0, 2.0},
        ExpectedPlace{2, 2.0, 2.0},
        ExpectedPlace{21, 2.0, 2.0},
        ExpectedPlace{3, 2.0, 3.5},
        ExpectedPlace{31, 2.5, 3.0},
        ExpectedPlace{4, 3.5, 4.2},
        ExpectedPlace{5, 4.2, 4.2},
        ExpectedPlace{6, 4.2, 4.72},
        ExpectedPlace{7, 4.72, 6.22},
        ExpectedPlace{8, 6.22, 6.62},
        ExpectedPlace{9, 2.0, 4.2}]
    const Stored = [
        ExpectedPlace{1, 4.0, 6.0},
        ExpectedPlace{2, 6.0, 6.0},
        ExpectedPlace{21, 6.0, 6.0},
        ExpectedPlace{3, 0.0, 1.5},
        ExpectedPlace{31, 0.5, 1.0},
        ExpectedPlace{4, 1.5, 2.2},
        ExpectedPlace{5, 2.2, 3.0},
        ExpectedPlace{6, 4.5, 5.02},
        ExpectedPlace{7, 7.0, 8.5},
        ExpectedPlace{8, 0.2, 0.6},
        ExpectedPlace{9, 0.0, 8.6},
        ExpectedPlace{10, 2.5, 3.0}]
    for storedOrder in [false, true]
    {
        let expected: [..] const ExpectedPlace = storedOrder ? Stored : Presented
        var reader = expect Reader.open(videoFixturePath(FixtureName), storedOrder: storedOrder)
        Swag.require(reader.chapterCount() == expected.count)
        for value, index in expected
        {
            let chapter = unwrap reader.chapter(cast(u32, index))
            Swag.require(chapter.id == value.id and chapter.isElsewhere == (value.id == 2 or value.id == 21))
            Swag.require(Math.abs(chapter.startSeconds - value.start) < 0.0001 and Math.abs(chapter.endSeconds - value.end) < 0.0001, Format.toString("chapter %", value.id))
        }

        Swag.require(reader.chapter(1)!.title == "Prologue" and reader.chapter(6)!.isEnabled == false)
        Swag.require(Math.abs(reader.durationInSeconds() - (storedOrder ? 8.728 : EditionSeconds)) < 0.001)
    }
}

// Pictures alone follow the edition too, and a key picture is one that it plays.
#test
{
    let path   = videoFixturePath(FixtureName)
    var media  = expect Reader.open(path, pictureOnly: true, storedOrder: true)
    var reader = expect Reader.open(path, pictureOnly: true)
    Swag.require(reader.audioTrackCount() == 0 and reader.chapterCount() == 0)
    for entry in [{time: 0.1, stored: 120_u64}, {time: 1.5, stored: 120}, {time: 2.0, stored: 0}, {time: 4.0, stored: 0}, {time: 6.0, stored: 180}]
    {
        let picture  = expect reader.decodeKeyPicture(entry.time)
        let original = expect media.decodeFrame(entry.stored)
        Swag.require(picture.pixels.toSlice() == original.pixels.toSlice(), Format.toString("time %", entry.time))
    }

    let last     = expect reader.decodeFrame(165)
    let original = expect media.decodeFrame(14)
    Swag.require(last.pixels.toSlice() == original.pixels.toSlice())
}
