# Bulk import from a shared document folder (public Google Drive, no OAuth)

Workflow for importing a bulk recipe archive that is shared by link (e.g. a
public Google Drive folder of Docs/PDFs) into Mealie. Verified end-to-end
against Mealie v3.33.0, Dec 2026, on a 524-file family archive; a 12-recipe
pilot was reviewed recipe-by-recipe before the full run.

## When to use

- The user points at a shared cloud folder of recipes instead of individual
  URLs, and no Google/Microsoft OAuth is set up.
- The items are shared "anyone with the link" (folder links usually carry a
  `resourcekey` parameter).

## Pipeline

1. **Crawl the folder tree.** `GET
   https://drive.google.com/embeddedfolderview?id=<FOLDER_ID>&resourcekey=<RK>`
   returns server-rendered HTML with one `<div class="flip-entry"
   id="entry-<ID>">` per item: folders link to `/drive/folders/<id>` (often
   with their own `resourcekey`), files to `/file/d/<id>/view`,
   `/document/d/<id>/edit`, or `uc?...`. The unauthenticated Drive REST API
   rejects everything (`Permission denied on the service`), so folderview is
   the only no-auth route. Recurse into subfolders, passing each folder's own
   resourcekey. Be polite: ~0.5–1 s between fetches. Report folders that parse
   to zero entries — they are either genuinely empty or not shared with the
   link; ask the user rather than guessing.
2. **Download everything** and keep a manifest `[{name, path, url, local}]`
   (Drive file name, folder path, source URL, local file):
   - Google Docs: `https://docs.google.com/document/d/<id>/export?format=txt`
     (unauthenticated works for link-shared docs; 401 = not shared — hand the
     user the link and move on).
   - Other files: `https://drive.google.com/uc?export=download&id=<id>`;
     PDFs keep their binary (extract text with the `ocr-and-documents` skill).
   - Record failures per file; they become a report section, not silence.
3. **Classify before importing.** Mixed folders contain link-only bookmarks,
   empty docs, photos of handwritten notes, and videos next to real recipes.
   Split into: recipe-like / maybe-recipe / notes / images / link-collections /
   empty. Agree the plan with the user before creating anything in Mealie.
4. **Parse the exported text** into schema.org Recipe JSON-LD. Rules that
   survived a 12-recipe pilot (implemented in `scripts/import_recipes.py`):
   - **Title:** prefer the file name (usually human-chosen); fall back to the
     first non-header, non-URL line; reject junk titles (single characters,
     blog headings, lines ending in "?").
   - **`* STEP 6`-style markers are labels, never steps.** Strip them and use
     them only to confirm the method section. Mealie's importer mangles
     instruction lists that contain marker strings.
   - **Bullets are steps inside an ingredients section when** they start with a
     cooking verb (add/combine/heat/…/añadir/mezclar/…/mélanger/…) **or** run
     longer than ~90 chars — but quantity-led long bullets with parenthetical
     personal notes are ingredients; keep the notes, they are gold.
   - **Web-page pastes carry garbage** ("4.96 from 254 votes", "1 second of
     49 seconds", "PREP TIME:", "1X2X3X…METRIC"): filter ingredient candidates
     with a junk regex before importing.
   - **Header-less docs:** if no steps were found, the plain (non-bullet) lines
     after the ingredient block are the method.
   - **Step titles:** only short descriptive labels lifted from the source
     doc (e.g. "Preparamos el frosting", "La bonne température") — never the
     step's full text, never a "Step N" sequence. The importer duplicates step
     text into `summary`; `import_recipes.py` strips summaries after import.
   - **Dedupe** ingredients/steps/notes by alphanumeric-normalized comparison.
5. **Import** with `scripts/import_recipes.py`:

   ```
   ./scripts/import_recipes.py --manifest manifest.json [--folder X] [--dry-run]
                               [--skip-pattern 'libro'] [--workers 4]
   ```

   It dedupes against existing Mealie names, POSTs `create/html-or-json`, then
   PATCHes a source-doc note with the manifest URL (the import endpoint drops
   notes). Always `--dry-run` first; the run writes `import_report.json` with
   a per-file outcome (imported / skipped-duplicate / unparseable / errors).
6. **Verify and repair.** For a pilot folder, compare every imported recipe
   against a fresh parse of its source doc (ingredient/step sets + junk scan)
   and PATCH mismatches in the object format documented in
   `references/recipes.md`. Back up each recipe (GET → JSON file) before the
   first repair PATCH.

## Pitfalls

- folderview is HTML, not JSON; there is no public API route without OAuth.
- `export?format=txt` on a non-shared doc returns an HTML 401 page (~9 KB),
  not an error JSON — detect and report, don't retry forever.
- A spreadsheet catalog of the same archive often holds the real hyperlinks
  (CSV export drops them; parse `xl/worksheets/_rels/sheet1.xml.rels` from the
  xlsx). Book references without accessible books make good stub entries with
  the family's comments as notes.
- Keep each recipe in its original language; Mealie has no per-recipe language
  field (see `references/recipes.md`).

## Ingredient structuring (optional, post-import)

Blob ingredients from string imports work in shopping lists but stay verbose and never merge across recipes. Structure them with the Mealie NLP parser + review workflow documented in `references/recipes.md` ("Structuring ingredients"). Requires admin access to pre-create the food/unit library.
