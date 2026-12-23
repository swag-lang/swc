#global private

using Core

const PublicApi = #raw """#global namespace DocApi
                          #global public

                          //! Format: Documentation generator fixture.
                          //! Supported: Explicit file comments marked for the module-wide documentation.
                          //! Not supported: Publishing neighboring ordinary comments implicitly.
                          // @LICENCE: LicenseRef-Documentation-Fixture
                          // Returns the next integer.
                          // The long description belongs only to the standalone symbol documentation.
                          func documented(value: s32)->s32
                          {
                              return value + 1
                          }

                          // Source-order summary for an overloaded function.
                          func ordered(value: s32) { discard value }
                          func ordered(value: f32) { discard value }

                          // A small public value used to verify methods and anonymous storage.
                          //
                          // ## Example
                          //
                          // ```swag
                          // var counter: Counter
                          // ```
                          struct Counter
                          {
                              public value: s32           // Current counter value.
                              public next:  maybe *Counter // Optional next counter in a caller-owned chain.

                              public using storage: union // Active numeric storage.
                              {
                                  integer: s32
                                  decimal: f32
                              }
                          }

                          impl Counter
                          {
                              // Increase the counter by one.
                              mtd increment()
                              {
                                  .value += 1
                              }
                          }

                          #[Swag.NoDoc]
                          struct HiddenOwner {}

                          impl HiddenOwner
                          {
                              mtd hiddenOwnerMethod() {}
                          }

                          #[Swag.NoDoc]
                          enum HiddenMode
                          {
                              Value
                          }

                          impl HiddenMode
                          {
                              mtd hiddenEnumMethod() {}
                          }

                          // A value whose state can be reset.
                          interface Resettable
                          {
                              // Reset the value to zero.
                              mtd reset()
                          }

                          impl Resettable for Counter
                          {
                              mtd impl reset()
                              {
                                  .value = 0
                              }
                          }

                          // A packed public coordinate.
                          #[Swag.Pack(1)]
                          struct PackedCoordinate
                          {
                              public x: u8
                          }

                          // Selects a test mode.
                          enum TestMode
                          {
                              Fast = 41 // Prefer lower latency.
                              Full // Prefer complete coverage.
                          }

                          // These names collide with lexical generic parameters, never their bindings.
                          enum TestKey
                          {
                              T
                              K
                          }

                          // Keeps both generic type names local to this signature.
                          func genericSignature!{T, K}(value: T, other: K)->T { return value }

                          // An explicit enum reference still links to its real case.
                          func selectedKey(value: TestKey = TestKey.T) { discard value }

                          #[Swag.Opaque]
                          // An opaque public record.
                          struct OpaqueRecord
                          {
                              implementationValue: u64
                          }

                          // A record whose implementation state is restricted.
                          struct RestrictedRecord
                          {
                              public publicValue: u64 // Part of the API.

                              // Read from anywhere, written only by the type: still part of the API.
                              public readonly observedValue: u64

                              internal moduleValue: u64 // Restricted to the module.
                              private  ownedValue:  u64 // Restricted to the type.
                              defaultValue: u64 // Restricted to the module by the default.
                          }

                          private namespace DocSignatureImplementation
                          {
                              func read(value: s32)->s32 { return value }
                          }

                          // A short body must not appear in its declaration signature.
                          func forwarded(value: s32)->s32 => DocSignatureImplementation.read(value)

                          // A literal body is also omitted.
                          func literal()->s32 => 123456789

                          attr DocLabel(text: string)

                          // A generic record whose declaration is documented without a concrete instance.
                          struct GenericBox!{T}
                          {
                              public zeta: T // Last field alphabetically.

                              // Stored value.
                              //
                              // ## Semantics
                              //
                              // The detailed field description remains with its owner.
                              public value: T

                              public alpha: T // First field alphabetically.
                              public readonly
                              {
                                  inWeight: T
                                  interpolation: T
                              }
                              #[Swag.NoDoc]
                              hiddenByAttribute: T
                              #[Swag.NoDoc]
                              const SECRET = 1
                              private hidden: T
                          }

                          impl GenericBox
                          {
                              // Returns the stored value.
                              mtd get()->T
                              {
                                  return .value
                              }

                              #[Swag.NoDoc]
                              mtd hiddenMethod() {}

                              #[Swag.Inline]
                              #[Swag.NoDoc]
                              mtd hiddenAfterInline() {}

                              #[DocLabel("]")]
                              #[Swag.NoDoc]
                              mtd hiddenAfterBracket() {}

                              // Attribute arguments do not name documentation attributes.
                              #[DocLabel("Swag.NoDoc")]
                              mtd visibleWithLabel() {}
                          }

                          // Keep this compiler-only helper out of the API page.
                          #[Swag.NoDoc]
                          func hidden(value: s32)->s32
                          {
                              return value
                          }
                          """

// Everything a page says of a small module.
#test
{
    var sample: DocSample
    sample.input.space = "Compiler_doc_test"
    sample.options.settings.outputName   = "doc-test"
    sample.options.settings.titleContent = "Documentation Test"
    sample.add("api.swg", PublicApi)
    let page = sample.makePage()

    // The comment of the file.
    requirePart(page, "<h2 id=\"file-documentation\">File documentation</h2>")
    requirePart(page, "<p>Format: Documentation generator fixture. Supported: Explicit file comments marked for the module-wide documentation. Not supported: Publishing neighboring ordinary comments implicitly.</p>")
    Swag.require(countParts(page, "Format: Documentation generator fixture.") == 1)
    requireNoPart(page, "LicenseRef-Documentation-Fixture")

    // A summary table shows the first sentence, the reference shows all of it.
    let row = partBetween(page, "<td class=\"code-type\"><a href=\"#Compiler_doc_test_DocApi_documented\"", "</tr>")
    requirePart(row, "Returns the next integer.")
    requireNoPart(row, "The long description")
    requirePart(page, "The long description belongs only to the standalone symbol documentation.")

    // Methods, interfaces and enums.
    requirePart(page, "id=\"Compiler_doc_test_DocApi_Counter_increment\"")
    requirePart(page, "Increase the counter by one.")
    requirePart(page, "id=\"Compiler_doc_test_DocApi_Resettable_reset\"")
    requirePart(page, "Reset the value to zero.")
    requireNoPart(page, "Counter.Resettable.reset")
    requirePart(page, "<p>A packed public coordinate.</p>")
    requirePart(page, "<h3>Cases</h3>")
    requirePart(page, "Prefer lower latency.")
    requireNoPart(page, ">41<")
    requirePart(page, "href=\"#Compiler_doc_test_DocApi_Counter\">Counter</a>")
    requirePart(page, "id=\"namespace_Compiler_doc_test_DocApi\"")
    requirePart(page, "Public API declared directly in")
    requireOrder(page, ["id=\"Compiler_doc_test_DocApi_Counter\"", "id=\"Compiler_doc_test_DocApi_Counter_methods\"", "id=\"Compiler_doc_test_DocApi_OpaqueRecord\"", "id=\"Compiler_doc_test_DocApi_Counter_increment\""])

    // What is hidden: attributes, access, and bodies.
    for name in ["HiddenOwner", "hiddenOwnerMethod", "HiddenMode", "hiddenEnumMethod", ">implementationValue<", ">moduleValue<", ">ownedValue<",
                 ">defaultValue<", ">hidden<", "hiddenByAttribute", "hiddenMethod", "hiddenAfterInline", "hiddenAfterBracket", "SECRET",
                 "DocSignatureImplementation", "123456789", "=&gt;", "func hidden", "__anonymous_"]
    {
        requireNoPart(page, name)
    }

    for name in [">publicValue<", ">observedValue<", "id=\"Compiler_doc_test_DocApi_GenericBox_visibleWithLabel\"", "id=\"Compiler_doc_test_DocApi_forwarded\"", "id=\"Compiler_doc_test_DocApi_literal\"",
                 "<p>Active numeric storage.</p>", "id=\"Compiler_doc_test_DocApi_TestKey_T\"", "id=\"Compiler_doc_test_DocApi_TestKey_K\"", "Compiler_doc_test_DocApi_Counter_0_Example"]
    {
        requirePart(page, name)
    }

    requireNoPart(page, "id=\"Example\"")

    // A generic parameter hides the declarations of the same name.
    Swag.require(countParts(page, "href=\"#Compiler_doc_test_DocApi_TestKey_T\">T</a>") == 1)
    requireNoPart(page, "href=\"#Compiler_doc_test_DocApi_TestKey_K\">K</a>")
    requirePart(partBetween(page, "id=\"Compiler_doc_test_DocApi_selectedKey\"", "</section>"), "href=\"#Compiler_doc_test_DocApi_TestKey_T\">T</a>")

    // Fields are sorted by name, and their long comments follow the table.
    requireOrder(page, ["id=\"Compiler_doc_test_DocApi_GenericBox\"", "<h3>Fields</h3>", ">alpha<", ">interpolation<", ">inWeight<", ">value</a>", ">zeta<", "</table>",
                        "id=\"Compiler_doc_test_DocApi_GenericBox_value_Semantics\"", "The detailed field description remains with its owner.", "id=\"Compiler_doc_test_DocApi_GenericBox_get\""])

    // Overloads share one item, whose comment comes first.
    requireOrder(partBetween(page, "id=\"Compiler_doc_test_DocApi_ordered\"", "</section>"), ["<p>Source-order summary for an overloaded function.</p>", "<div class=\"code-block\""])

    // The page itself.
    requirePart(page, "<link rel=\"stylesheet\" type=\"text/css\" href=\"style.css\">")
    Swag.require(countParts(page, "<script") == 1)
    requirePart(page, "\"s|Compiler_doc_test.DocApi.Counter|Compiler_doc_test_DocApi_Counter|A small public value used to verify methods and anonymous storage.\"")
    requirePart(page, "\"n|Compiler_doc_test.DocApi|namespace_Compiler_doc_test_DocApi|\"")
    requirePart(page, "\"v|Compiler_doc_test.DocApi.GenericBox.value|Compiler_doc_test_DocApi_GenericBox_value|Stored value.\"")
    requirePart(page, "\"k|Compiler_doc_test.DocApi.TestMode.Fast|Compiler_doc_test_DocApi_TestMode_Fast|Prefer lower latency.\"")
    requirePart(page, "\"f|Compiler_doc_test.DocApi.GenericBox.get|Compiler_doc_test_DocApi_GenericBox_get|Returns the stored value.\"")
    requirePart(page, "<div class=\"api-item api-item-struct\">")
    requirePart(page, "class=\"kind-chip kind-struct\"")
    requirePart(page, "<details class=\"toc-group\"")
    requirePart(page, "<ul class=\"toc-symbols\">")
    requirePart(page, "<span class=\"toc-label\">")
}

// The order of the sources does not change a page.
#test
{
    var left:  DocSample
    var right: DocSample
    left.add("a.swg", PublicApi)
    left.add("b.swg", "#global public\nfunc ordered() {}\nstruct Zed { public a: s32 }")
    right.add("b.swg", "#global public\nfunc ordered() {}\nstruct Zed { public a: s32 }")
    right.add("a.swg", PublicApi)
    Swag.require(left.makePage() == right.makePage())
}

// The names of a signature are found from where it is written, whatever its text loses.
#test
{
    var sample: DocSample
    sample.input.space = "Signature_binding_test"
    sample.addRuntime("#global public\n#global namespace Swag\nstruct TypeInfo {}\n")
    sample.add("links.swg", #raw """#global namespace SignatureLinks
                                    #global public
                                    using Swag

                                    enum Kind
                                    {
                                        TypeInfo
                                    }

                                    struct Factory {}

                                    impl Factory
                                    {
                                        #[Swag.ConstExpr]
                                        func value()->s32 => 1
                                    }

                                    public func accept(
                                        label: string = "<&>",
                                        count: s32 = Factory.value(),
                                        first: maybe *Swag.TypeInfo = null,
                                        // The comment is removed from the displayed declaration.
                                        second: maybe *TypeInfo = null,
                                        mode: Kind = .TypeInfo)
                                    {
                                        discard label
                                        discard count
                                        discard first
                                        discard second
                                        discard mode
                                    }
                                    """)
    let page = sample.makePage()
    Swag.require(countParts(page, "href=\"swag.runtime.html#Swag_TypeInfo\">TypeInfo</a>") == 2)
    requirePart(page, "href=\"#Signature_binding_test_SignatureLinks_Kind_TypeInfo\">TypeInfo</a>")
    requirePart(page, "href=\"#Signature_binding_test_SignatureLinks_Factory_value\">value</a>")
    requireNoPart(page, "href=\"#Factory_value\"")
}

// The links to the sources give the line of the declarations, the last one without a line break included.
#test
{
    var sample: DocSample
    sample.input.address = "https://example.invalid/source"
    sample.add("lines.swg", "#global public\nfunc first() {}\n\nfunc last() {}")
    let page = sample.makePage()
    requirePart(page, "href=\"https://example.invalid/source/lines.swg#L2\"")
    requirePart(page, "href=\"https://example.invalid/source/lines.swg#L4\"")
    Swag.require(countParts(page, "lines.swg#L") == 2)
}

// The page of the runtime shows what is internal, not what is private, and its namespaces without a source.
#test
{
    var sample: DocSample
    sample.input.isRuntime = true
    sample.add("runtime.swg", "#global public\n#global namespace Swag\n// A task.\nstruct Task {}\ninternal func shown() {}\nprivate func taskEntry() {}\n// Tools.\nnamespace Tools { func use() {} }")
    let page = sample.makePage()
    requirePart(page, "id=\"Swag_Task\"")
    requirePart(page, "id=\"Swag_shown\"")
    requireNoPart(page, "taskEntry")
    requirePart(page, "<h3 id=\"other-symbols\">Other symbols</h3>")
    requireNoPart(partBetween(page, "<div class=\"api-item api-item-namespace\">", "</div>"), "api-item-title-src-ref")
}

// Answers for one word, as a compilation would.
struct KnownNames
{
    type: string = ""     // Type of every variable
}

impl Doc.ISemantics for KnownNames
{
    mtd const impl appendType(result: *String, source: u32, node: NodeId, name: string)->Doc.Answer
    {
        discard source
        discard node
        discard name
        result.append(.type)
        return .Yes
    }

    mtd const impl findName(source: u32, node: NodeId, name: *string)->Doc.Answer
    {
        discard source
        discard node
        deref name = "Known.Target"
        return .Yes
    }

    mtd const impl evaluate(source: u32, node: NodeId)->Doc.Answer
    {
        discard source
        discard node
        return .No
    }
}

// What a compilation knows comes before what the syntax says.
#test
{
    const Text = "#global public\n#static if Unknown.value() { func hidden() {} } else { func shown(a: Other) {} }\nstruct S { public x = compute() }"
    var known = KnownNames{"Known.Target"}
    var sample: DocSample
    sample.add("known.swg", Text)
    let guess = Doc.makeModel(ref sample.input)
    Swag.require(guess.unread == 1 and guess.inexact == 1)

    sample.input.semantics = cast(Doc.ISemantics, ref known)
    let model = Doc.makeModel(ref sample.input)
    Swag.require(model.unread == 0 and model.inexact == 0 and model.items.count == 2)
    Swag.require(model.items[0].members[0].typeName == "Known.Target")
    Swag.require(model.items[1].name == "shown")
    Swag.require(model.items[1].declarations[0].references[0].name == "Known.Target")
}

// A damaged source gives a page of what can still be read, wherever it is cut or changed.
#test
{
    var at = 0_u64
    while at < PublicApi.count
    {
        var cutSample: DocSample
        cutSample.add("cut.swg", cast(string, cast([..] const u8, PublicApi)[0 until at]))
        requirePart(cutSample.makePage(), "</html>")
        for ref item in Doc.makeModel(ref cutSample.input).items
        {
            Swag.require(item.name.count and item.name[item.name.count - 1] != '.')
        }

        var text = String.from(PublicApi)
        text[at] = "{}()[];:*,\"/"[at % 12]
        var damaged: DocSample
        damaged.add("damaged.swg", text)
        requirePart(damaged.makePage(), "</html>")
        at += 29
    }
}

// Declarations that name each other in a loop end.
#test
{
    var sample: DocSample
    sample.add("loop.swg", "#global public\nalias A = B\nalias B = A\nconst C = D\nconst D = C\nstruct S { public using a: S, b: A }\nstruct T { public x: A, y: typeof(T.x) }\n#static if C { func f() {} }")
    requirePart(sample.makePage(), "</html>")
}
