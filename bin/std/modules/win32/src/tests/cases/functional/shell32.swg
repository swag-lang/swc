#global if #command == Swag.CompilerCommand.Test and #os == Swag.TargetOs.Windows
#global private

using Swag

// The checked wrapper preserves HRESULT failures and writes the caller's output structure.
#test
{
    var info: SHSTOCKICONINFO
    var badSizeOutcome: Swag.Error
    catch SHGetStockIconInfo(.SIID_FOLDER, SHGSI_ICONLOCATION, ref info) into badSizeOutcome
    let badSize = badSizeOutcome.value()
    Swag.require((badSize is SystemError))
    Swag.require(assume cast (*SystemError, badSize).errorID == 0x80070057_u32)

    info.cbSize = #sizeof(SHSTOCKICONINFO)
    expect SHGetStockIconInfo(.SIID_FOLDER, SHGSI_ICON | SHGSI_SMALLICON, ref info)
    Swag.require(info.hIcon != null)
    defer catch DestroyIcon(info.hIcon)
    Swag.require(info.szPath[0] != 0)
}
