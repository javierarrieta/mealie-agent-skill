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

## Update

`PATCH /recipes/{slug}` with the fields to change. **Arrays replace, not merge** —
send the full `recipeIngredient` / `recipeInstructions` / `notes` you want the
recipe to end up with. `PUT` is the full-object variant.

## Duplicate and delete

- `POST /recipes/{slug}/duplicate` → 201, the copy.
- `DELETE /recipes/{slug}` — permanent, no undo. Confirm with the user by name first.

## Images and assets

- `POST /recipes/{slug}/image` — upload an image (multipart) via
  `scripts/mealie.sh upload /api/recipes/{slug}/image image=@photo.jpg`.
- `POST /recipes/{slug}/assets/url` — attach a file by URL.
- `GET /media/recipes/{recipe_id}/images/{file_name}` — fetch stored media
  (note: keyed by recipe **uuid**, not slug); use
  `scripts/mealie.sh download /api/media/recipes/{recipe_id}/images/{file_name} out.jpg`.
