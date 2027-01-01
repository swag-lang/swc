#global #[Swag.StrictSafety]

#global private

using Core, Viewers

// An office document names its title, its author, the day it was created and the program that
// saved it: Office Open XML in its core and application parts, OpenDocument in its meta part,
// whose generator loses its build details.
#test
{
    let docx = Package.DocumentProperties.read(scopeTestFixturePath("docx/poi-sample.docx"))
    Swag.require(docx.title == "Test Document" and docx.author == "Nick Burch", docx.title)
    Swag.require(docx.created == "2008-01-04" and docx.application == "Microsoft Office Word", docx.created)

    let ods = Package.DocumentProperties.read(scopeTestFixturePath("ods/monthly-budget.ods"))
    Swag.require(ods.author == "Johannes" and ods.application == "LibreOfficeDev/26.8.0.0.alpha0", ods.application)

    // A package without those parts, or a file that is no package, says nothing.
    Swag.require(Package.DocumentProperties.read(scopeTestFixturePath("docx/sample.docx")).isEmpty())
    Swag.require(Package.DocumentProperties.read(scopeTestFixturePath("png/sample.png")).isEmpty())
}
