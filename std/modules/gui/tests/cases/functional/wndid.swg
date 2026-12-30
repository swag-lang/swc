#global #[Swag.StrictSafety]
#global private

using Swag, Core

// The dialog command identifiers keep their published spelling.
#test
{
    Swag.require(Dialog.BtnOk == "gui.dialog.btnOk")
    Swag.require(Dialog.BtnCancel == "gui.dialog.btnCancel")
}
