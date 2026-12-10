#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

// Simple filled regular polygons and standard custom shapes keep their outlines in the fitted canvas.
#[Swag.TestTag("golden")]
#test
{
    let styles = """
        <office:document-styles xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0">
          <office:automatic-styles>
            <style:style style:name="triangle" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#216a56" draw:stroke="none"/></style:style>
            <style:style style:name="pentagon" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#e27a36" draw:stroke="none"/></style:style>
            <style:style style:name="octagon" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#277da1" draw:stroke="none"/></style:style>
            <style:style style:name="customTriangle" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#54a24b" draw:stroke="none"/></style:style>
            <style:style style:name="diamond" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#9c755f" draw:stroke="none"/></style:style>
            <style:style style:name="star5" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#b279a2" draw:stroke="none"/></style:style>
            <style:style style:name="star4" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#f58518" draw:stroke="none"/></style:style>
            <style:style style:name="customOctagon" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#e45756" draw:stroke="none"/></style:style>
            <style:style style:name="flowchart" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#72b7b2" draw:stroke="none"/></style:style>
            <style:style style:name="customPentagon" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#ff9da6" draw:stroke="none"/></style:style>
            <style:style style:name="hexagon" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#bab0ac" draw:stroke="none"/></style:style>
            <style:style style:name="star6" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#9d755d" draw:stroke="none"/></style:style>
            <style:style style:name="star8" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#edc948" draw:stroke="none"/></style:style>
            <style:style style:name="parallelogram" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#af7aa1" draw:stroke="none"/></style:style>
            <style:style style:name="trapezoid" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#ff9da6" draw:stroke="none"/></style:style>
            <style:style style:name="cross" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#59a14f" draw:stroke="none"/></style:style>
            <style:style style:name="rightTriangle" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#edc948" draw:stroke="none"/></style:style>
            <style:style style:name="leftRightArrow" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#b279a2" draw:stroke="none"/></style:style>
            <style:style style:name="rightArrow" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#f58518" draw:stroke="none"/></style:style>
            <style:style style:name="leftArrow" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#e45756" draw:stroke="none"/></style:style>
            <style:style style:name="upArrow" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#72b7b2" draw:stroke="none"/></style:style>
            <style:style style:name="downArrow" style:family="graphic"><style:graphic-properties draw:fill="solid" draw:fill-color="#54a24b" draw:stroke="none"/></style:style>
          </office:automatic-styles>
        </office:document-styles>
        """
    let body   = """
        <draw:regular-polygon draw:style-name="triangle" draw:corners="3" svg:x="2cm" svg:y="4cm" svg:width="4cm" svg:height="4cm"/>
        <draw:regular-polygon draw:style-name="pentagon" draw:corners="5" svg:x="8cm" svg:y="4cm" svg:width="4cm" svg:height="4cm"/>
        <draw:regular-polygon draw:style-name="octagon" draw:corners="8" svg:x="14cm" svg:y="4cm" svg:width="4cm" svg:height="4cm"/>
        <draw:custom-shape draw:style-name="customTriangle" svg:x="2cm" svg:y="9cm" svg:width="2.8cm" svg:height="2.8cm"><draw:enhanced-geometry draw:type="triangle"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="diamond" svg:x="5.8cm" svg:y="9cm" svg:width="2.8cm" svg:height="2.8cm"><draw:enhanced-geometry draw:type="diamond"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="star5" svg:x="9.6cm" svg:y="9cm" svg:width="2.8cm" svg:height="2.8cm"><draw:enhanced-geometry draw:type="star5"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="star4" svg:x="13.4cm" svg:y="9cm" svg:width="2.8cm" svg:height="2.8cm"><draw:enhanced-geometry draw:type="star4"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="customOctagon" svg:x="17.2cm" svg:y="9cm" svg:width="2.8cm" svg:height="2.8cm"><draw:enhanced-geometry draw:type="octagon"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="flowchart" svg:x="21cm" svg:y="9cm" svg:width="2.8cm" svg:height="2.8cm"><draw:enhanced-geometry draw:type="flowchart-extract"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="customPentagon" svg:x="2cm" svg:y="14cm" svg:width="2.8cm" svg:height="2.8cm"><draw:enhanced-geometry draw:type="pentagon"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="hexagon" svg:x="5.8cm" svg:y="14cm" svg:width="2.8cm" svg:height="2.8cm"><draw:enhanced-geometry draw:type="hexagon"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="star6" svg:x="9.6cm" svg:y="14cm" svg:width="2.8cm" svg:height="2.8cm"><draw:enhanced-geometry draw:type="star6"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="star8" svg:x="13.4cm" svg:y="14cm" svg:width="2.8cm" svg:height="2.8cm"><draw:enhanced-geometry draw:type="star8"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="parallelogram" svg:x="17.2cm" svg:y="14cm" svg:width="2.8cm" svg:height="2.8cm"><draw:enhanced-geometry draw:type="parallelogram"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="trapezoid" svg:x="21cm" svg:y="14cm" svg:width="2.8cm" svg:height="2.8cm"><draw:enhanced-geometry draw:type="trapezoid"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="cross" svg:x="2cm" svg:y="16.8cm" svg:width="2cm" svg:height="2cm"><draw:enhanced-geometry draw:type="cross"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="rightTriangle" svg:x="5cm" svg:y="16.8cm" svg:width="2cm" svg:height="2cm"><draw:enhanced-geometry draw:type="right-triangle"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="leftRightArrow" svg:x="7.5cm" svg:y="16.8cm" svg:width="3cm" svg:height="2cm"><draw:enhanced-geometry draw:type="left-right-arrow"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="rightArrow" svg:x="11cm" svg:y="16.8cm" svg:width="3cm" svg:height="2cm"><draw:enhanced-geometry draw:type="right-arrow"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="leftArrow" svg:x="14.5cm" svg:y="16.8cm" svg:width="3cm" svg:height="2cm"><draw:enhanced-geometry draw:type="left-arrow"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="upArrow" svg:x="18cm" svg:y="16.8cm" svg:width="2cm" svg:height="2cm"><draw:enhanced-geometry draw:type="up-arrow"/></draw:custom-shape>
        <draw:custom-shape draw:style-name="downArrow" svg:x="20.5cm" svg:y="16.8cm" svg:width="2cm" svg:height="2cm"><draw:enhanced-geometry draw:type="down-arrow"/></draw:custom-shape>
        """
    let path   = goldenTempFile("scope-odg-regular-polygons.odg")
    defer discard catch File.delete(path)
    let package = odgTestPackage(body, styles, destination: path)
    var host: Testing.HeadlessHost
    let window  = framedViewerWindow(ref host, package, true, 1040, 720)
    window.applyLayout()
    host.finishAnimations()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.odg.regular-polygons.papier")
}
