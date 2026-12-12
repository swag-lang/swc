# Swag File Store

**Swag File Store** is Core's database-like catalog for collections of `.scc` items. Its short
name is **File Store** and its API lives in `Core.FileStore`. Every item keeps a permanent GUID and
physical path. Its user-facing name and folder membership are resolved through the catalog.

## Stable storage and virtual folders

An item is stored as `objects/<first hex digit>/<second hex digit>/<guid>.scc` below the collection
root. The two GUID nibbles spread files over 256 leaf directories. The path never changes when an
item is renamed or moved. `FileStore.itemPath` computes this path.

Each item stores a `parentId` GUID; no virtual path is duplicated in descendants. The null GUID
means the virtual root; any other parent must identify a folder item. A folder is an SCC item
with `isFolder=true`, so it has its own stable ID
and can exist without children. Folder items contain only the standard File Store metadata
chunks. Files and folders with the same parent are returned by `Catalog.listFolder(parentId)`.

Renaming or moving a folder updates only that folder's user-info chunk and catalog record. Its
children continue to point to the folder GUID, so no descendant SCC files need edits. A folder
cannot be deleted while it has children. `Catalog.displayPath(id)` resolves a user-facing path by
following the folder chain when a caller needs one.

## SCC contents and dependency references

Each SCC item has one required user-info chunk, one required mutable reference-index chunk, and
any number of payload chunks. A reference records the target GUID and its exact chunk ID and byte
offset. Referenced payloads must be uncompressed and marked `Scc.ChunkFlags.Mutable`; the owner
format must permit an in-place GUID update at that location. Reference changes write only the
GUID bytes and one checksummed copy of the reference slot. A dual-copy slot lets the reader
recover from interruption between those writes. Adding a reference uses a free slot; when all
reserved slots are occupied, the reference chunk grows through a streamed atomic rewrite.

User-facing tags and type-specific `indexData` live in the user-info chunk. Item formats can also
publish typed `IndexedProperty` values for direct catalog filtering, such as image width, height,
or format.

## Catalog and database-style queries

The root `catalog.sfs` file is a Core-owned binary database. It stores a CRC-protected header and
append-only, CRC-protected item records. Compaction writes a checkpoint to a replacement file.
Opening maps the file for reading and rebuilds in-memory hash indexes for GUID, normalized name,
tag, direct parent-child membership, exact typed property, incoming references, missing targets,
and missing parent folders. Query methods use these indexes without opening SCC files. `Catalog.find`
returns an item summary with its type-specific index data and outgoing references.

GUID lookup, exact name/tag/property lookup, direct folder listing, and direct dependency lookup
are hash-indexed. The catalog also uses a hash lookup to check name uniqueness within a folder.
Query and folder listing results have no guaranteed order. Name and tag comparisons are case-folded
using Core's Latin-1 casing rules.
Property values are typed (text, signed integer, unsigned integer, float, or boolean) and compare
exactly; range queries are not provided. `incomingReferences(target)` returns direct source items,
and `outgoingReferences(source)` returns direct targets. `dependencies(id)` and `dependents(id)` walk
the transitive graph once per item, including cycles safely. `missingTargets()` lists referenced
GUIDs without items; `missingParents()` lists parent GUIDs that are missing or identify non-folder
items.

## Opening and keeping the catalog current

Use `Catalog.open(root)` to load `catalog.sfs`; if it is missing, corrupt, or outdated, File Store
scans the sharded tree and rebuilds it. `Catalog.createFolder(name, parentId)` creates an empty folder
item. `Catalog.createFile(name, parentId)` creates an empty file item, while the `UserInfo` overload
accepts initial tags and indexed properties. Use
`Catalog.rename(id, name, parentId)` to rename or move either item while updating its catalog indexes.
`Catalog.addTag` and `Catalog.removeTag` update one item's searchable tags without disturbing its
properties or type-specific index data. Both operations use the same case comparison as tag queries.
`Catalog.refreshItem(id)` checks one stable path, and `Catalog.refresh()` performs a full
reconciliation to find changed files and remove deleted entries. Call `refreshItem(id)` after
external item edits when the open catalog must see them.

`Catalog.delete(id)` refuses to delete an item with incoming references. Pass `force: true` when
deletion is intentional; the catalogue then reports the remaining target GUID through
`missingTargets()`. Folders must be empty before deletion.

Use `Catalog.rebuild()` to regenerate the database from SCC files. A failed rebuild preserves the
open snapshot. Full scans are intended for first creation, explicit reconciliation, or repair.
Normal open loads the saved catalog without scanning the object tree.

The catalog is process-local while open. Coordinate writes from a single process and call
`refreshItem` or `refresh` after edits made by other processes. SCC mutable payloads rely on the
owning payload format for integrity outside the reference-slot CRCs.
