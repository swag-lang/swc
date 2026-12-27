#global #[Swag.StrictSafety]
#global public

using Core, Core.Errors

// Where the releases of a program are published on GitHub.
struct GitHubReleases
{
    public
    {
        owner:      string     // Account or organization.
        repository: string     // Repository name.
        tagPrefix:  string     // Text before the version in a tag, such as `v`.
        apiUrl:     string = "https://api.github.com"     // Base of the REST API, for GitHub Enterprise or a mirror.
        timeoutMs:  u32    = 15_000     // Timeout of the request, see [[Net.Http.get]].
    }
}

// The members of the answer of GitHub that are read. Their names are those of its API.
private struct GitHubAsset
{
    name:   String
    browser_download_url: String
    size:   u64
    digest: String
}

private struct GitHubRelease
{
    tag_name: String
    html_url: String
    body:     String
    assets:   Array!{GitHubAsset}
}

// Returns the latest release of a repository, drafts and prereleases excluded.
//
// Fails with [[Net.NetworkError]] when GitHub cannot be reached or does not answer 200, its code
// being the HTTP status. GitHub limits anonymous requests per address: check seldom.
func latestGitHubRelease(releases: GitHubReleases)->Release fail
    where ends any Array!{Serialization.UnknownField}
{
    if not releases.owner.count or not releases.repository.count
    {
        fail BadParameterError{"a GitHub release source needs an owner and a repository"}
    }

    let url = Format.toString("%/repos/%/%/releases/latest", releases.apiUrl, releases.owner, releases.repository)
    var options: Http.RequestOptions
    options.timeoutMs    = releases.timeoutMs
    options.maxRedirects = 3
    options.decompress   = true
    options.headers.add({name: "Accept", value: "application/vnd.github+json"})

    var client: Http.Client
    let answer = try client.request(url.toString(), options: options)
    if answer.response.status != 200
    {
        fail NetworkError{"the release request was refused", code: cast(s32, answer.response.status)}
    }

    // The prefix can be a text of a document that this one replaces.
    let prefix = String.from(releases.tagPrefix)
    return try parseGitHubRelease(cast(string, answer.response.body.toSlice()), prefix.toString())
}

// Reads the release that the GitHub REST API describes in `json`.
//
// The tag must start with `tagPrefix`, which is removed to give the version.
func parseGitHubRelease(json: string, tagPrefix: string = "")->Release fail
    where ends any Array!{Serialization.UnknownField}
{
    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    let found  = try decoder.readAll!{GitHubRelease}(cast([..] const u8, json))
    defer Memory.delete(found)

    let tag = found.tag_name.toString()
    if not Utf8.startsWith(tag, tagPrefix) or tag.count == tagPrefix.count
    {
        fail InvalidFormatError{"the release tag does not start with the expected prefix"}
    }

    var result: #returntype
    result.version = tag[tagPrefix.count to]
    result.pageUrl = found.html_url
    result.notes   = found.body
    for ref asset in found.assets
    {
        var added: ReleaseAsset
        added.name = asset.name
        added.url  = asset.browser_download_url
        added.size = asset.size

        let digest = asset.digest.toString()
        if Utf8.startsWith(digest, "sha256:") and digest.count == "sha256:".count + 64
        {
            added.sha256 = digest["sha256:".count to]
            added.sha256.makeLower(.Unicode)
        }

        result.assets.add(#move added)
    }

    return result
}
