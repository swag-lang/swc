#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Archive

using Core

// Provenance of a retained archive preview. Navigation uses logical names in the archive tree.
// Explicit extraction validates destination paths separately.
struct VirtualChild
{
    path:          String            // Fully qualified logical member path.
    parentPath:    String            // Logical path of the immediate archive, including nested archives.
    parentVersion: File.Version      // Revision of that archive's open file, including a materialized parent.
    member:        ZipEntry          // Normalized name, decoded size and codec metadata from the archive index.
    packedRange:   MemberRange       // Checked range in the immediate file when the member has a packed payload.
    budget:        PreviewBudget     // Route budget including this extraction.
}
