# Meal plans — the weekly menu

Meal plans live under `/api/households/mealplans` and belong to the token's
household. Entries are addressed by **integer `id`** and updated with **`PUT`**
(there is no `PATCH` for them). Verified against Mealie v3.33.0.

## Read

| What | Call |
|---|---|
| A date range | `GET /households/mealplans?start_date=2026-12-21&end_date=2026-12-27&perPage=50` |
| Today | `GET /households/mealplans/today` |
| One entry | `GET /households/mealplans/{id}` |
| Random idea | `GET /households/mealplans/random` |

Dates are `YYYY-MM-DD`. Each entry (`PlanEntryOut`):

```json
{
  "id": 42,
  "date": "2026-12-21",
  "endDate": null,
  "entryType": "dinner",
  "title": "Spaghetti aglio e olio",
  "text": "",
  "recipeId": "…uuid…",
  "recipeScale": 1,
  "position": 0,
  "recipe": { "name": "…", "slug": "…", "image": "…" }
}
```

`entryType` is one of: `breakfast`, `lunch`, `dinner`, `side`, `snack`, `drink`,
`dessert` (default `breakfast`). An entry is either linked to a recipe
(`recipeId` set, `recipe` object populated) or free text (`title`/`text`, no
recipe) — "leftovers", "eat out" are legitimate entries.

## Create

```
POST /households/mealplans
{"date": "2026-12-21", "entryType": "dinner", "recipeId": "<uuid>", "recipeScale": 1}
```

or free text:

```
{"date": "2026-12-23", "entryType": "lunch", "title": "Leftovers", "text": ""}
```

`date` is the only required field; `endDate` (multi-day entries) optional. 201
returns the created entry. **`recipeId` is the recipe's UUID (`RecipeOut.id`),
not its slug** — resolve it with `GET /recipes/{slug}` first.

`recipeScale` scales the linked recipe's ingredient quantities (2 = double).

## Update and delete

- `PUT /households/mealplans/{id}` — full `PlanEntryUpdate` body; same fields as
  create plus `position`. Send the full editable body: GET the entry, then copy/edit
  its editable fields (not `id` or the nested `recipe` object) and
  `scripts/mealie.sh put /api/households/mealplans/{id} @entry.json`.
- `DELETE /households/mealplans/{id}` — removes that one entry. No undo; pass `--yes`.
- `PUT /households/mealplans/reorder` — body is an **array** of entries with their
  new `position`s; only needed for same-day ordering.

## Planning a week — the workflow

1. **Read the range first** (`start_date`/`end_date`) so you build on what exists
   instead of double-booking days.
2. **Pick candidates**: `GET /recipes?search=…` or browse tags/categories; note each
   recipe's `id` (uuid) and check `recipeServings` against how many you cook for.
3. **Propose the menu to the user** as a table (day × meal type) and get agreement
   before writing — this is many small writes with no undo.
4. **Create entries** one `POST` per meal. Prefer linked recipes (`recipeId`) over
   free text so the shopping-list bridge works.
5. **Verify**: re-read the range and report what is actually stored.
6. Optionally build the shopping list from the plan — see `shopping.md`.
