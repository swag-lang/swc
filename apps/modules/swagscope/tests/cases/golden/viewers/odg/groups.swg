#global #[Swag.StrictSafety]
#global private

using Core, Gui, Viewers

// LibreOffice Draw 24.2 ignores the translation of a nested group, so the child keeps its own page coordinates.
#[Swag.TestTag("golden")]
#test
{
    let styles = """

        <office:document-styles xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0">
        <office:automatic-styles><style:style style:name="fill" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#216a56" draw:stroke="none"/></style:style></office:automatic-styles>
        </office:document-styles>

        """
    let body   = """

        <draw:g draw:transform="translate(2cm 2cm)">
        <draw:g draw:transform="translate(3cm 1cm)">
        <draw:rect draw:style-name="fill" svg:x="1cm" svg:y="1cm" svg:width="6cm" svg:height="4cm"><text:p>Translated group</text:p></draw:rect>
        </draw:g>
        </draw:g>

        """
    let path   = goldenTempFile("scope-odg-translated-groups.odg")
    defer discardIsolatedScopeFixture(path)
    var host: Testing.HeadlessHost
    let package = odgTestPackage(body, styles, destination: path)
    let window  = framedViewerWindow(ref host, package, false, 1040, 720)
    host.theme.setDark()
    host.notify(.ThemeChanged)
    window.applyLayout()
    host.finishAnimations()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.odg.translated-groups.encre")
}
