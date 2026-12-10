#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Viewers

// Body-placeholder bullets inherit the master list style when the slide omits paragraph properties.
#test
{
    let deck = expect Pptx.Presentation.load(scopeTestDataPath("viewer.chap2-data.pptx"))
    let dataMatrix = ref deck.slides[12]
    Swag.require(Utf8.contains(dataMatrix.title, "Data Matrix"))

    var bodyPlaceholders = 0_u32
    for shape in dataMatrix.shapes where shape.placeholderKind == "obj" and shape.placeholderIndex == 1 and
                                         Utf8.contains(shape.plainText, "If data objects")
    {
        bodyPlaceholders += 1
        Swag.require(Utf8.contains(shape.html,
                                   "<p style=\"margin-left:1.8750vw;text-indent:-1.8750vw\"><span style=\"color:#156082;\">▪</span> If data objects"))
        Swag.require(Utf8.contains(shape.html,
                                   "<span style=\"color:#156082;\">▪</span> Such data set"))
    }

    Swag.require(bodyPlaceholders == 1 and not dataMatrix.simplified)

    let clusterDeck = expect Pptx.Presentation.load(scopeTestDataPath("viewer.cluster-analysis.pptx"))
    let clusterSlide = ref clusterDeck.slides[3]
    var emptyParagraphs = 0_u32
    for shape in clusterSlide.shapes where Utf8.contains(shape.html, "<p>&nbsp;</p>")
    {
        emptyParagraphs += 1
        Swag.require(not Utf8.contains(shape.html, "▪</span> &nbsp;</p>"))
    }

    Swag.require(emptyParagraphs > 0)
}
