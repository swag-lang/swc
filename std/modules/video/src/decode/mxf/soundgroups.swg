//! Format: Channel labels and soundfield groups of the Material Exchange Format (MXF), SMPTE ST 377-4, with the labels of SMPTE ST 428-12, ST 2067-8 and ST 377-42.
//! Supported: The WAVE position of every labeled channel, tracks of one channel that a group joins, and the two unlabeled tracks of one channel of a file that has no other one.
//! Not supported: A track of several channels that holds more than one group, and positions that WAVE has no name for.
//! Role: This file tells which tracks make one sound, and where its channels go.
//
#global #[Swag.StrictSafety]
#global namespace Mxf
#global internal

using Core, Audio

// One sound track, and what is known about its channels.
#[Swag.NoCopy]
struct SoundPart
{
    #[Swag.View]
    track:    maybe *const EssenceTrack
    sound:    TimedSound
    listed:   u64            // Its place in the list of tracks.
    group:    Identifier     // The soundfield group its channels belong to, or zero.
    position: u32            // WAVE position of its only channel, or zero.
}

// Positions by the last byte of the labels, SMPTE ST 428-12 table 3. Surround channels without a side are the back
// ones of WAVE, as in every other container.
private const CinemaPositions: [14] u32 = [
    0,
    0x0001, 0x0002, 0x0004, 0x0008,     // L, R, C, LFE
    0x0010, 0x0020, 0x0200, 0x0400,     // Ls, Rs, Lss, Rss
    0x0010, 0x0020, 0x0040, 0x0080,     // Lrs, Rrs, Lc, Rc
    0x0100]     // Cs

// The same for SMPTE ST 2067-8 table 1: M1, M2, Lt, Rt, Lst, Rst, S.
private const MasterPositions: [8] u32 = [0, 0x0001, 0x0002, 0x0001, 0x0002, 0x0010, 0x0020, 0x0100]

// The same for the heights of SMPTE ST 377-42 table 3, whose sides WAVE does not tell from the back.
private const HeightPositions: [17] u32 = [
    0,
    0x1000, 0x4000, 0x2000, 0x8000, 0x2_0000,     // Lh, Rh, Ch, Lsh, Rsh
    0, 0, 0x8000, 0x2_0000,      // Lssh, Rssh, Lrsh, Rrsh
    0, 0, 0x0800, 0x0008, 0,     // Lts, Rts, Ts, LFE1, LFE2
    0x1_0000, 0x0100]            // Crh, Cr

// The same for the labels of immersive sound, SMPTE ST 2098-5: Lw, Rw, Ltfs, Rtfs, Ltms, Rtms, Ltrs, Rtrs.
private const ImmersivePositions: [9] u32 = [0, 0, 0, 0x1000, 0x4000, 0, 0, 0x8000, 0x2_0000]

// Returns the WAVE position of the channel that `label` names, or zero.
private func positionOf(label: [..] const u8)->u32
{
    func positionAt(positions: [..] const u32, index: u8)->u32 => index < positions.count ? positions[index] : 0

    let isImmersive = Slice.equals(label[8 until 13], [0x0E_u8, 9, 1, 1, 4])
    if isImmersive
    {
        return positionAt(ImmersivePositions, label[13])
    }

    let isChannel = Slice.equals(label[8 until 11], [3_u8, 2, 1])
    if not isChannel
    {
        return 0
    }

    switch label[11]
    {
    case 0x20: return positionAt(MasterPositions, label[12])
    case 0x30: return label[12] == 1 ? positionAt(HeightPositions, label[13]) : 0
    default:   return positionAt(CinemaPositions, label[11])
    }
}

// Lists the channels at `positions` in the order of WAVE. Returns nothing when they do not have one position each.
private func orderOf(positions: [..] const u32)->Array!{u8}
{
    var result: #returntype
    var mask = 0_u32
    for position in positions
    {
        if not position or mask & position
        {
            return result
        }

        mask |= position
    }

    for bit in 32 where mask & (1_u32 << bit)
    {
        result.add(cast(u8, Slice.findLinear(positions, 1_u32 << bit)))
    }

    return result
}

// Takes what the labels of the track state about its channels.
func readChannels(packets: *const Index, part: *SoundPart)
    where ends part.sound.channelOrder
    where ends part.sound.language
{
    let description = part.track!.description
    if not description
    {
        return
    }

    let sound  = ref part.sound
    let labels = packets.channelLabels(description)
    sound.language = packets.languageOf(description)
    if sound.channels == 1
    {
        if labels.count == 1
        {
            part.group    = labels[0].soundGroup
            part.position = positionOf(labels[0].channelName)
        }

        return
    }

    var positions: Array!{u32}
    positions.resize(sound.channels)
    for label in labels where label.channelNumber and label.channelNumber <= sound.channels
    {
        positions[label.channelNumber - 1] = positionOf(label.channelName)
    }

    // Only samples of whole bytes can change places.
    let order = orderOf(positions.toSlice())
    if order.isEmpty() or not Audio.pcmSampleBits(sound.encoding)
    {
        return
    }

    for position in positions
    {
        sound.speakerMask |= position
    }

    sound.channelOrder = #move order
}

// Whether the elements of `other` stand beside those of `first`. A file can end between the last two.
private func isBeside(first, other: *const SoundPart)->bool
{
    let left    = unwrap first.track
    let right   = unwrap other.track
    let isAlike = first.sound.channels == 1 and
                  other.sound.channels == 1 and
                  first.sound.encoding == other.sound.encoding and
                  Audio.pcmSampleBits(first.sound.encoding) != 0 and
                  first.sound.sampleRate == other.sound.sampleRate and
                  left.origin == right.origin and
                  left.elements.count <= right.elements.count + 1 and
                  right.elements.count <= left.elements.count + 1
    if not isAlike
    {
        return false
    }

    for index in Math.min(left.elements.count, right.elements.count)
    {
        let element = left.elements[index]
        let beside  = right.elements[index]
        if element.unit != beside.unit or element.size != beside.size
        {
            return false
        }
    }

    return true
}

// Lists the parts that make one sound with the first one, that one included. Nothing says that two tracks without a
// label belong together, but the only two of one channel in a file do: `isPair`.
func membersOf(parts: [..] const SoundPart, isPair: bool)->Array!{u64}
{
    var result: #returntype
    result.add(0)
    let first = ref parts[0]
    if first.sound.channels != 1
    {
        return result
    }

    if not first.group.isEmpty()
    {
        for index in 1 until parts.count where parts[index].group.isSame(first.group) and isBeside(first, ref parts[index])
        {
            result.add(index)
        }

        return result
    }

    for other, index in parts where isPair and
                                    index != 0 and
                                    other.group.isEmpty() and
                                    first.track!.bodySid == other.track!.bodySid and
                                    first.track!.elements.count > 1 and
                                    isBeside(first, other)
    {
        result.add(index)
    }

    return result
}

// Lists the sound of the tracks `members` as the channels of one. `layout` puts them after each other.
func placeTogether(parts: [..] const SoundPart, members: [..] const u64, layout: *MpegPs.StreamLayout, sound: *TimedSound)
    where ends layout.extents
    where ends layout.marks
    where ends sound.anchors
    where ends sound.packets
    where ends sound.config
{
    const PieceFrames = 65_536_u64
    let sampleSize = cast(u64, Audio.pcmSampleBits(sound.encoding) / 8)
    let first      = unwrap parts[0].track
    let isPlaced   = isPlacedByUnit(first, sound)
    var positions: Array!{u32}
    var count      = first.elements.count
    for member in members
    {
        positions.add(parts[member].position)
        count = Math.min(count, parts[member].track!.elements.count)
    }

    // Tracks without a label stay in the order of the file.
    var order = orderOf(positions.toSlice())
    if order.isEmpty()
    {
        for index in members.count
        {
            order.add(cast(u8, index))
        }
    }
    else
    {
        for position in positions
        {
            sound.speakerMask |= position
        }
    }

    sound.config.add(cast(u8, sound.encoding))
    sound.encoding = .PcmPlanar
    sound.channels = cast(u32, members.count)
    for index in count
    {
        let element = first.elements[index]
        if isPlaced and element.unit < first.origin
        {
            continue
        }

        var seconds = isPlaced ? cast(f64, element.unit - first.origin) / first.rate.framesPerSecond() : sound.expected
        let frames  = element.size / sampleSize
        var done    = 0_u64
        while done < frames
        {
            let piece = Math.min(frames - done, PieceFrames)
            let start = layout.count
            for channel in order
            {
                let stored = parts[members[channel]].track!.elements[index].offset
                layout.append({offset: stored + done * sampleSize, size: piece * sampleSize})
            }

            sound.add({start, cast(u32, layout.count - start), cast(u32, piece)}, seconds)
            done    += piece
            seconds = sound.expected
        }
    }
}
