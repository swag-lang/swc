#global internal
#global namespace Viewers.Binary

using Core, Gui

// Visible strings of the binary format viewer.
//
// Only prose is translated. The names a format gives its own structures and fields — `SizeOfImage`,
// `e_lfanew`, `DT_NEEDED`, `.text`, `IMAGE_SCN_MEM_EXECUTE` — are identifiers a reader looks up in
// that format's documentation, so they are written exactly as the specification writes them in
// every language. The same holds for the names of machines, subsystems and resource types: those
// are proper names, not sentences.
struct Texts
{
    ui_Filter:                 string = "Filter report"               // Placeholder of the structure filter.
    ui_FilterTip:              string = "Show matching rows and the parent structures that contain them"     // Tooltip explaining hierarchical filtering.
    ui_ColField:               string = "Field"                       // Header of the structure column.
    ui_ColValue:               string = "Value"                       // Header of the decoded value column.
    ui_ColOffset:              string = "Offset"                      // Header of the file offset column.
    ui_ColDetail:              string = "Meaning"                     // Header of the explanation column.
    ui_MenuCopyAll:            string = "Copy the Whole Report"       // Menu entry copying every row.
    ui_MenuExtractAttachments: string = "Extract Attachments…"        // Menu entry writing the attachments of a mail message into a folder.
    ui_AttachmentsExtracted:   string = "% attachments extracted"     // Toast after extracting several attachments.
    ui_AttachmentExtracted:    string = "1 attachment extracted"      // Toast after extracting one attachment.
    ui_AttachmentsKept:        string = "%, % already there kept"     // Toast after an extraction that left files already in the folder as they were.
    ui_AttachmentsFailed:      string = "Attachments could not be extracted"     // Toast when writing an attachment failed.
    ui_MenuCopyLine:           string = "Copy This Line"              // Menu entry copying the selected row.
    ui_MenuExpand:             string = "Expand Everything"           // Menu entry opening every group.
    ui_MenuCollapse:           string = "Collapse Everything"         // Menu entry closing every group.
    ui_MenuGoTo:               string = "Go to File Offset"           // Menu entry opening the file-offset dialog.
    ui_GoToMessage:            string = "Hex, 0d decimal, percentage, caret, filesize, arithmetic or align(value, boundary); a leading sign is relative to the selected row. Base and bookmark origins are unavailable here."     // Question of the jump dialog.
    ui_MenuBack:               string = "Previous Location"           // Menu entry walking backward through selected report rows.
    ui_MenuForward:            string = "Next Location"               // Menu entry walking forward through selected report rows.
    ui_NotSet:                 string = "not set"                     // Value of an absent timestamp.
    ui_NotDate:                string = "not a date"                  // Value of a timestamp outside the supported calendar.
    ui_Preview:                string = "Preview"                     // Label of an SCC preview image.
    ui_ShowStructure:          string = "Show the Structure"          // Lens entry leaving the report page for the structure tree.
    ui_ShowReport:             string = "Show the Report"             // Lens entry coming back to the report page.
    ui_Imports:                string = "imports"                     // Label under the count of imported symbols.
    ui_Entropy:                string = "entropy, bits per byte"      // Label under the entropy of the file.
    ui_Strings:                string = "strings"                     // Label under the count of readable strings.
    ui_MoreLibraries:          string = "% more libraries"            // Last line of a cut list of libraries; placeholder: how many.

    word_Section:    string = "section"        // One section.
    word_Sections:   string = "sections"       // Several sections.
    word_Entry:      string = "entry"          // One entry of any table.
    word_Entries:    string = "entries"        // Several entries of any table.
    word_Symbol:     string = "symbol"         // One named symbol.
    word_Symbols:    string = "symbols"        // Several named symbols.
    word_Module:     string = "module"         // One imported module.
    word_Modules:    string = "modules"        // Several imported modules.
    word_Object:     string = "object"         // One compiled object.
    word_Objects:    string = "objects"        // Several compiled objects.
    word_Page:       string = "page"           // One relocated page.
    word_Pages:      string = "pages"          // Several relocated pages.
    word_Fixup:      string = "fixup"          // One relocation entry.
    word_Fixups:     string = "fixups"         // Several relocation entries.
    word_Member:     string = "member"         // One archive member.
    word_Members:    string = "members"        // Several archive members.
    word_Chunk:      string = "chunk"          // One container payload.
    word_Chunks:     string = "chunks"         // Several container payloads.
    word_Record:     string = "record"         // One fixed-size record.
    word_Records:    string = "records"        // Several fixed-size records.
    word_Library:    string = "library"        // One shared library.
    word_Libraries:  string = "libraries"      // Several shared libraries.
    word_Property:   string = "property"       // One metadata property.
    word_Properties: string = "properties"     // Several metadata properties.
    word_Track:      string = "track"          // One MIDI track.
    word_Tracks:     string = "tracks"         // Several MIDI tracks.
    word_Event:      string = "event"          // One MIDI event.
    word_Events:     string = "events"         // Several MIDI events.

    shr_Sections:    string = "Sections"               // Group of whatever a format calls a section.
    shr_Imports:     string = "Imports"                // Group of what a file needs from elsewhere.
    shr_Exports:     string = "Exports"                // Group of what a file offers to others.
    shr_Libraries:   string = "Required libraries"     // Group listing the libraries a file needs.
    shr_BuildId:     string = "Build identity"         // Row giving a build fingerprint.
    shr_Interpreter: string = "Interpreter"            // Row giving the program interpreter or loader.
    shr_Entry:       string = "Entry point"            // Row giving where execution starts.

    rep_File:        string = "File"                                             // Group naming the file itself.
    rep_Size:        string = "Size"                                             // Row giving the size on disk.
    rep_Read:        string = "Read"                                             // Row giving how much was analyzed.
    rep_Bounded:     string = "only the beginning of this file was analyzed"     // Detail of a bounded analysis.
    rep_Truncated:   string = "a structure runs past the end of the file"        // Warning about an unreadable field.
    rep_FirstBytes:  string = "First bytes"                                      // Row showing the leading signature.
    rep_Entropy:     string = "Entropy"                                          // Row estimating byte disorder.
    rep_EntropyHigh: string = "compressed, packed, or encrypted"                 // High-entropy reading.
    rep_EntropyMid:  string = "mixed code and data"                              // Middling-entropy reading.
    rep_EntropyLow:  string = "structured or textual"                            // Low-entropy reading.
    rep_NotListed:   string = "% more entries not listed"                        // Written where a long list was cut.
    rep_StoredName:  string = "Stored name"                                      // Original spelling in the copied report.
    rep_Unknown:     string = "Unrecognized binary"                              // Format name of a file nothing claims.
    rep_UnknownDesc: string = "no reader recognized this file"                   // Summary of a file nothing claims.

    sqlite_Header:          string = "Database header"
    sqlite_PageSize:        string = "Page size"
    sqlite_PageSizeInvalid: string = "Invalid SQLite page size"
    sqlite_WriteVersion:    string = "Write format version"
    sqlite_ReadVersion:     string = "Read format version"
    sqlite_Rollback:        string = "Rollback journal"
    sqlite_Wal:             string = "Write-ahead log"
    sqlite_UnknownCode:     string = "Unknown code"
    sqlite_ReservedBytes:   string = "Reserved bytes per page"
    sqlite_ChangeCounter:   string = "File change counter"
    sqlite_DeclaredPages:   string = "Declared database pages"
    sqlite_CountStale:      string = "The header page count is unset or stale."
    sqlite_MissingPages:    string = "The declared database pages run past the end of the file."
    sqlite_PhysicalPages:   string = "Whole pages in this file"
    sqlite_PartialPage:     string = "The file does not contain a whole number of pages."
    sqlite_FreelistHead:    string = "First freelist trunk"
    sqlite_FreelistPages:   string = "Freelist pages"
    sqlite_SchemaVersion:   string = "Schema version"
    sqlite_SchemaFormat:    string = "Schema format"
    sqlite_Encoding:        string = "Text encoding"
    sqlite_UserVersion:     string = "User version"
    sqlite_ApplicationId:   string = "Application ID"
    sqlite_ValidFor:        string = "Version-valid-for"
    sqlite_LibraryVersion:  string = "SQLite writer version"
    sqlite_WalScope:        string = "Header reports WAL mode. Only the main database file is inspected."
    sqlite_CatalogRoot:     string = "% · root page %"
    sqlite_CatalogNoRoot:   string = "% · no root page"
    sqlite_CatalogEncoding: string = "Catalog inspection currently supports UTF-8."
    sqlite_CatalogPartial:  string = "Partial catalog. Some pages or records could not be read within the supported bounds."

    cfb_Header:            string = "Compound file header"
    cfb_Version:           string = "Major version"
    cfb_SectorSize:        string = "Sector size"
    cfb_FatCount:          string = "FAT sectors"
    cfb_FirstDirectory:    string = "First directory sector"
    cfb_MiniCutoff:        string = "Mini-stream size threshold"
    cfb_Directory:         string = "Compound file directory"
    cfb_Storage:           string = "Storage directory entry"
    cfb_Stream:            string = "Stream directory entry · declared bytes"
    cfb_MiniStream:        string = "Mini-stream directory entry · declared bytes"
    cfb_MsiTable:          string = "MSI table"
    cfb_ShortHeader:       string = "The compound file header is incomplete."
    cfb_UnsupportedHeader: string = "The compound file header uses an unsupported layout."
    cfb_InvalidAllocation: string = "The compound file directory allocation is invalid or cyclic."
    cfb_InvalidDirectory:  string = "The compound file directory contains invalid or repeated entries."
    cfb_OutsidePrefix:     string = "The compound file directory needs sectors outside the loaded file prefix."
    cfb_Limit:             string = "The compound file directory exceeds the inspection limit."

    dicom_FileMeta:            string = "File Meta Information"                                               // DICOM group preceding the data set.
    dicom_ImageProperties:     string = "Image properties"                                                    // Group of DICOM pixel geometry and sample properties.
    dicom_InvalidMeta:         string = "The file metadata stops at an invalid element."                      // Warning after a malformed group 0002 element.
    dicom_MissingSyntax:       string = "The file metadata gives no transfer syntax."                         // Warning when data set encoding is unknown.
    dicom_DataSetOutsideScope: string = "Data set inspection is available for Explicit VR Little Endian."     // Notice for other transfer syntaxes.
    dicom_InspectionLimit:     string = "The DICOM inspection reached its size limit."                        // Notice after a source or element count limit.
    dicom_InspectionStopped:   string = "Data set inspection stops at this element."                          // Notice for an element outside the supported layout.
    dicom_UndefinedLength:     string = "Data set inspection stops at an element of undefined length."        // Notice before nested content.
    dicom_PixelPayload:        string = "Declared pixel payload"                                              // Detail naming the byte span, independent of image decoding.
    dicom_FramePreview:        string = "Grayscale frame preview"                                             // Caption for an inspection image.
    dicom_OmittedPreview:      string = "No grayscale preview is available for this pixel layout."            // Notice after an unsupported or incomplete pixel layout.

    eml_Envelope:        string = "Message envelope"
    eml_PlainText:       string = "Plain text"
    eml_Attachment:      string = "Attachment"
    eml_DecodedSize:     string = "Decoded size"
    eml_UnreadablePart:  string = "This MIME part could not be read."
    eml_IncompletePart:  string = "The end of this MIME part is missing."
    eml_InspectionLimit: string = "MIME inspection reached its size limit."
    eml_TextClipped:     string = "This report shows the beginning of the text part."
    eml_HtmlOmitted:     string = "The HTML part was omitted."
    eml_TypeOmitted:     string = "The % part is listed without its content."

    msg_Name:       string = "Outlook message"
    msg_Class:      string = "Message class"
    msg_Sent:       string = "Sent"
    msg_Received:   string = "Received"
    msg_Recipients: string = "Recipients"
    msg_Embedded:   string = "Embedded message"
    msg_RtfOmitted: string = "The compressed RTF body was omitted."
    tnef_Name:      string = "TNEF message"
    tnef_Key:       string = "Attachment key"

    project_SavedSchedule:   string = "Saved project plan"
    project_Tasks:           string = "Tasks"
    project_Task:            string = "Task %"
    project_Predecessor:     string = "Predecessor"
    project_InspectionLimit: string = "The project inspection is limited to 256 tasks."

    djvu_Document:              string = "DjVu document"
    djvu_Directory:             string = "Document directory"
    djvu_Page:                  string = "Page %"
    djvu_InvalidChunk:          string = "The DjVu inspection stops at an invalid chunk."
    djvu_InvalidComponent:      string = "The directory points to an invalid or repeated component."
    djvu_InspectionLimit:       string = "The DjVu inspection reached its size limit."
    djvu_DirectoryOutsideScope: string = "Page inspection is available for version 1 bundled DjVu files."
    dxf_Version:                string = "DXF version"
    dxf_SavedExtents:           string = "Saved XY bounds"
    dxf_InvalidExtents:         string = "The saved drawing bounds could not be read."
    dxf_Layers:                 string = "Layers"
    dxf_Layer:                  string = "Layer"
    dxf_Entities:               string = "Entities"
    dxf_Text:                   string = "Text"
    dxf_EntityOmitted:          string = "This entity is listed without a preview."
    dxf_InvalidEntity:          string = "The geometry of this entity could not be read."
    dxf_SectionsOmitted:        string = "Other drawing sections are omitted."
    dxf_Incomplete:             string = "DXF inspection stopped before the end of the drawing."
    dxf_UnsupportedVersion:     string = "The preview supports simple ASCII R12 drawings."
    dxf_InspectionLimit:        string = "DXF inspection or preview reached its size limit."
    dxf_Preview:                string = "Drawing preview"
    dxf_PreviewUnavailable:     string = "No drawing preview could be produced."

    xps_Pages:           string = "Fixed document pages"     // Group listing the declared page order.
    xps_PageNumber:      string = "Page %"     // One page's number in document order.
    xps_PageUnits:       string = "units at 96 per inch"     // Fixed-page coordinates use device-independent units.
    xps_InvalidPackage:  string = "The fixed-document package is damaged or uses unsupported markup."
    xps_InvalidPage:     string = "This fixed page could not be read."
    xps_InspectionLimit: string = "Fixed-document inspection reached its size limit."
    xps_OmittedPreview:  string = "This page uses drawing operations or resources outside the preview subset."
    xps_PreviewLimit:    string = "Previews are limited to the first % pages."

    visio_Pages:            string = "Drawing pages"
    visio_PageNumber:       string = "Page %"
    visio_ShapeLabel:       string = "Shape label"
    visio_OmittedShapes:    string = "Shapes omitted from rendering"
    visio_OmittedResources: string = "Page relationships omitted"
    visio_InvalidPackage:   string = "The VSDX package is damaged or uses unsupported markup."
    visio_InvalidPage:      string = "The page part is unavailable."
    visio_InspectionLimit:  string = "Drawing inspection reached its size or structure limit."

    rep_Empty: string = "empty file"     // Summary of a file with no bytes.

    pe_DosHeader:      string = "DOS header"                                             // Group of the leading DOS header.
    pe_DosSignature:   string = "MS-DOS executable signature"                            // Meaning of the `MZ` magic.
    pe_DosLfanew:      string = "file offset of the PE signature"                        // Meaning of `e_lfanew`.
    pe_DosStub:        string = "DOS stub"                                               // Row holding the stub message.
    pe_DosStubDesc:    string = "message the image prints when run under DOS"            // Meaning of the stub message.
    pe_Rich:           string = "Rich header"                                            // Group of the toolchain fingerprint.
    pe_RichDesc:       string = "toolchain that produced the image"                      // Meaning of the Rich header.
    pe_RichKey:        string = "key every entry is masked with"                         // Meaning of the Rich checksum.
    pe_RichTool:       string = "product %, build %"                                     // One Rich header entry.
    pe_FileHeader:     string = "File header"                                            // Group of the COFF file header.
    pe_Optional:       string = "Optional header"                                        // Group of the optional header.
    pe_NoOptional:     string = "this file carries no optional header"                   // Written when the header is absent.
    pe_Image64:        string = "64-bit image"                                           // Meaning of the PE32+ magic.
    pe_Image32:        string = "32-bit image"                                           // Meaning of the PE32 magic.
    pe_ImageRom:       string = "ROM image"                                              // Meaning of the ROM magic.
    pe_NoEntry:        string = "no entry point"                                         // Meaning of a zero entry point.
    pe_PreferredBase:  string = "preferred load address"                                 // Meaning of `ImageBase`.
    pe_InMemory:       string = "in memory"                                              // Meaning of `SectionAlignment`.
    pe_OnDisk:         string = "on disk"                                                // Meaning of `FileAlignment`.
    pe_Reserved:       string = "bytes the loader reserves"                              // Meaning of `SizeOfImage`.
    pe_NoChecksum:     string = "not computed"                                           // Meaning of a zero checksum.
    pe_Directories:    string = "Data directories"                                       // Group of the directory table.
    pe_DirEmpty:       string = "empty"                                                  // Value of an unused directory.
    pe_ExportName:     string = "name the image exports under"                           // Meaning of the export name.
    pe_ExportBase:     string = "first ordinal"                                          // Meaning of the ordinal base.
    pe_ByName:         string = "By name"                                                // Group of named exports.
    pe_ByOrdinal:      string = "By ordinal only"                                        // Group of unnamed exports.
    pe_ByOrdinalDesc:  string = "symbols nothing can reach by name"                      // Meaning of an unnamed export.
    pe_Ordinal:        string = "ordinal %"                                              // Label naming one ordinal.
    pe_Forwarded:      string = "forwarded to %"                                         // Export answered by another module.
    pe_NotExported:    string = "not exported"                                           // Export slot nothing fills.
    pe_ExportOutside:  string = "the export directory is outside every section"          // Unreachable export directory.
    pe_ExportTableOut: string = "the export address table is outside every section"      // Unreachable export table.
    pe_ImportOutside:  string = "the import directory is outside every section"          // Unreachable import directory.
    pe_ImportTotal:    string = "Total"                                                  // Row totalling imported symbols.
    pe_ImportSymbols:  string = "imported symbols"                                       // Unit of the import total.
    pe_Signed:         string = "signed"                                                 // Identity word of an image that carries a certificate.
    pe_ImportLookup:   string = "import lookup table"                                    // Meaning of `OriginalFirstThunk`.
    pe_ImportAddress:  string = "import address table"                                   // Meaning of `FirstThunk`.
    pe_Bound:          string = "bound to a specific build"                              // Meaning of a set import stamp.
    pe_Unbound:        string = "not bound"                                              // Meaning of a zero import stamp.
    pe_ByOrdinalBind:  string = "bound by ordinal"                                       // Import that carries no name.
    pe_Hint:           string = "hint %"                                                 // Lookup hint of a named import.
    pe_ThunkOutside:   string = "this module's thunk table is outside every section"     // Unreachable thunk table.
    pe_Outside:        string = "outside every section"                                  // Address nothing in the file holds.
    pe_Delayed:        string = "Delayed imports"                                        // Group of the delay-load directory.
    pe_DelayedDesc:    string = "modules loaded on first use"                            // Meaning of a delayed import.
    pe_DelayRelative:  string = "addresses are relative to the image"                    // Meaning of the relative attribute.
    pe_DelayAbsolute:  string = "addresses are absolute"                                 // Meaning of the absolute attribute.
    pe_Resources:      string = "Resources"                                              // Group of the resource tree.
    pe_ResourceOut:    string = "the resource directory is outside every section"        // Unreachable resource directory.
    pe_Unnamed:        string = "(unnamed)"                                              // Resource whose name is empty.
    pe_ResourceType:   string = "type %"                                                 // Application-defined resource type.
    pe_ResourceId:     string = "id %"                                                   // Numbered resource.
    pe_ResourceLang:   string = "language %"                                             // Language of one resource.
    pe_ResourceWhere:  string = "code page %, at %"                                      // Where one resource payload sits.
    pe_Version:        string = "Version information"                                    // Group of the version resource.
    pe_VersionDesc:    string = "what the file's property page shows"                    // Meaning of the version resource.
    pe_VersionMissing: string = "the version resource carries no fixed block"            // Malformed version resource.
    pe_Debug:          string = "Debug information"                                      // Group of the debug directory.
    pe_DebugIdentity:  string = "identity the symbol file must carry"                    // Meaning of the CodeView GUID.
    pe_Exception:      string = "Exception directory"                                    // Group of the unwind table.
    pe_ExceptionDesc:  string = "functions with unwind information"                      // Meaning of the unwind count.
    pe_Coverage:       string = "Coverage"                                               // Row totalling unwind records.
    pe_Relocations:    string = "Base relocations"                                       // Group of the relocation table.
    pe_Pages:          string = "Pages"                                                  // Row counting relocated pages.
    pe_Fixups:         string = "Fixups"                                                 // Row counting relocation entries.
    pe_Tls:            string = "Thread local storage"                                   // Group of the TLS directory.
    pe_LoadConfig:     string = "Load configuration"                                     // Group of the load config directory.
    pe_Cookie:         string = "stack guard the image checks"                           // Meaning of the security cookie.
    pe_Clr:            string = "CLR header"                                             // Group of the managed header.
    pe_ClrManaged:     string = "managed image"                                          // Value naming a managed image.
    pe_ClrRuntime:     string = "framework the assembly targets"                         // Meaning of the metadata version.
    pe_Certificates:   string = "Signature"                                              // Group of the certificate table.
    pe_CertificateAt:  string = "appended after the image"                               // Where the signature sits.
    pe_CertificateNo:  string = "the signature block holds no readable certificate"      // Malformed signature block.
    pe_Certificate:    string = "certificate %"                                          // Label of one certificate.
    pe_Symbols:        string = "Symbols"                                                // Group of the COFF symbol table.
    pe_StringTable:    string = "String table"                                           // Row giving the string table size.
    pe_SymbolWhere:    string = "% · section %"                                          // Class and section of one symbol.

    elf_Header:       string = "ELF header"                          // Group of the leading ELF header.
    elf_Identity:     string = "Identity"                            // Group of the sixteen identity bytes.
    elf_Class32:      string = "32-bit objects"                      // Meaning of `ELFCLASS32`.
    elf_Class64:      string = "64-bit objects"                      // Meaning of `ELFCLASS64`.
    elf_Little:       string = "little endian"                       // Meaning of `ELFDATA2LSB`.
    elf_Big:          string = "big endian"                          // Meaning of `ELFDATA2MSB`.
    elf_Programs:     string = "Program headers"                     // Group of the load segments.
    elf_ProgramsDesc: string = "what the loader maps"                // Meaning of the program headers.
    elf_SectionsDesc: string = "what the linker works with"          // Meaning of the section headers.
    elf_Dynamic:      string = "Dynamic section"                     // Group of the dynamic entries.
    elf_DynamicDesc:  string = "what the dynamic loader is told"     // Meaning of the dynamic section.
    elf_X86IsaNeeded: string = "x86 ISA needed"                      // ISA levels required by the GNU property.
    elf_X86IsaUsed:   string = "x86 ISA used"                        // ISA levels reported as used by the GNU property.
    elf_NoSections:   string = "the section headers are outside the file"     // Unreachable section table.

    ar_Archive:    string = "Archive"               // Group naming the archive itself.
    ar_Members:    string = "Members"               // Group listing the archive members.
    ar_Linker:     string = "Linker directory"      // Group of a symbol index member.
    ar_LinkerDesc: string = "which member defines which symbol"     // Meaning of a symbol index.
    ar_LongNames:  string = "Long names"            // Member holding the long file names.
    ar_Name:       string = "Name"                  // Row giving a name stored before a member.
    ar_Modified:   string = "Modified"              // Row giving a member timestamp.
    ar_Mode:       string = "Mode"                  // Row giving the member file mode.
    ar_Owner:      string = "Owner"                 // Row giving the member user and group.
    ar_Import:     string = "Import descriptor"     // Member describing one imported symbol.
    ar_ImportDll:  string = "provided by %"         // Library one import member points at.
    ar_Malformed:  string = "the member chain stops before the end of file"     // Broken archive layout.

    scc_Container:   string = "Container"           // Group naming the SCC envelope.
    scc_Prefix:      string = "Prefix"              // Group of the fixed leading bytes.
    scc_Manifest:    string = "Manifest"            // Group of the header manifest.
    scc_Entries:     string = "Virtual entries"     // Group of the manifest hierarchy.
    scc_Chunks:      string = "Chunks"              // Group of the payload directory.
    scc_Properties:  string = "Properties"          // Group of the metadata properties.
    scc_Tags:        string = "Tags"                // Row listing the manifest tags.
    scc_Created:     string = "Created"             // Row giving the creation time.
    scc_Modified:    string = "Modified"            // Row giving the modification time.
    scc_Directory:   string = "directory"           // Kind of a virtual directory.
    scc_VirtualFile: string = "file"                // Kind of a virtual file.
    scc_Stored:      string = "stored"              // Chunk kept without compression.
    scc_Deflate:     string = "deflate"             // Chunk compressed with deflate.
    scc_Codec:       string = "custom codec"        // Chunk compressed by a registered codec.
    scc_Unreadable:  string = "this container's header could not be decoded"     // Rejected SCC header.
    scc_Profile:     string = "Profile data"        // Row giving the profile header size.

    mo_Header:       string = "Mach-O header"                     // Group of the leading Mach-O header.
    mo_Commands:     string = "Load commands"                     // Group of the load command chain.
    mo_CommandsDesc: string = "what the loader is told to do"     // Meaning of the load commands.
    mo_Fat:          string = "Universal binary"                  // Group of a multi-architecture wrapper.
    mo_FatDesc:      string = "one image per architecture"        // Meaning of a universal binary.
    mo_Protection:   string = "maximum %, initial %"              // Page protection of one segment.
    mo_Slice:        string = "slice %"                           // Label of one architecture slice.
    mo_Signature:    string = "Code signature"                    // Range holding the stored signature.
    mo_SignatureOutside: string = "the code signature range leaves the image"     // Broken command.

    zip_Directory:     string = "Central directory"                  // Group of the archive index.
    zip_DirectoryDesc: string = "what the archive says it holds"     // Meaning of the central directory.
    zip_End:           string = "End of central directory"           // Group of the trailing record.
    zip_Zip64:         string = "Zip64 locator"                      // Row naming the 64-bit extension.
    zip_Comment:       string = "Comment"                            // Row giving the archive comment.
    zip_Method:        string = "Method"                             // Row giving the compression method.
    zip_Ratio:         string = "packed to %{#0}%% of its size"      // How much one entry was reduced.
    zip_Encrypted:     string = "encrypted"                          // Entry whose payload is protected.
    zip_Folder:        string = "folder"                             // Entry that holds no payload.
    zip_NoDirectory:   string = "no central directory was found"     // Broken or split archive.
    zip_BadEnd:        string = "the end records do not agree with the file"     // Damaged or split archive.

    wasm_Module:    string = "WebAssembly module"     // Format name of a Wasm module.
    wasm_Custom:    string = "Custom section"         // Group of a non-standard section.
    wasm_Function:  string = "function"               // Import or export of a function.
    wasm_Table:     string = "table"                  // Import or export of a table.
    wasm_Memory:    string = "memory"                 // Import or export of a memory.
    wasm_Global:    string = "global"                 // Import or export of a global.
    wasm_Tag:       string = "tag"                    // Import or export of an exception tag.
    wasm_Initial:   string = "Initial"                // Row giving the initial size of a memory.
    wasm_Maximum:   string = "Maximum"                // Row giving the largest size of a memory.
    wasm_NoMaximum: string = "none"                   // Memory without a declared maximum.
    wasm_Pages:     string = "% pages"                // Size of a memory.
    wasm_PageRange: string = "% / % pages"            // Initial and maximum size of a memory.
    wasm_PageMinimum: string = "% pages, no maximum"  // Memory without a declared maximum.
    wasm_ImportCut: string = "an import runs past its section or has an unknown kind"     // Broken import.
    wasm_Malformed: string = "the section chain stops before the end of the module"     // Broken module.

    riff_Container: string = "RIFF container"     // Format name of a RIFF file.
    riff_Chunks:    string = "Chunks"             // Group of the chunk chain.
    riff_Form:      string = "Form"               // Row giving the form the container carries.

    png_Header:       string = "image header"          // Meaning of the IHDR chunk.
    png_Palette:      string = "palette"               // Meaning of the PLTE chunk.
    png_Data:         string = "image data"            // Meaning of an IDAT chunk.
    png_End:          string = "end of the image"      // Meaning of the IEND chunk.
    png_Density:      string = "pixel density"         // Meaning of the pHYs chunk.
    png_Gamma:        string = "gamma"                 // Meaning of the gAMA chunk.
    png_Transparency: string = "transparency"          // Meaning of the tRNS chunk.
    png_Time:         string = "modification time"     // Meaning of the tIME chunk.
    png_ColourSpace:  string = "colour space"          // Meaning of the sRGB, iCCP and cHRM chunks.
    png_Malformed:    string = "the chunk chain stops before IEND"     // Broken or cut chunk chain.

    png_PixelsX:     string = "Pixels per unit, X"
    png_PixelsY:     string = "Pixels per unit, Y"
    png_Unit:        string = "Unit specifier"
    png_Metre:       string = "metre"
    png_ImageGamma:  string = "Image gamma"
    png_Keyword:     string = "Keyword"
    png_Width:       string = "Width"
    png_Height:      string = "Height"
    png_BitDepth:    string = "Bit depth"
    png_ColourType:  string = "Colour type"
    png_Compression: string = "Compression method"
    png_Filter:      string = "Filter method"
    png_Interlace:   string = "Interlace method"
    png_None:        string = "none"
    png_Greyscale:   string = "greyscale"
    png_Indexed:     string = "indexed"
    png_GreyAlpha:   string = "greyscale + alpha"

    midi_File:            string = "Standard MIDI file"                          // Format name of an SMF file.
    midi_Tracks:          string = "Tracks"                                      // Group of the track chunks.
    midi_Track:           string = "Track %"                                     // Label of one numbered track.
    midi_TicksQuarter:    string = "% ticks per quarter note"                    // Meaning of a metric time division.
    midi_Smpte:           string = "% frames per second · % ticks per frame"     // Meaning of an SMPTE time division.
    midi_At:              string = "tick %"                                      // Position of an event in a track.
    midi_AtChannel:       string = "tick % · channel %"                          // Position and channel of an event.
    midi_Malformed:       string = "the event chain stops before the track's declared end"     // Broken track event stream.
    midi_NoEnd:           string = "the track carries no End of Track event"     // Track missing its required terminator.
    midi_Major:           string = "major"                                       // Major key signature.
    midi_Length:          string = "Length"
    midi_Format:          string = "Format"
    midi_Division:        string = "Division"
    midi_SysEx:           string = "System Exclusive"
    midi_SysExContinue:   string = "System Exclusive continuation"
    midi_Velocity:        string = "% · velocity %"
    midi_NoteOff:         string = "Note Off"
    midi_NoteOn:          string = "Note On"
    midi_PolyPressure:    string = "Polyphonic Key Pressure"
    midi_ControlChange:   string = "Control Change"
    midi_ProgramChange:   string = "Program Change"
    midi_ChannelPressure: string = "Channel Pressure"
    midi_PitchBend:       string = "Pitch Bend Change"
    midi_Sequence:        string = "Sequence Number"
    midi_Text:            string = "Text Event"
    midi_Copyright:       string = "Copyright Notice"
    midi_TrackName:       string = "Sequence/Track Name"
    midi_Instrument:      string = "Instrument Name"
    midi_Lyric:           string = "Lyric"
    midi_Marker:          string = "Marker"
    midi_Cue:             string = "Cue Point"
    midi_ChannelPrefix:   string = "MIDI Channel Prefix"
    midi_Port:            string = "MIDI Port"
    midi_EndOfTrack:      string = "End of Track"
    midi_Tempo:           string = "Set Tempo"
    midi_SmpteOffset:     string = "SMPTE Offset"
    midi_TimeSignature:   string = "Time Signature"
    midi_KeySignature:    string = "Key Signature"
    midi_SequencerEvent:  string = "Sequencer-Specific Meta-Event"
    midi_MetaEvent:       string = "Meta-Event"
    midi_FSharp:          string = "F-sharp"
    midi_CSharp:          string = "C-sharp"
    midi_FNote:           string = "F"
    midi_CNote:           string = "C"
    midi_GNote:           string = "G"
    midi_DNote:           string = "D"
    midi_ANote:           string = "A"
    midi_ENote:           string = "E"
    midi_BNote:           string = "B"
    midi_CFlat:           string = "C-flat"
    midi_GFlat:           string = "G-flat"
    midi_DFlat:           string = "D-flat"
    midi_AFlat:           string = "A-flat"
    midi_EFlat:           string = "E-flat"
    midi_BFlat:           string = "B-flat"

    midi_Minor: string = "minor"     // Minor key signature.

    font_Font:          string = "Font"                // Format name of an sfnt font.
    font_Tables:        string = "Tables"              // Group of the table directory.
    font_TablesDesc:    string = "what the rasterizer reads"     // Meaning of the table directory.
    font_Names:         string = "Names"               // Group of the naming table.
    font_Family:        string = "Family"              // Row giving the font family name.
    font_Subfamily:     string = "Subfamily"           // Row giving the style within the family.
    font_FullName:      string = "Full name"           // Row giving the complete font name.
    font_Version:       string = "Version"             // Row giving the font version string.
    font_Glyphs:        string = "Glyphs"              // Row counting the glyphs the font holds.
    font_UnitsPerEm:    string = "Units per em"        // Row giving the design grid size.
    font_Collection:    string = "Font collection"     // Format name of a collection of fonts.
    sig_Gzip:           string = "gzip stream"         // Names of the containers recognized by their leading bytes.
    sig_Bzip2:          string = "bzip2 stream"
    sig_Xz:             string = "XZ stream"
    sig_Zstd:           string = "Zstandard stream"
    sig_SevenZip:       string = "7-Zip archive"
    sig_Rar:            string = "RAR archive"
    sig_Cabinet:        string = "Windows cabinet"
    sig_Ole:            string = "OLE compound file"
    sig_Tar:            string = "TAR archive"
    sig_Pdf:            string = "PDF document"
    sig_PostScript:     string = "PostScript program"
    sig_Gif:            string = "GIF image"
    sig_Jpeg:           string = "JPEG image"
    sig_Bmp:            string = "BMP image"
    sig_Tiff:           string = "TIFF image"
    sig_Ogg:            string = "Ogg stream"
    sig_Flac:           string = "FLAC sound"
    sig_Mp3:            string = "MP3 sound"
    sig_Matroska:       string = "Matroska media container"
    sig_IsoMedia:       string = "ISO media container"
    sig_JavaClass:      string = "Java class"
    sig_Dalvik:         string = "Dalvik executable"
    sig_Sqlite:         string = "SQLite database"
    sig_Pdb:            string = "Program database"
    sig_Woff2:          string = "WOFF2 font"
    sig_Woff:           string = "WOFF font"
    fmt_Icon:           string = "Windows icon"         // Format name of an ICO file.
    fmt_Cursor:         string = "Windows cursor"       // Format name of a CUR file.
    rep_ImageNumber:    string = "Image %"              // Group of one image of an icon file; placeholder: its 1-based number.
    fmt_ImportLibrary:  string = "Import library"       // Format name of an archive of import stubs.
    fmt_StaticLibrary:  string = "Static library"       // Format name of an archive of objects.
    fld_Symbol:         string = "Symbol"               // Field naming an imported symbol.
    fld_Library:        string = "Library"              // Field naming the library a symbol comes from.
    fmt_MachOUniversal: string = "Mach-O universal"     // Format name of a fat Mach-O binary.
    fld_ChunkType:      string = "Chunk type"           // Field holding the four-letter name of a MIDI chunk.
    fld_Signature:      string = "Signature"            // Field holding the leading four-letter tag.
    fld_Text:           string = "Text"                 // Field holding a text chunk.
    fld_Version:        string = "Version"              // Field holding a format version.
    fld_Header:         string = "Header"               // Field covering the container header.
    fld_Modified:       string = "Modified"             // Field holding the last modification time of an entry.
    word_Image:         string = "image"                // One image of an icon file.
    word_Images:        string = "images"               // Several images of an icon file.
    ui_Name:            string = "Binary"
}

private const BinaryFrenchStringsName = "lang/fr/scope.binary.tweak"
private const BinaryFrenchStrings     = #include("../../../datas/lang/fr/scope.binary.tweak")

private var g_Texts: Gui.TextTable!{Texts}

// A decoder keeps the language snapshot it started with even when the GUI changes language while
// it is running. Only a borrowed pointer lives in TLS; the owning viewer waits for the worker
// before replacing that snapshot.
private tls var g_TextsOverride: maybe *const Texts

// Returns the visible strings of the binary viewer.
//
// A background decoder reads the snapshot its thread selected; every other caller reads the active
// language.
func texts()->*const Texts => g_TextsOverride orelse g_Texts.values()

// Makes `texts` the table [[texts]] returns on the calling thread.
//
// Passing `null` restores the shared table of the active language.
func setTextsOverride(texts: maybe *const Texts)
{
    g_TextsOverride = texts
}

// Registers this viewer's string table with the application.
//
// The embedded translation is published before the table is registered, so the viewer follows
// the language of the application around it. Calling this again is a no-op.
func registerTexts(app: *Application)
    where ends app
{
    app.resources.addEmbedded(BinaryFrenchStringsName, BinaryFrenchStrings)
    Gui.registerStrings!{Texts}(ref g_Texts, "scope.binary")
}

// Returns `count` followed by the noun in the form that count calls for.
func countText(count: u64, singular, plural: string)->String => Format.toString("% %", count, count == 1 ? singular : plural)

#run
{
    expect Gui.validateStrings!{Texts}(cast(string, BinaryFrenchStrings), requireComplete: true)
}
