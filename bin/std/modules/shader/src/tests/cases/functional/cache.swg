#global if #command == Swag.CompilerCommand.Test
#global private

using Core

// The precompiled key matches the one `tools/shaders.py` printed, whatever the line endings and
// definition order; definitions sort by bytes.
#test
{
    let text = expect File.readAllText(testFixturePath("fill.comp"))
    let source = Shader.Source{text: text, stage: .Compute}
    Swag.require(source.key("") == FillKey)

    var unix: String = text
    unix.replace("\r\n", "\n")
    Swag.require(Shader.Source{text: unix, stage: .Compute}.key("") == FillKey)

    // tools/shaders.py key --define b=2 --define B=1 --define a fill.comp
    let defines: [3] Shader.Define = [{"b", "2"}, {"a", ""}, {"B", "1"}]
    let variant = Shader.Source{text: text, stage: .Compute, defines: defines}
    Swag.require(variant.key("") == "576056d905698b8a126f3c4d9a36079284fbd2fa652a6dd833ef11859ed6a941")
    Swag.require(variant.key("compiler") != variant.key(""))
}

// A precompiled shader loads without a compiler; a missing one fails without a compiler.
#test
{
    let cache = expect Shader.Cache.open("", precompiled: precompiledFixtures())
    let text  = expect File.readAllText(testFixturePath("fill.comp"))
    let words = expect cache.load({text: text, stage: .Compute}, null)
    Swag.require(words.count > 5 and words[0] == Shader.SpirvMagic)

    let missing: [1] Shader.Define = [{"MISSING", "1"}]
    var failure: Swag.Error
    discard catch cache.load({text: text, stage: .Compute, defines: missing}, null) into failure
    Swag.require(failure.value() != null)
}
