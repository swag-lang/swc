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

#test
{
    Swag.require((expect compareVersions("1.10.0", "1.9.9")) > 0)
    Swag.require((expect compareVersions("0.1.1200", "0.1.1201")) < 0)
    Swag.require((expect compareVersions("1.4", "1.4.0")) == 0)
    Swag.require((expect compareVersions("2", "1.999")) > 0)
    for wrong in ["", "1.", ".1", "1..2", "v1", "1.0-rc1", "99999999999999999999"]
    {
        requireError(try compareVersions(wrong, "1"), Errors.InvalidFormatError)
    }
}

// Any function can be a source, and any scheme can order the versions.
#test
{
    let source = func||()->Release fail
    {
        var release: Release
        release.version = "2024b"
        return release
    }

    let textual = func(left: string, right: string)->s32 fail
    {
        return left == right ? 0 : 1
    }

    Swag.require((expect checkForUpdate(source, "2024a", textual)).isNewer)
    Swag.require(not (expect checkForUpdate(source, "2024b", textual)).isNewer)
    requireError(try checkForUpdate(source, "2024a"), Errors.InvalidFormatError)
}
