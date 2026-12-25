# Swag Scope Content Search Backlog

This backlog covers searching what files contain, rather than their names: a local index fed by
every reader, by text recognized in pictures, and by transcripts of sound and film. Recognition
and embeddings come from [std.neural.md](std.neural.md). Name search below a folder stays in
app.scope.024; search inside one open document stays with its viewer.

The index is private and local. It never leaves the machine, only covers folders the user
chooses, and can be removed in one action.

### app.scope.search.001 — Extract searchable text from every reader through one contract

- Tags: #feature #dedup #design #api #pdf #html #markdown #office
- Evidence: readers find text inside their own document (app.scope.viewers.017), but no reader
  hands its text to another component. A search across files needs one extraction contract
  rather than one per format.
- Next: define a bounded extraction call that each reader implements without a window, returning
  text runs with a location: page and position for paged formats, sheet and cell for spreadsheets,
  slide for presentations, member path for archives, and time for subtitles.
- Done when: text, code, Markdown, DOCX, ODT, RTF, PDF, EPUB, XLSX, ODS, PPTX, ODP and subtitle
  files return located text under a byte and time budget, and an archive member is extracted
  through the same call with its provenance.
- Related: app.scope.viewers.009, app.scope.viewers.020, app.scope.search.002

### app.scope.search.002 — Keep a local incremental index of chosen folders

- Tags: #feature #design
- Evidence: extracting text on every query would reread every file, so a search across a folder
  of documents needs a stored index.
- Next: store an inverted index with Unicode-normalized, case- and accent-folded terms in the
  application cache, keyed by path, size and modification time. Update only changed files and
  remove entries for deleted ones.
- Done when: the user chooses which folders are indexed, a restart resumes indexing where it
  stopped, changing one file reindexes only that file, and removing a folder or clearing the index
  deletes its stored data.
- Related: app.scope.search.001, app.scope.search.006

### app.scope.search.003 — Search the index from Explorer and open each result at its place

- Tags: #feature #optim #ui
- Evidence: a match is useful only if it opens at the page, cell, region or moment that
  contains it.
- Next: add a content scope beside app.scope.024's name search. Stream ranked results with an
  excerpt, highlight the terms, and open a result in its reader at the stored location with the
  match selected. Register `scope.search.query` and `scope.search.open` commands.
- Done when: a query returns results across formats in under 100 ms on a 10,000-document index,
  each result opens at its location in its reader, and the same query works from the Lens, the
  console and MCP.
- Related: app.scope.024, app.scope.search.002

### app.scope.search.004 — Index text recognized in pictures and scanned pages

- Tags: #feature #image #pdf
- Evidence: photos, screenshots and scanned PDF pages contain text that no reader extracts.
- Next: run std.neural.012 on pictures and on PDF pages without a text layer during background
  indexing, and store each line with its region so a result highlights it in the picture.
- Done when: searching a word visible in a photo or a scanned page finds it, the result opens
  with the region highlighted, and files without an installed recognition model are reported as
  not recognized rather than as empty.
- Related: std.neural.012, app.scope.image.018, app.scope.pdf.013

### app.scope.search.005 — Find pictures by describing them

- Tags: #feature #image
- Evidence: most photos contain no text; their names and metadata rarely describe them.
- Next: store a std.neural.013 embedding per picture and per video keyframe, and rank them by
  similarity to the embedding of a text query alongside term results.
- Done when: a query such as "sunset over the sea" returns matching photos from an indexed
  folder without any text in the files, and results show that they were matched by content.
- Related: std.neural.013, app.scope.035

### app.scope.search.006 — Index in the background without disturbing the user

- Tags: #feature #concurrency #ui #audio #video
- Evidence: transcription and recognition cost minutes of CPU per hour of media.
- Next: run indexing at low priority with a configurable worker count, pause it while a reader
  plays media or the machine runs on battery, and show progress, the current file and a pause
  control.
- Done when: indexing a folder never drops a frame in an open video, it can be paused and
  resumed across restarts, and the user can see what remains and why a file was skipped.
- Related: app.scope.viewers.004, app.scope.search.002

### app.scope.search.007 — Index transcripts of sound and film

- Tags: #feature #audio #video
- Evidence: speech in recordings and films is invisible to every search, and most personal
  videos have no subtitle track.
- Next: during background indexing, store the timed transcript that app.scope.audio.014 and
  app.scope.video.021 produce, or the text of an existing subtitle track, with each segment's
  start time.
- Done when: searching a spoken phrase finds the recording or film, the result opens playback
  at that moment, and the result says whether the text came from subtitles or from recognition.
- Related: std.neural.010, app.scope.audio.014, app.scope.video.021, app.scope.search.006
