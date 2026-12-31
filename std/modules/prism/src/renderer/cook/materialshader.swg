#global internal

using Core

impl Renderer
{
    // Interns the source for the renderer's pipeline keys, which can outlive a scene.
    mtd registerMaterialShader(source: string)->u32
    {
        var code = String.from(source)
        code.replace("\r\n", "\n")
        if let registered = .materialShaderIndices.tryFind(code)
        {
            return registered.value
        }

        let index = cast(u32, .materialShaderSources.count) + 1
        discard .materialShaderIndices.add(code, index)
        .materialShaderSources.add(#move code)
        return index
    }
}

func hasMaterialDisplacement(source: string)->bool => Utf8.contains(source, "func displaceMaterial(")

// Adds the codec's function to the stage that the normal pipeline cooker receives.
func linkMaterialShader(stage: *String, source: string)
{
    stage.replace("const HasMaterialShader   = false", "const HasMaterialShader   = true")
    stage.append(Gpu.SwagFileMark)
    stage.append("material-asset.swg\n#global namespace Shading\n")
    stage.append(source)
    stage.append("\n")
}
