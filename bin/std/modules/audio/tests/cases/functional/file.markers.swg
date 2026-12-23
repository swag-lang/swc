using Swag, Core

private func addNumber(bytes: *Array!{u8}, value: u64, size: u32, bigEndian: bool)
{
    for index in size
    {
        bytes.add(Math.byteAt(value, bigEndian ? size - 1 - index : index))
    }
}

private func addChunk(bytes: *Array!{u8}, kind: string, content: [..] const u8, bigEndian: bool)
{
    bytes.add(cast([..] const u8, kind))
    addNumber(bytes, content.count, 4, bigEndian)
    bytes.add(content)
    if content.count & 1
    {
        bytes.add(0)
    }
}

// Puts chunks behind the sound of a file of four stereo frames.
private func markedFile(chunks: [..] const u8, bigEndian: bool)->Array!{u8}
{
    var body, format: Array!{u8}
    body.add(cast([..] const u8, bigEndian ? "AIFF" : "WAVE"))
    if bigEndian
    {
        format.add([0_u8, 2, 0, 0, 0, 4, 0, 16, 0x40, 0x0E, 0xBB, 0x80, 0, 0, 0, 0, 0, 0])
        addChunk(ref body, "COMM", format.toSlice(), true)
    }
    else
    {
        format.add([1_u8, 0, 2, 0, 0x80, 0xBB, 0, 0, 0, 0xEE, 2, 0, 4, 0, 16, 0])
        addChunk(ref body, "fmt ", format.toSlice(), false)
    }

    var sound: [24] u8
    addChunk(ref body, bigEndian ? "SSND" : "data", sound[until bigEndian ? 24 : 16], bigEndian)
    body.add(chunks)
    var result: #returntype
    addChunk(ref result, bigEndian ? "FORM" : "RIFF", body.toSlice(), bigEndian)
    return result
}

private func readMarkers(chunks: [..] const u8, bigEndian: bool)->SoundMarkers fail
{
    let path = audioRunTempPath("markers", "bin")
    expect File.writeAllBytes(path, markedFile(chunks, bigEndian).toSlice())
    defer discard catch File.delete(path)
    return try SoundMarkers.read(path)
}

// `loops` has the six fields of each one.
private func samplerChunk(loops: [..] const u32)->Array!{u8}
{
    var content, result: Array!{u8}
    content.resize(28)
    addNumber(ref content, loops.count / 6, 4, false)
    addNumber(ref content, 0, 4, false)
    for field in loops
    {
        addNumber(ref content, field, 4, false)
    }

    addChunk(ref result, "smpl", content.toSlice(), false)
    return result
}

// WAVE cue points keep their identifiers when they share a place, and take their texts from a list that can come
// first. The last frame of a sampler loop becomes the end of a half-open range.
#test
{
    var chunks, list, cues: Array!{u8}
    list.add(cast([..] const u8, "adtl"))
    addChunk(ref list, "labl", [7_u8, 0, 0, 0, 'V'_u8, 'e'_u8, 'r'_u8, 's'_u8, 'e'_u8, 0], false)
    addChunk(ref list, "labl", [9_u8, 0, 0, 0, 0xC9, 't'_u8, 0xE9], false)
    addChunk(ref list, "note", [9_u8, 0, 0, 0, 'n'_u8, 'o'_u8, 0], false)
    addChunk(ref list, "ltxt", [9_u8, 0, 0, 0, 2, 0, 0, 0, 'r'_u8, 'g'_u8, 'n'_u8, ' '_u8, 0, 0, 0, 0, 0, 0, 0, 0], false)
    addChunk(ref list, "labl", [8_u8, 0, 0, 0, 'x'_u8], false)     // No such point.
    addChunk(ref chunks, "LIST", list.toSlice(), false)

    addNumber(ref cues, 2, 4, false)
    for id in [7_u64, 9]
    {
        for field in [id, 0_u64, 0x6174_6164, 0, 0, 1]
        {
            addNumber(ref cues, field, 4, false)
        }
    }

    addChunk(ref chunks, "cue ", cues.toSlice(), false)
    list.clear()
    list.add(cast([..] const u8, "adtl"))
    addChunk(ref list, "note", [7_u8, 0, 0, 0, 'l'_u8, 'o'_u8, 'w'_u8], false)
    addChunk(ref chunks, "list", list.toSlice(), false)     // As some recorders name it.
    chunks.add(samplerChunk([5_u32, 0, 1, 3, 0, 0, 6, 1, 0, 0, 0, 3, 7, 2, 0, 1, 0, 1, 8, 40, 0, 1, 0, 1]).toSlice())

    let result = expect readMarkers(chunks.toSlice(), false)
    Swag.require(result.markers.count == 2 and result.loops.count == 4)
    Swag.require(result.markers[0].id == 7 and
                 result.markers[0].position == 1 and
                 result.markers[0].label == "Verse")
    Swag.require(not result.markers[0].frameCount and result.markers[0].note == "low")
    Swag.require(result.markers[1].id == 9 and
                 result.markers[1].position == 1 and
                 result.markers[1].label == "Été")
    Swag.require(result.markers[1].frameCount == 2 and result.markers[1].note == "no")

    // The first loop ends exactly at the end of the sound.
    const Modes: [4] SoundLoopMode = [.Forward, .Alternating, .Backward, .Custom]
    const Ends:  [4] u64 = [4, 1, 2, 2]
    const Plays: [4] u32 = [0, 3, 1, 1]
    for loop, index in result.loops
    {
        Swag.require(loop.id == 5 + index and loop.start == (index ? 0 : 1) and loop.end == Ends[index])
        Swag.require(loop.mode == Modes[index] and loop.repeatCount == Plays[index] and not loop.isRelease)
    }
}

// AIFF loops go from one marker to another, which the file can state later.
#test
{
    var chunks, marks: Array!{u8}
    addChunk(ref chunks, "INST", [60_u8, 0, 0, 127, 1, 127, 0, 0, 0, 1, 0, 1, 0, 3, 0, 2, 0, 2, 0, 3], true)
    marks.add([0_u8, 3])
    marks.add([0_u8, 1, 0, 0, 0, 0, 5, 'S'_u8, 't'_u8, 'a'_u8, 'r'_u8, 't'_u8])
    marks.add([0_u8, 2, 0, 0, 0, 0, 4, 'S'_u8, 'a'_u8, 'm'_u8, 'e'_u8, 0])
    marks.add([0_u8, 3, 0, 0, 0, 4, 0, 0])
    addChunk(ref chunks, "MARK", marks.toSlice(), true)
    let result = expect readMarkers(chunks.toSlice(), true)
    Swag.require(result.markers.count == 3 and result.loops.count == 2)
    Swag.require(result.markers[0].label == "Start" and
                 result.markers[1].label == "Same" and
                 result.markers[2].label.isEmpty())
    Swag.require(result.markers[1].id == 2 and not result.markers[1].position and result.markers[2].position == 4)
    Swag.require(result.loops[0].id == 1 and not result.loops[0].start and result.loops[0].end == 4)
    Swag.require(result.loops[0].mode == .Forward and not result.loops[0].isRelease)
    Swag.require(result.loops[1].id == 2 and result.loops[1].mode == .Alternating and result.loops[1].isRelease)
}

// Tables that run past their chunk, and loops that end before they start, are refused.
#test
{
    var cue, mark, missing: Array!{u8}
    addChunk(ref cue, "cue ", [2_u8, 0, 0, 0, 0, 0, 0, 0], false)
    requireError(try readMarkers(cue.toSlice(), false), Errors.InvalidFormatError, "WAVE cue chunk is truncated")
    requireError(try readMarkers(samplerChunk([0_u32, 0, 3, 2, 0, 0]).toSlice(), false), Errors.InvalidFormatError, "WAVE sampler loop ends before it starts")
    addChunk(ref mark, "MARK", [0_u8, 1, 0, 1, 0, 0, 0, 0, 9, 'a'_u8], true)
    requireError(try readMarkers(mark.toSlice(), true), Errors.InvalidFormatError, "AIFF marker chunk is truncated")
    addChunk(ref missing, "INST", [60_u8, 0, 0, 127, 1, 127, 0, 0, 0, 1, 0, 1, 0, 3, 0, 0, 0, 0, 0, 0], true)
    requireError(try readMarkers(missing.toSlice(), true), Errors.InvalidFormatError, "AIFF loop refers to a missing marker")

    let plain = expect readMarkers([], false)
    Swag.require(plain.markers.isEmpty() and plain.loops.isEmpty())
    requireError(try SoundMarkers.read(audioGetTestFixturePath("mp3-stereo-44100.mp3")), Errors.UnsupportedFormatError)
}
