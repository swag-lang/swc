#global #[Swag.StrictSafety]
#global private

using Swag

// A volume may have no name, which is an answer; a missing one is not.
#test
{
    let temp  = Env.getSpecialDirectory(.Temp)
    let label = expect Directory.volumeLabel(temp[until Path.rootLength(temp)])
    Swag.require(#os == Swag.TargetOs.Windows or label.isEmpty())

    var failure: Swag.Error
    discard catch Directory.volumeLabel(CoreTests.makeFilesystemTestPath("core_volume_label_missing")) into failure
    Swag.require(failure.value() != null)
}
