#global #[Swag.StrictSafety]
#global private

using Core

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
