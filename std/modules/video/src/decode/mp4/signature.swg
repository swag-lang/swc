#global #[Swag.StrictSafety]
//! Format: ISO Base Media File Format (MP4/M4V/MOV) prefix recognition.
//! Supported: A complete file-type box and an in-prefix movie with a supported video track.
//! Role: This file identifies video tracks from the registry's bounded memory prefix.
#global namespace Mp4
#global internal

using Core, Core.Errors, Audio, Audio.Mp4

// Finds one child without inspecting unrelated box payloads.
func findSignatureChild(source: *ByteSource, parent: Box, kind: u32)->Box fail
    where ends source.window
{
    var result: #returntype
    if not parent.kind
    {
        return result
    }

    try source.seek(parent.data)
    while source.position() < parent.end
    {
        let box = try readBox(source, parent.end)
        if box.kind == kind
        {
            if result.kind
            {
                fail InvalidFormatError{}
            }

            result = box
        }

        try source.seek(box.end)
    }

    return result
}

private func hasVideoTrackSignature(source: *ByteSource, box: Box)->bool fail
{
    let media   = try findSignatureChild(source, box, MediaId)
    let handler = try findSignatureChild(source, media, HandlerId)
    if not handler.kind
    {
        return false
    }

    var track: Track
    try source.seek(handler.data)
    try track.parseHandler(source, handler.end)
    if track.handler != VideoHandlerId
    {
        return false
    }

    let trackHeader = try findSignatureChild(source, box, TrackHeaderId)
    let mediaHeader = try findSignatureChild(source, media, MediaHeaderId)
    let info        = try findSignatureChild(source, media, MediaInfoId)
    let table       = try findSignatureChild(source, info, SampleTableId)
    let description = try findSignatureChild(source, table, SampleDescriptionId)
    if not trackHeader.kind or not mediaHeader.kind or not description.kind or info.data < handler.data
    {
        return false
    }

    try source.seek(trackHeader.data)
    try track.parseTrackHeader(source, trackHeader.end)
    try source.seek(mediaHeader.data)
    try track.parseMediaHeader(source, mediaHeader.end)

    // The full decoder uses the first sample description. Without sample tables the signature
    // is unambiguous only when that single visual entry accounts for the complete box.
    const VisualSampleEntrySize = 78_u64
    if not track.id or description.end - description.data < FullBoxSize + 4
    {
        return false
    }

    try source.seek(description.data)
    if (try source.readBigEndian!{u32}()) != 0 or (try source.readBigEndian!{u32}()) != 1
    {
        return false
    }

    let entry = try readBox(source, description.end)
    if entry.end != description.end or entry.end - entry.data < VisualSampleEntrySize
    {
        return false
    }

    try source.seek(description.data)
    try track.parseSampleDescription(source, description.end)
    const AvcConfigurationSize  = 7_u64
    const HevcConfigurationSize = 23_u64
    const VpConfigurationSize   = 12_u64
    const Av1ConfigurationSize  = 4_u64
    const Vc1ConfigurationSize  = 7_u64
    return track.isJpeg or
           track.isMpeg2 or
           track.isMpeg4 or
           track.isProRes or
           track.isDnxhd or
           (track.isAvc and
            track.videoConfig.count >= AvcConfigurationSize and
            track.videoConfig[0] == 1) or
           (track.isHevc and
            track.videoConfig.count >= HevcConfigurationSize and
            track.videoConfig[0] == 1) or
           (track.isVp9 and
            track.videoConfig.count >= VpConfigurationSize and
            track.videoConfig[0] == 1) or
           (track.isAv1 and
            track.videoConfig.count >= Av1ConfigurationSize and
            track.videoConfig[0] == 0x81) or
           (track.isVc1 and
            track.videoConfig.count >= Vc1ConfigurationSize)
}

private func hasMovieSignature(source: *ByteSource, movie: Box)->bool fail
{
    var found = false
    while source.position() < movie.end
    {
        let box = try readBox(source, movie.end)
        if box.kind == TrackId and try hasVideoTrackSignature(source, box)
        {
            found = true
        }

        try source.seek(box.end)
    }

    return found
}

private func hasVideoSignature(bytes: [..] const u8)->bool fail
{
    if bytes.count < 16 or not Utf8.startsWith(bytes[4 to], "ftyp")
    {
        return false
    }

    var source     = ByteSource.openMemory(bytes)
    let fileType   = try readBox(ref source, bytes.count)
    let brandBytes = fileType.end - fileType.data
    if brandBytes < 8 or brandBytes % 4 or Heif.hasAvifBrand(bytes) or Heif.hasHeifBrand(bytes)
    {
        return false
    }

    try source.seek(fileType.end)
    while source.position() < bytes.count
    {
        let start = source.position()
        let box   = try readBox(ref source, bytes.count)
        if box.kind == MovieId
        {
            // A size of zero means "through end of file". The prefix alone cannot establish
            // that an open-ended movie is complete.
            if not (bytes[start] or bytes[start + 1] or bytes[start + 2] or bytes[start + 3])
            {
                return false
            }

            return try hasMovieSignature(ref source, box)
        }

        try source.seek(box.end)
    }

    return false
}

impl IVideoSignatureProbe for Decoder
{
    mtd impl matchesSignature(bytes: [..] const u8)->bool => catch hasVideoSignature(bytes) orelse false
}

impl IVideoContainerProbe for Decoder
{
    // The movie often lies past the prefix, after the media data or beside long sample tables.
    // QuickTime files need no file type, and may start with either after some free space.
    mtd impl matchesContainer(bytes: [..] const u8)->bool
    {
        var offset = 0_u64
        while bytes.count - offset >= 12
        {
            let size = cast(u64, Math.make32(bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3]))
            let kind = Math.make32(bytes[offset + 4], bytes[offset + 5], bytes[offset + 6], bytes[offset + 7])
            if kind == FileTypeId
            {
                return true
            }

            if kind == MovieId or kind == MediaDataId
            {
                return size <= 1 or size >= BoxHeaderSize
            }

            if (kind != ParsedFreeBoxId and kind != WideBoxId) or
               size < BoxHeaderSize or
               size > bytes.count - offset
            {
                return false
            }

            offset += size
        }

        return false
    }
}
