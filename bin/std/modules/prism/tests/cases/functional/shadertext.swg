#global private

using Core

// The embedded shaders lose their comments and indentation, and keep their lines.
#test
{
    Swag.require(#run shaderText("  int a; // note\n\tb /= c;\n") == "int a;\nb /= c;\n")
    Swag.require(#run shaderText("int/* one\n   two */b;\r\n// all\n  \nc") == "int\nb;\n\n\nc")
    Swag.require(#run shaderText("a // b */ c\n/* // d */e / f") == "a\n e / f")
    Swag.require(#run shaderText("  //@part: begin\nx\n  // tail") == "//@part: begin\nx\n")
}

// The passages the light code shares are found by their markers.
#test
{
    Swag.require(Utf8.indexOf(LightGrid.heightIntegralSource(), "{") != Swag.U64.Max)
    Swag.require(Utf8.indexOf(LightGrid.virtualPagesSource(), "lightTexel(") != Swag.U64.Max)
}
