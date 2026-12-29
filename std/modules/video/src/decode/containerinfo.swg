//! Format: Format-neutral description of what a container holds beside its pictures.
//! Supported: Identity, language, title and flags of every track, chapters, and attached files.
//! Not supported: This file does not parse a concrete container format.
//! Role: This file owns the descriptions a reader publishes, and the bounds every container keeps them within.
//
#global #[Swag.StrictSafety]
#global public

using Core, Core.Errors, Swag

// What a track of a container carries.
enum TrackKind
{
    Other        // Data that is neither shown nor played, such as a chapter list or a time code.
    Picture      // Moving or still pictures.
    Sound        // Sound.
    Subtitle     // Text or pictures of subtitles.
}

// Tells why this module does not play a track.
enum TrackObstacle
{
    None           // The track plays.
    Codec          // No decoder of this module reads its codec, or the variant of it that the container names.
    Setup          // The container leaves out the setup data that the decoder needs.
    Packing        // The container compresses or encrypts the packets in a way this module does not undo.
    Protection     // The packets are encrypted.
    Disabled       // The container turns the track off.
    Unselected     // The reader plays another picture track of the file.
    Data           // The packets hold nothing to play, or cannot be read from this source.
}

// Describes one track the way its container declares it, whether this module can decode it or not.
struct TrackInfo
{
    public
    {
        id:        u64           // Identity kept by the container: `TrackUID` in Matroska, `track_ID` in ISO-BMFF, or zero.
        kind:      TrackKind     // What the track carries.
        codecId:   String        // Codec identifier as the container spells it, or empty.
        title:     String        // Title given to the track, or empty.
        language:  String        // ISO 639-2 code or BCP 47 tag, or empty when unspecified.
        isDefault: bool          // The track is meant to be selected when the viewer states no preference.
        isForced:  bool          // The track holds subtitles to show even when the viewer asked for none.

        // This module decodes the codec the track declares. No packet was read to tell, so a damaged
        // stream or a rarer coding tool can still fail.
        isPlayable: bool

        // Why the track is not playable. A caller tells it to its user next to `codecId`.
        obstacle: TrackObstacle
    }
}

internal impl TrackInfo
{
    // States what keeps the track from playing, if anything does.
    mtd setObstacle(obstacle: TrackObstacle)
    {
        .obstacle   = obstacle
        .isPlayable = obstacle == .None
    }
}

// Describes one chapter on the media timeline.
//
// Chapters are listed in the order the container stores them, each one followed by the chapters
// nested in it.
struct ChapterInfo
{
    public
    {
        id:           u64        // Identity kept by the container, or zero when it keeps none.
        edition:      u32        // Zero-based chapter list this chapter belongs to; zero is the default list.
        depth:        u32        // Number of chapters this one is nested in.
        startSeconds: f64        // Inclusive start.
        endSeconds:   f64        // Exclusive end. Equals the start when the container gives no way to know it.
        title:        String     // First title given to the chapter, or empty.
        language:     String     // Language of `title`, or empty when unspecified.
        isHidden:     bool       // The chapter is not meant to be listed.
        isEnabled:    bool       // The chapter is meant to be played.

        // Its list states an order of play: the enabled chapters of the first level play as listed, and the
        // rest of the file does not. The reader presents the default list that way unless
        // [[Video.Reader.open]] was asked for the stored order.
        isOrdered: bool

        // The chapter plays another file, which this reader does not open. It is listed where it would
        // play, and lasts no time.
        isElsewhere: bool
    }
}

// Describes one file attached to a container, such as a font or a cover.
struct AttachmentInfo
{
    public
    {
        id:          u64        // Identity kept by the container, or zero.
        name:        String     // File name as stored. It is untrusted text, not a path to write to.
        mediaType:   String     // Declared media type, such as `font/ttf`.
        description: String     // Description, or empty.
        sizeBytes:   u64        // Size of the content.
    }

    internal offset: u64     // Where the content starts in the source.
}

// Bounds for the descriptions of one file, whatever its size.
internal const MaxContainerTextBytes = 4_096_u64
internal const MaxDescribedTracks    = 1_024_u64
internal const MaxChapters           = 4_096_u64
internal const MaxChapterDepth       = 16_u32
internal const MaxAttachments        = 1_024_u64

// Everything a container describes beside its media, filled once when the stream opens.
//
// A playable track declared past [[MaxDescribedTracks]] keeps an entry number that names nothing.
internal struct ContainerInfo
{
    tracks:                Array!{TrackInfo}
    soundTracks:           Array!{u32}     // Entry of `tracks` behind each playable sound track, in reader order.
    subtitleTracks:        Array!{u32}     // Entry of `tracks` behind each playable subtitle track, in reader order.
    pictureSubtitleTracks: Array!{u32}     // The same for each subtitle track that holds pictures.
    chapters:              Array!{ChapterInfo}
    attachments:           Array!{AttachmentInfo}
}

internal impl ContainerInfo
{
    // Moves the chapters to a timeline that starts at `origin`.
    mtd shiftChapters(origin: f64)
    {
        for ref chapter in .chapters
        {
            chapter.startSeconds = Math.max(chapter.startSeconds - origin, 0)
            chapter.endSeconds   = Math.max(chapter.endSeconds - origin, 0)
        }
    }

    // Gives an end to the chapters whose container states only where they start.
    //
    // Such a chapter, stored with a negative end, lasts until the next one of its level, or as long
    // as the chapter around it or the media, which ends at `mediaEnd`.
    mtd closeChapters(mediaEnd: f64)
    {
        // Backwards, the next chapter of a level is met first. The end of the chapter around it is
        // not known yet, so a last chapter stays open for the forward pass.
        var following: [MaxChapterDepth] f64
        for ref start in following
        {
            deref start = Swag.F64.Inf
        }

        for index in reversed(.chapters.count)
        {
            let chapter   = ref .chapters[index]
            let isLast    = index + 1 == .chapters.count or .chapters[index + 1].edition != chapter.edition
            let firstOpen = isLast ? 0_u64 : cast(u64, chapter.depth) + 1
            for depth in firstOpen until following.count
            {
                following[depth] = Swag.F64.Inf
            }

            // Its times would be those of another file.
            if chapter.isElsewhere
            {
                continue
            }

            if chapter.endSeconds < 0
            {
                chapter.endSeconds = following[chapter.depth]
            }

            following[chapter.depth] = chapter.startSeconds
        }

        var enclosing, reached: [MaxChapterDepth + 1] f64
        var edition: u32
        enclosing[0] = mediaEnd
        for ref chapter in .chapters
        {
            if chapter.edition != edition
            {
                edition    = chapter.edition
                reached[0] = 0
            }

            if chapter.isElsewhere
            {
                chapter.startSeconds = reached[chapter.depth]
                chapter.endSeconds   = reached[chapter.depth]
            }

            if chapter.endSeconds == Swag.F64.Inf
            {
                chapter.endSeconds = enclosing[chapter.depth]
            }

            chapter.endSeconds           = Math.max(chapter.endSeconds, chapter.startSeconds)
            enclosing[chapter.depth + 1] = chapter.endSeconds
            reached[chapter.depth]       = chapter.endSeconds
            reached[chapter.depth + 1]   = chapter.startSeconds
        }
    }
}

// Decodes container text as UTF-8, cut to a bounded length at a character boundary.
internal func containerText(bytes: [..] const u8)->String
{
    if bytes.count <= MaxContainerTextBytes
    {
        return Text.decode(bytes, .Utf8)
    }

    var end = MaxContainerTextBytes
    while end and (bytes[end] & 0xC0) == 0x80
    {
        end -= 1
    }

    return Text.decode(bytes[until end], .Utf8)
}

// Internal capability for a container that describes its tracks, chapters and attachments.
internal interface IContainerInfoDecoder
{
    // Returns what the container described when the stream opened.
    mtd const containerInfo()->*const ContainerInfo
}
