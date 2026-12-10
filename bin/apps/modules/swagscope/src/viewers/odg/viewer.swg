#global internal
#global namespace Viewers.Odg

using Core, Gui

func viewerPlugin()->Viewer.Plugin
{
    with var result: #returntype
    {
        .key          = "odg"
        .staticName   = "OpenDocument Drawing"
        .resolveName  = func()->string => texts().ui_Name
        .attach       = ref registerTexts
        .iconAtlas    = viewerIcons()
        .iconIndex    = cast(s32, ViewerIcons.Odg)
        .create       = func(host) { Pptx.createPresentationViewer(host, ref load, true) }
        .smokeFixture = "viewer.odg"
        .addSelectors(".odg;.fodg")
    }

    return result
}
