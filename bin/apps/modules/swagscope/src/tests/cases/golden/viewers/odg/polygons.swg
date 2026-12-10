#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

// Simple filled regular polygons keep their authored outlines in the fitted canvas.
#[Swag.TestTag("golden")]
#test
{
    let styles = """
        <office:document-styles xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0">
          <office:automatic-styles>
            <style:style style:name="triangle" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#216a56" draw:stroke="none"/></style:style>
            <style:style style:name="pentagon" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#e27a36" draw:stroke="none"/></style:style>
            <style:style style:name="octagon" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#277da1" draw:stroke="none"/></style:style>
          </office:automatic-styles>
        </office:document-styles>
        """
    let body = """
        <draw:regular-polygon draw:style-name="triangle" draw:corners="3" svg:x="2cm" svg:y="4cm" svg:width="4cm" svg:height="4cm"/>
        <draw:regular-polygon draw:style-name="pentagon" draw:corners="5" svg:x="8cm" svg:y="4cm" svg:width="4cm" svg:height="4cm"/>
        <draw:regular-polygon draw:style-name="octagon" draw:corners="8" svg:x="14cm" svg:y="4cm" svg:width="4cm" svg:height="4cm"/>
        """
    let path = goldenTempFile("scope-odg-regular-polygons.odg")
    defer discard catch File.delete(path)
    let package = odgTestPackage(body, styles, destination: path)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, package, true, 1040, 720)
    window.applyLayout()
    host.finishAnimations()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.odg.regular-polygons.papier")
}
