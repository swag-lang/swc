#global private

using Core

// The embedded shaders lose their comments and indentation, and keep their lines.
#test
{
    Swag.require(#run shaderText("  int a; // note\n\tb /= c;\n") == "int a;\nb /= c;\n")
    Swag.require(#run shaderText("int/* one\n   two */b;\r\n// all\n  \nc") == "int\nb;\n\n\nc")
    Swag.require(#run shaderText("a // b */ c\n/* // d */e / f") == "a\n e / f")
}
