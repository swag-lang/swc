#global #[Swag.StrictSafety]
#global public

using Core, Core.Errors

// Finds out whether a newer release of a program is published.
//
// A program describes where its releases are and which version it is. Nothing is contacted until
// it asks. A [[Net.ReleaseSource]] can be any function: a private server, a file, or
// [[Net.latestGitHubRelease]] for the releases of a GitHub repository.

// One file published with a release.
struct ReleaseAsset
{
    public
    {
        name:   String     // File name.
        url:    String     // Where to download it.
        size:   u64        // Bytes, or zero when the source does not say.
        sha256: String     // Lowercase hexadecimal digest, or empty when the source gives none.
    }
}

// One published release.
struct Release
{
    public
    {
        version: String     // Version alone, such as `1.4.2`.
        pageUrl: String     // Page that presents the release, or empty.
        notes:   String     // Text of the release, or empty.
        assets:  Array!{ReleaseAsset}     // Published files.
    }
}

// Returns the latest release, from wherever the program publishes its own.
alias ReleaseSource = func||()->Release fail

// Orders two versions: negative when `left` is older, zero when equal, positive when newer.
alias VersionCompare = func||(left: string, right: string)->s32 fail

// What [[Net.checkForUpdate]] found.
struct UpdateStatus
{
    public
    {
        isNewer: bool        // The release is newer than the installed version.
        release: Release     // The latest release, newer or not.
    }
}

// Asks `source` for the latest release and compares it with the `installed` version.
//
// `compare` replaces [[Net.compareVersions]] for another version scheme. Network and format
// failures are those of `source`. The call blocks: run it away from a user interface thread.
//
// ```swag
// let source = func||()->Net.Release fail
// {
//     return try Net.latestGitHubRelease({owner: "someone", repository: "tool", tagPrefix: "v"})
// }
//
// let status = try Net.checkForUpdate(source, "1.4.2")
// if status.isNewer
// {
//     Console.println(status.release.pageUrl)
// }
// ```
func checkForUpdate(source: ReleaseSource, installed: string, compare: maybe VersionCompare = null)->UpdateStatus fail
{
    var release = try source()
    var order: s32
    if compare
    {
        order = try compare(release.version.toString(), installed)
    }
    else
    {
        order = try compareVersions(release.version.toString(), installed)
    }

    return {order > 0, #move release}
}

// Compares two versions written as decimal numbers separated by dots.
//
// A missing number is zero, so `1.4` equals `1.4.0`. Anything else fails with
// [[Core.Errors.InvalidFormatError]].
func compareVersions(left: string, right: string)->s32 fail
{
    var leftAt  = 0_u64
    var rightAt = 0_u64
    var order: s32
    while leftAt <= left.count or rightAt <= right.count
    {
        let a = try versionNumber(left, ref leftAt)
        let b = try versionNumber(right, ref rightAt)
        if not order and a != b
        {
            order = a < b ? -1 : 1
        }
    }

    return order
}

// Returns the first file of `release` whose name `accepts`, or null.
func findAsset(release: *const Release, accepts: func||(name: string)->bool)->maybe *const ReleaseAsset
    where result from release
{
    for ref asset in release.assets
    {
        if accepts(asset.name.toString())
        {
            return asset
        }
    }

    return null
}

// Reads the number at `at` and steps over the dot that follows it. Past the end, it is zero.
private func versionNumber(version: string, at: *u64)->u64 fail
{
    var index = deref at
    if index > version.count
    {
        return 0
    }

    var result = 0_u64
    let start  = index
    while index < version.count and version[index] != '.'
    {
        let digit = version[index]
        if digit < '0' or digit > '9' or result > (Swag.U64.Max - (digit - '0')) / 10
        {
            fail InvalidFormatError{"a version is made of numbers separated by dots"}
        }

        result = result * 10 + (digit - '0')
        index  += 1
    }

    if index == start
    {
        fail InvalidFormatError{"a version is made of numbers separated by dots"}
    }

    deref at = index + 1
    return result
}
