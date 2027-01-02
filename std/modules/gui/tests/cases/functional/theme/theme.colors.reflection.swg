#global private

using Swag, Core, Pixel

// Voltage acts. On Encre the primary action is a Voltage block carrying ink, and the focus ring and
// the caret are Voltage; on Papier the same button is turned over, ink carrying paper, and the
// ring and the caret are ink. Voltage is never written on paper.
#test
{
    var encre, papier: ThemeColors
    encre.setDark()
    papier.setLight()

    Swag.require(encre.btnPush_StrongBk == Voltage and encre.btnPush_StrongText == encre.ground)
    Swag.require(encre.btnPushDefault_Bk == Voltage)
    Swag.require(encre.focusRing == Voltage and encre.caret == Voltage and encre.edit_FocusBorder == Voltage)
    Swag.require(encre.searchMatch_Bk.a < 255 and encre.searchMatch_Bk.withAlpha(255) == Voltage)
    Swag.require(encre.searchMatch_Border == Voltage)

    Swag.require(papier.btnPush_StrongBk == papier.text and papier.btnPush_StrongText == papier.ground)
    Swag.require(papier.focusRing == papier.text and
                 papier.caret == papier.text and
                 papier.edit_FocusBorder == papier.text)
    Swag.require(papier.searchMatch_Bk.withAlpha(255) == papier.highlight and papier.searchMatch_Border == papier.text)

    // No part of Papier is written in Voltage: a yellow mark on paper is a mark nobody sees.
    let type = assume cast(*const Swag.TypeInfoStruct, #typeof(ThemeColors))
    for field in type.fields
    {
        let color = deref cast(*const Color, (cast([*] u8, ref papier) + field.offset))
        Swag.require(color.argb != Voltage.argb)
    }
}
