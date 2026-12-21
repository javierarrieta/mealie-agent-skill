# Recipes

All paths below are relative to `$MEALIE_URL/api` (the script accepts them with or
without the `/api` prefix). Verified against Mealie v3.33.0.

## Find and read

| What | Call |
|---|---|
| Search / list | `GET /recipes?search=<text>&perPage=<n>&page=<n>` |
| Filter by organizers | add `tags=`, `categories=`, `foods=`, `tools=` (comma-separated ids or slugs; `requireAllTags=true` etc. for AND) |
| One recipe, full | `GET /recipes/{slug}` → `RecipeOut` |

`RecipeOut` key fields: `id` (uuid), `name`, `slug`, `description`,
`recipeIngredient[]`, `recipeInstructions[]`, `tags[]`, `tools[]`, `image`,
`nutrition`, `notes`, `rating`, `orgURL`, `recipeCategory`, `settings`, `assets`.

`recipeIngredient[]` entries carry `food`, `unit`, `quantity`, `note`, `display`,
`referenceId`, `disableAmount` — the structured form Mealie's parser produces.

## Create

Minimal: `POST /recipes` with `{"name": "..."}` (`name` is the only required field).
For anything richer, prefer the import paths below — they fill ingredients,
instructions, image and organizer links in one call.

## Import — the four ways in

### 1. From a URL (scrape)

```
POST /recipes/create/url
{"url": "https://example.org/some-recipe", "includeTags": false, "includeCategories": false}
```

`url` required; the two booleans default false. 201 returns a JSON **string** —
the slug of the created recipe. 422/400 = the scraper could not parse the page;
`POST /recipes/test-scrape-url` with the same body reports what the scraper sees
without creating anything. Bulk variant: `POST /recipes/create/url/bulk` — returns
**202** with a `{"reportId": …}` and scrapes in the background.
Streaming variants (`/stream` suffix) exist for progress events; plain is fine.

### 2. From HTML or JSON-LD you already have

```
POST /recipes/create/html-or-json
{"data": "<html>…or schema.org JSON-LD…</html>", "includeTags": false, "includeCategories": false}
```

`data` is a **string** containing page HTML, a schema.org `Recipe` JSON-LD object,
or a complete Mealie recipe export (the API's own `RecipeOut` JSON imports with
full structure). Use this when you fetched and cleaned the page yourself, or when
generating a recipe from structured data. 201 returns the new recipe's slug (JSON string).
For large pages, put the request JSON in a file and pass `@payload.json` to
`scripts/mealie.sh post` (passed by file reference, not loaded into argv).

### 3. With Mealie's built-in AI

```
POST /recipes/create/ai          # multipart/form-data
  content=<free text or pasted recipe>
  url=<optional source url>
  images=<optional files>
  documents=<optional files>
  translateLanguage=<optional>
  createNewOrganizers=<optional bool>
```

**Requires an AI provider configured in the Mealie UI** (Group Settings → AI:
base URL, API key, model). It works with any OpenAI-compatible endpoint, local
models included. If the group has no provider, this 422s — configure it in the
UI first; there is no env var for it. This is Mealie doing the AI work itself;
you do not need your own model for it.

Through the script: `scripts/mealie.sh upload /api/recipes/create/ai content='…' images=@photo.jpg`.
`field=@file` uploads a file; `field=@@literal` sends literal `@literal`.

### 4. From a ZIP archive

`POST /recipes/create/zip` (multipart upload). The multipart field is `archive`
(per Mealie's OpenAPI schema at `$MEALIE_URL/openapi.json`):
`scripts/mealie.sh upload /api/recipes/create/zip archive=@archive.zip`.

## Non-web sources (shared folders, documents, PDFs)

A shared Drive folder, a PDF, or pasted text is not a web page — fetch and
extract the content first (public Drive links without OAuth: see `references/drive-import.md`; PDF text:
`ocr-and-documents` skill), then
pick the import path:

- **The document carries a source URL** (shared recipe docs are often clipped
  from a blog) → prefer `POST /recipes/create/url` with that URL: cleanest
  structure plus the original image. Probe with `test-scrape-url` first.
- **No source URL** → structure the extracted text yourself as schema.org
  JSON-LD and import via `POST /recipes/create/html-or-json` (`@payload.json`
  for anything large).
- **The user's copy has personal edits or notes** → import from the source URL,
  then PATCH the notes in (send the full `notes` array — updates replace).
- **Triage before promising anything**: mixed folders often contain link-only
  notes, empty docs, and photos of handwritten worksheets. Classify what each
  item actually is and agree the plan with the user before creating anything.

## Update

`PATCH /recipes/{slug}` with the fields to change. **Arrays replace, not merge** —
send the full `recipeIngredient` / `recipeInstructions` / `notes` you want the
recipe to end up with. `PUT` is the full-object variant.

## Duplicate and delete

- `POST /recipes/{slug}/duplicate` → 201, the copy.
- `DELETE /recipes/{slug}` — permanent, no undo. Confirm with the user by name first.

## Pitfalls (verified against v3.33.0, Dec 2026)

- **One language per recipe — the recipe's main language.** Family docs often
  mix languages (an English recipe carrying Spanish family notes; a Spanish
  recipe with an imported English step block). Keep each recipe in a single
  language — its main one (the dominant language of the body). Translate
  ingredient notes, family annotations, serving suggestions and stray steps
  into that language so the whole recipe reads consistently (verified Dec 2026:
  cottage-pie's Spanish notes → English, pork-chops' Spanish steps → English,
  tarte-au-bleu's Spanish note → French). Guardrails:
  - recipe-level text (notes, annotations, step text) is safe to translate;
  - food labels are shared library entries — translate a label only when it is
    used by a single recipe (e.g. "queso rallado" → "grated cheese"), and keep
    product/brand names as written ("pork steak" = a specific SuperValu item);
  - a genuinely mixed source (two overlapping recipe versions, product-name
    labels inside a foreign-language recipe) is a judgement call — surface it
    and ask rather than deleting or rewriting family content.

- **JSON-LD/HTML import drops some fields.** `create/html-or-json` maps name,
  ingredients, instructions and description, but silently drops `notes`,
  `recipeYield` and `totalTime` — PATCH those afterwards if they matter.
- **`notes` is a list of `{title, text}` objects** (not plain strings).
  PATCH replaces the whole list:
  `{"notes": [{"title": "Family notes", "text": "..."}]}`.
- **Some sites block the scraper** (e.g. yupitsvegan.com → "recipe_scrapers
  was unable to scrape this URL"). Fall back: fetch/extract the text yourself,
  structure it as schema.org Recipe JSON-LD, and use `create/html-or-json`.
- **Bulk imports from documents:** export Google Docs via
  `https://docs.google.com/document/d/<id>/export?format=txt` (works
  unauthenticated for public docs), PDFs via `uc?export=download`, then parse.
- **PATCH content uses object lists, not strings** (verified v3.33.0).
  `recipeIngredient` items: `{"quantity": 0.0, "unit": null, "food": null,
  "note": "<text>", "display": "<text>", "title": null, "originalText": null,
  "substitutions": [], "referenceId": "<uuid>"}`. `recipeInstruction` items:
  `{"durationSeconds": null, "id": null, "ingredientReferences": [],
  "noteReferences": [], "summary": null, "text": "<step>", "title": null}` —
  the two `*References` fields must be `[]`, sending `null` is a 422.
- **The schema.org importer duplicates step text into `summary`.** Importing
  `recipeInstructions` as plain strings makes Mealie store a copy (or a
  paraphrase) of each step in the instruction's `summary`; the UI renders
  `summary` as a heading above the text, so every step looks duplicated
  (verified: 63/102 imported recipes affected, Dec 2026). After import, GET
  the recipe and PATCH `recipeInstructions` with `summary: ""` — or send
  instruction objects with an explicit empty summary.
## Structuring ingredients (shopping-list quality)

Blob ingredients (see pitfall below) can be structured with Mealie's own NLP
parser plus human/agent review — verified live against a family instance,
Dec 2026:

```
POST /api/parser/ingredients   {"parser": "nlp", "ingredients": ["3 carrots, chopped (las hago antes al vapor)", ...]}
```

Returns `ParsedIngredient[]`: `{input, confidence{average,...}, ingredient}` —
quantity/unit/food/note split, annotations preserved in `note`, ~0.99 confidence
on clean lines. `parser` also accepts `brute` and `openai`. **Always review
the output**: the parser fuzzy-matches foods against the library and can pick
the wrong one ("diced tomatoes" → library food "Dried Tomatoes"), drops
"or X" alternatives, and mangles non-standard patterns ("750grs" with no
space, "X : cantidad" worksheet lines, quantity words like "few").

### Ingredient input schema (verified empirically, v3.33.x-generation)

| Field | Behaviour on `PATCH /api/recipes/{slug}` |
|---|---|
| `quantity` | number or `null` — both fine |
| `note` | plain string, preserved |
| `display` | **discarded on input** — auto-computed from quantity+unit+food+note; do not rely on it to preserve original text |
| `food` / `unit` | **only as `{id, name}` of an EXISTING library entry.** Name-only (`{"name": …}` or plain string) → server 500 `ValueError` (match-or-create path is broken). Missing `name` with an `id` → 422. |
| extra keys (`title`, `originalText`, `substitutions`, `referenceId`) | silently dropped |

Library endpoints: `GET /api/foods` and `GET /api/units` are readable;
**creating** entries (`POST /api/foods`, `POST /api/units`) is admin-only —
a member token gets 403. A fresh instance may have an almost empty unit
library (this one had 3: Unit/Can/Slice). So full structuring requires
pre-creating the food/unit library with an admin token first, then
referencing entries by `{id, name}`.

### Map-based workflow (control + safety)

1. Collect every ingredient blob (paginated recipe sweep), dedupe.
2. Parse uniques via `/api/parser/ingredients` (nlp).
3. Review + override into a **map file** (original → quantity/unit/food/note +
   confidence + flags) — human-checkable before anything is written; compound
   lines ("salt and pepper"), junk lines and instruction-lines get flagged,
   never silently restructured.
4. (Admin step) create missing food/unit library entries from the map —
   requires `group data management` permission on the API user
   (verified Dec 2026: 116 foods + 16 units created, 0 failures;
   member-only tokens get 403 on POST /api/foods and /api/units).
5. Treat flagged lines by source-doc context, never silently:
   - serving suggestions ("Servir con: X, Y, Z") -> recipe note
     (verbatim) AND add each named item as an ingredient line (no
     quantity, note "to serve") so garnishes reach the shopping list;
   - time markers / book refs -> recipe note (verbatim) and drop from
     ingredients;
   - compound real-ingredient lines ("salt and pepper, to taste")
     -> split into individual ingredients, details into `note`;
   - source typos/artifacts (stray single letters before a title)
     -> drop;
   - worksheet-style main-ingredient lines ("Pork : 2 stuffed
     (Irish Hampshire…, en SuperValu)") -> structure the ingredient,
     product/brand detail into `note`.
5. Apply per recipe: back up, PATCH the full `recipeIngredient` array with
   `{id, name}` references, re-read and verify.
6. Verify shopping-list rendering with a throwaway list, then delete it.

Never strip family annotations — move them to `note` verbatim.

- **String-imported ingredients become shopping-list blobs.** Importing
  `recipeIngredient` as plain strings stores each line whole in `note`/`display`
  with `quantity: 0` and `food: null`. Adding the recipe to a shopping list
  still works — one checkable item per ingredient — but every line shows the
  full text (family annotations ride along) and nothing merges across recipes
  (verified live, Dec 2026: 19/19 cottage-pie items landed as full-text
  blobs). Mealie's native format is `quantity` + a `unit` object from the unit
  library + a `food` label + `note` for annotations; the library is
  admin-only (`GET /api/admin/units`), but inline `{"name": "…"}` objects
  match-or-create (verified for shopping items). Options: Mealie's AI
  ingredient parser (needs an AI provider — an OpenAI-compatible LAN endpoint
  works), or a deterministic pass splitting leading quantity/unit and trailing
  parenthetical annotations into `note`. Never strip the family annotations —
  they are the point; move them to `note`, don't delete them.
- **Step titles must be a few descriptive words** (a section label from the
  source doc, e.g. "Preparamos el frosting", "Air Fry: 200º") — never the
  full step text and never sequence numbers ("Step 1", "Step 2"): Mealie
  numbers steps itself.
- **`create/html-or-json` mangles marker-like instruction strings.** Sending
  `"STEP 6"` as an instruction made the importer duplicate and misnumber the
  whole instruction list. Strip `STEP N` / `PASO N` label lines at parse time;
  send only real step text.
- **Repair workflow:** back up the recipe (GET → save JSON), re-parse the
  source document, PATCH `recipeIngredient`/`recipeInstructions`/`notes` in the
  object format above, then GET again and diff against the expected parse.
- **Source-link convention:** after importing from a document, PATCH a note
  `{"title": "<folder> source doc", "text": "<source URL>"}` so the recipe can
  always be traced back (imports drop notes).
- **Bulk-import discipline:** pilot one folder the user knows, verify every
  recipe against its source, and only then run the full batch. Dedupe by
  normalized name (alphanumeric-only compare), `--dry-run` first, keep a
  per-file report, and use ≤4 parallel workers.
- **Renaming a recipe regenerates its slug and breaks old links.** PATCHing
  `name` makes Mealie re-derive the slug from the new name (verified Dec 2026:
  "TARTA CON SQUASH Y PECANS" → "Tart with Squash and Pecans" moved the recipe
  from `/g/home/r/tarta-con-squash-y-pecans` to
  `/g/home/r/tart-with-squash-and-pecans`; the old URL 404s, and a direct
  `PATCH {slug: ...}` is ignored — the slug always follows the name). Before
  translating or renaming a title, warn the user the link will change, or get
  explicit ok for the new URL. This also applies to the single-language policy
  above: translating a Spanish title to English changes the recipe's URL.

## Images and assets

- `POST /recipes/{slug}/image` — upload an image (multipart) via
  `scripts/mealie.sh upload /api/recipes/{slug}/image image=@photo.jpg`.
- `POST /recipes/{slug}/assets/url` — attach a file by URL.
- `GET /media/recipes/{recipe_id}/images/{file_name}` — fetch stored media
  (note: keyed by recipe **uuid**, not slug); use
  `scripts/mealie.sh download /api/media/recipes/{recipe_id}/images/{file_name} out.jpg`.
