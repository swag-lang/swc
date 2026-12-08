#global public
#global namespace Path

using Swag

// Compile-time lexical policy for the selected target. Filesystem access remains a host concern;
// every operation below is a string algorithm governed by these values.
private const TargetHasWindowsPathSyntax = WINDOWS
private const TargetPathCaseSensitive    = not WINDOWS
private const ExtendedVolumeGuidPrefix = #raw "\\?\Volume{"
private const ExtendedVolumeGuidLength = 36_u64

const DirectorySeparator    = '/'_u8     // Preferred directory separator.
const AltDirectorySeparator = WINDOWS ? '\\'_u8 : 0_u8     // Accepted alternate separator, or zero when none exists.
const VolumeSeparator       = WINDOWS ? ':'_u8 : 0_u8      // Volume separator, or zero when paths have no volume prefix.

// Returns whether `c` is the preferred or the alternate directory separator.
#[Inline, ConstExpr]
func isDirectorySeparator(c: u8)->bool
{
    return c == DirectorySeparator or AltDirectorySeparator != 0 and c == AltDirectorySeparator
}

private func isHexDigit(c: u8)->bool => (c >= '0' and c <= '9') or
                                        (c >= 'A' and c <= 'F') or
                                        (c >= 'a' and c <= 'f')

// Returns the root length of a Windows volume-GUID path, or zero if it does not have that form.
internal func extendedVolumeGuidRootLength(path: string)->u32
{
    let prefixLength = ExtendedVolumeGuidPrefix.count
    let rootLength   = prefixLength + ExtendedVolumeGuidLength + 2
    if path.count < rootLength or not Path.equals(path[until prefixLength], ExtendedVolumeGuidPrefix)
    {
        return 0
    }

    for index in ExtendedVolumeGuidLength
    {
        let c = path[prefixLength + index]
        if index == 8 or index == 13 or index == 18 or index == 23
        {
            if c != '-'
            {
                return 0
            }
        }
        else if not isHexDigit(c)
        {
            return 0
        }
    }

    let suffix = prefixLength + ExtendedVolumeGuidLength
    if path[suffix] != '}' or path[suffix + 1] != '\\'
    {
        return 0
    }

    return cast(u32, rootLength)
}

// Returns whether `c` ends the directory part of a path: a directory separator or the volume separator.
#[Inline, ConstExpr]
private func endsDirectoryPart(c: u8)->bool
{
    return isDirectorySeparator(c) or VolumeSeparator != 0 and c == VolumeSeparator
}

// Returns whether `path` is a lexically valid path on the selected target.
//
// Windows paths reject components whose trailing dots or spaces are normalized, and reserved DOS device names.
//
// Verbatim `\\?\` paths preserve trailing dots and spaces.
func isValidPathName(path: string)->bool
{
    if path.count == 0
    {
        return false
    }

    let extendedSyntax = TargetHasWindowsPathSyntax and
                         path.count >= 4 and
                         path[0] == '\\' and
                         path[1] == '\\' and
                         path[2] == '?' and
                         path[3] == '\\'
    if TargetHasWindowsPathSyntax and
       path.count >= ExtendedVolumeGuidPrefix.count and
       Path.equals(path[until ExtendedVolumeGuidPrefix.count], ExtendedVolumeGuidPrefix) and
       not extendedVolumeGuidRootLength(path)
    {
        return false
    }

    for c, index in path
    {
        if c == 0
        {
            return false
        }

        if not TargetHasWindowsPathSyntax
        {
            continue
        }

        if c < 32 or c == '"' or c == '<' or c == '>' or c == '|' or c == '*'
        {
            return false
        }

        if c == '?' and (not extendedSyntax or index != 2)
        {
            return false
        }
    }

    if TargetHasWindowsPathSyntax
    {
        var segmentBegin = 0_u64
        for index in path.count
        {
            if not isDirectorySeparator(path[index]) and index != path.count - 1
            {
                continue
            }

            let segmentEnd = isDirectorySeparator(path[index]) ? index : index + 1
            let segment    = path[segmentBegin until segmentEnd]
            if segment.count and segment != "." and segment != ".."
            {
                let hasNormalizedSuffix = segment[segment.count - 1] == '.' or segment[segment.count - 1] == ' '
                if (hasNormalizedSuffix and not extendedSyntax) or isReservedWindowsDeviceName(segment)
                {
                    return false
                }
            }

            segmentBegin = index + 1
        }
    }

    return true
}

// Returns whether `path` is a lexically valid single file name on the selected target.
//
// Dot segments are rejected everywhere; Windows names ending in a dot or space and reserved
// DOS device names are rejected because the host normalizes or redirects those names.
func isValidFileName(path: string)->bool
{
    if path.count == 0
    {
        return false
    }

    if path == "." or path == ".."
    {
        return false
    }

    for c in path
    {
        if c == 0 or isDirectorySeparator(c)
        {
            return false
        }

        if TargetHasWindowsPathSyntax and
           (c < 32 or
            c == '"' or
            c == '<' or
            c == '>' or
            c == '|' or
            c == ':' or
            c == '*' or
            c == '?')
        {
            return false
        }
    }

    if TargetHasWindowsPathSyntax and (path[path.count - 1] == '.' or path[path.count - 1] == ' ')
    {
        return false
    }

    if TargetHasWindowsPathSyntax and isReservedWindowsDeviceName(path)
    {
        return false
    }

    return true
}

// Returns the length of the root prefix under the selected target's lexical policy.
func rootLength(path: string)->u32
{
    if path.count == 0
    {
        return 0
    }

    if not TargetHasWindowsPathSyntax
    {
        return isDirectorySeparator(path[0]) ? 1 : 0
    }

    func startsWithOrdinal(source, value: string)->bool
    {
        if source.count < value.count
        {
            return false
        }

        for i in value.count where value[i] != source[i]
        {
            return false
        }

        return true
    }

    var index                 = 0_u32
    var volumeSeparatorLength = 2_u32
    var uncRootLength         = 2_u32
    let pathLength            = path.count

    const ExtendedPathPrefix = #raw "\\?\"
    const UncExtendedPathPrefix = #raw "\\?\UNC\"

    let extendedSyntax     = startsWithOrdinal(path, ExtendedPathPrefix)
    let extendedUncSyntax  = startsWithOrdinal(path, UncExtendedPathPrefix)
    let extendedVolumeRoot = extendedSyntax and not extendedUncSyntax ? extendedVolumeGuidRootLength(path) : 0
    if extendedVolumeRoot
    {
        return extendedVolumeRoot
    }

    if extendedSyntax
    {
        if extendedUncSyntax
        {
            uncRootLength = UncExtendedPathPrefix.count
        }
        else
        {
            volumeSeparatorLength += ExtendedPathPrefix.count
        }
    }

    // A UNC root includes the server and share names.
    if (not extendedSyntax or extendedUncSyntax) and isDirectorySeparator(path[0])
    {
        index = 1
        if extendedUncSyntax or pathLength > 1 and isDirectorySeparator(path[1])
        {
            index = uncRootLength
            var separatorCount = 2
            while index < pathLength
            {
                if isDirectorySeparator(path[index])
                {
                    separatorCount -= 1
                    if not separatorCount
                    {
                        index += 1
                        break
                    }
                }

                index += 1
            }
        }
    }
    else if pathLength >= volumeSeparatorLength and path[volumeSeparatorLength - 1] == VolumeSeparator
    {
        index = volumeSeparatorLength
        if pathLength >= volumeSeparatorLength + 1 and isDirectorySeparator(path[volumeSeparatorLength])
        {
            index += 1
        }
    }

    return index
}

// Returns the root prefix of `path`, or null when the path is relative.
#[ConstExpr]
func rootName(path: maybe string)->maybe string
{
    if path == null
    {
        return null
    }

    Swag.assert(isValidPathName(path))

    let length = rootLength(path)
    if not length
    {
        return null
    }

    return path[until length]
}

// Returns whether `path` starts with a directory separator or a volume prefix such as `C:`.
#[ConstExpr]
func isRooted(path: maybe string)->bool
{
    if path == null
    {
        return false
    }

    Swag.assert(isValidPathName(path))

    if path.count >= 1 and isDirectorySeparator(path[0])
    {
        return true
    }

    return VolumeSeparator != 0 and path.count >= 2 and path[1] == VolumeSeparator
}

// Returns the directory part of `path`, or null when the path names no directory.
//
// A root has no directory part of its own, but it is the directory part of what sits directly
// under it: `directoryName("C:/file")` is `C:/` and `directoryName("/file")` is `/`, while
// `directoryName("C:/")` is null.
#[ConstExpr]
func directoryName(path: maybe string)->maybe string
{
    if path == null
    {
        return null
    }

    Swag.assert(isValidPathName(path))

    let root = rootLength(path)
    for index in reversed(path.count) where index >= root and isDirectorySeparator(path[index])
    {
        return path[until index]
    }

    return root != 0 and root < path.count ? path[until root] : null
}

// Returns the file name part of `path`, or null when the path ends with a separator.
#[ConstExpr]
func fileName(path: maybe string)->maybe string
{
    if path == null
    {
        return null
    }

    Swag.assert(isValidPathName(path))

    for index in reversed(path.count) where endsDirectoryPart(path[index])
    {
        if index == path.count - 1
        {
            return null
        }

        return path[index + 1 to]
    }

    return path
}

// Returns the file name part of `path` without its extension, or null when the path ends with a separator.
#[ConstExpr]
func fileNameWithoutExtension(path: maybe string)->maybe string
{
    if path == null
    {
        return null
    }

    Swag.assert(isValidPathName(path))

    var extensionStart = path.count
    for index in reversed(path.count)
    {
        let c = path[index]
        if c == '.' and extensionStart == path.count
        {
            extensionStart = index
        }
        else if endsDirectoryPart(c)
        {
            if index == path.count - 1
            {
                return null
            }

            return path[index + 1 until extensionStart]
        }
    }

    return path[until extensionStart]
}

// Returns the extension of the file name part of `path`, including its '.' character.
//
// Returns null when the file name has no extension.
#[ConstExpr]
func extension(path: maybe string)->maybe string
{
    if path == null
    {
        return null
    }

    Swag.assert(isValidPathName(path))

    for index in reversed(path.count)
    {
        let c = path[index]
        if c == '.'
        {
            return path[index to]
        }

        if endsDirectoryPart(c)
        {
            break
        }
    }

    return null
}

// Returns the file name extension in Unicode lowercase, including the '.' character.
//
// Returns an empty string if no extension was found.
func lowercaseExtension(path: maybe string)->String => String.toLower(extension(path), .Unicode)

// Returns whether the path has `expectedExtension` under the target's case policy.
func hasExtension(path, expectedExtension: string)->bool
{
    if TargetPathCaseSensitive
    {
        return extension(path) == expectedExtension
    }

    return equals(extension(path) orelse "", expectedExtension)
}

// Returns whether the file name part of `path` has an extension.
#[ConstExpr]
func hasExtension(path: maybe string)->bool => extension(path) != null

// Joins path segments, inserting a directory separator after a segment that does not end with one.
//
// Null and empty segments are skipped.
func combine(parts: maybe string...)->String
{
    var result: #returntype
    for one in parts
    {
        let part = one orelse ""
        if part.count == 0
        {
            continue
        }

        if not result.isEmpty() and not isDirectorySeparator(result.back())
        {
            result += DirectorySeparator
        }

        result += part
    }

    return result
}

// Returns whether two paths are equal under the selected target's case policy.
//
// Case-insensitive targets compare Unicode simple-uppercase values without normalizing paths.
// Malformed UTF-8 is compared byte-for-byte.
func equals(path1, path2: string)->bool
{
    if TargetPathCaseSensitive
    {
        return path1 == path2
    }

    if path1 == path2
    {
        return true
    }

    var offset1, offset2 = 0_u64
    while offset1 < path1.count and offset2 < path2.count
    {
        let first         = Utf8.decodeRune(Swag.makeSlice(path1.buffer + offset1, path1.count - offset1))
        let second        = Utf8.decodeRune(Swag.makeSlice(path2.buffer + offset2, path2.count - offset2))
        let firstInvalid  = first.c == Utf8.RuneError and first.eat == 1
        let secondInvalid = second.c == Utf8.RuneError and second.eat == 1
        if firstInvalid or secondInvalid
        {
            // Invalid UTF-8 has no Unicode case mapping; compare those bytes exactly and
            // continue so valid characters on either side still use the target case policy.
            let sameByte = path1[offset1] == path2[offset2]
            if not firstInvalid or not secondInvalid or not sameByte
            {
                return false
            }
        }
        else if first.c != second.c and Unicode.toUpper(first.c) != Unicode.toUpper(second.c)
        {
            return false
        }

        offset1 += first.eat
        offset2 += second.eat
    }

    return offset1 == path1.count and offset2 == path2.count
}

// Replaces the target's alternate separator with its preferred separator, except in verbatim Windows paths.
func normalize(path: *String)
{
    if TargetHasWindowsPathSyntax and
       path.count >= 4 and
       path[0] == '\\' and
       path[1] == '\\' and
       path[2] == '?' and
       path[3] == '\\'
    {
        return
    }

    if AltDirectorySeparator
    {
        path.replace(cast(rune, AltDirectorySeparator), "/")
    }
}

// Returns whether a Windows path component aliases a reserved DOS device name.
private func isReservedWindowsDeviceName(name: string)->bool
{
    var stemEnd = name.count
    for index in name.count where name[index] == '.' or name[index] == ':'
    {
        stemEnd = index
        break
    }

    while stemEnd and (name[stemEnd - 1] == '.' or name[stemEnd - 1] == ' ')
    {
        stemEnd -= 1
    }

    let stem = name[until stemEnd]

    if Path.equals(stem, "CON") or
       Path.equals(stem, "PRN") or
       Path.equals(stem, "AUX") or
       Path.equals(stem, "NUL") or
       Path.equals(stem, "CONIN$") or
       Path.equals(stem, "CONOUT$") or
       Path.equals(stem, "CLOCK$")
    {
        return true
    }

    if stem.count == 4
    {
        let device = stem[until 3]
        let digit  = stem[3]
        if (Path.equals(device, "COM") or Path.equals(device, "LPT")) and
           digit >= '1' and
           digit <= '9'
        {
            return true
        }
    }

    return Path.equals(stem, "COM\u00B9") or
           Path.equals(stem, "COM\u00B2") or
           Path.equals(stem, "COM\u00B3") or
           Path.equals(stem, "LPT\u00B9") or
           Path.equals(stem, "LPT\u00B2") or
           Path.equals(stem, "LPT\u00B3")
}
