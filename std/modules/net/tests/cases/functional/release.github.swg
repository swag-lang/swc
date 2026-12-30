#global private

using Core

const Answer = #raw """

    {"url":"https://api.github.com/x","tag_name":"tool-1.10.0","html_url":"https://example.com/r","draft":false,
    "body":null,"author":{"login":"a","id":1},
    "assets":[{"name":"tool-linux.tar.gz","browser_download_url":"https://example.com/l","size":12,
    "digest":"sha256:000000000000000000000000000000000000000000000000000000000000000A","uploader":null},
    {"name":"tool-windows.zip","browser_download_url":"https://example.com/w","size":13,"digest":null}]}

    """

#test
{
    let release = expect parseGitHubRelease(Answer, "tool-")
    Swag.require(release.version == "1.10.0" and release.pageUrl == "https://example.com/r")
    Swag.require(release.notes.isEmpty() and release.assets.count == 2)
    Swag.require(release.assets[0].size == 12 and release.assets[0].sha256 == "000000000000000000000000000000000000000000000000000000000000000a")
    Swag.require(release.assets[1].sha256.isEmpty())

    let asset = unwrap findAsset(release, func(name) => Utf8.endsWith(name, ".zip"))
    Swag.require(asset.url == "https://example.com/w")
    Swag.require(findAsset(release, func(name) => name == "absent") == null)

    requireError(try parseGitHubRelease(Answer, "v"), Errors.InvalidFormatError)
    var failure: Swag.Error
    discard catch parseGitHubRelease("<html>", "") into failure
    Swag.require(not failure.isEmpty())
}
