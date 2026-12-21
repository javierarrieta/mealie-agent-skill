---
name: mealie
description: Manage a self-hosted Mealie recipe instance over its REST API — search recipes, import from URL/text/AI, build weekly meal plans, and create shopping lists. Use when the user mentions Mealie, recipes, recipe import, meal plans, weekly menus, or grocery lists backed by their Mealie server.
---

# Mealie

Talk to a Mealie instance through its REST API. All calls go through
`scripts/mealie.sh`, which handles auth and errors. Reads are safe; **writes hit the
live instance immediately and Mealie has no undo.**

## Setup

The script needs two values, from the environment or an env file in the working
directory (`$MEALIE_ENV`, then `.mealie.env`, then `.env`; mode 600, git-ignored
— never commit it, never print it). Only documented `MEALIE_*` keys (URL, token
aliases, timeout) are read from the file:

```sh
MEALIE_URL=https://meals.example.org     # base URL, no trailing slash
MEALIE_TOKEN=<token>                     # Mealie → Profile → API Tokens
MEALIE_TIMEOUT=120                       # optional, seconds (default 120)
```

`MEALIE_BASE_URL`, `MEALIE_API_TOKEN` and `MEALIE_API_KEY` are accepted as aliases.
Environment variables win over the file across the whole alias group. The env
file is resolved relative to the CURRENT WORKING DIRECTORY, not the script's
location — always `cd` into this skill directory before invoking it (or set
`MEALIE_ENV` to the file's absolute path); an absolute-path invocation from
elsewhere silently misses the env file and exits with "no base URL configured".
Verify the token works:

```sh
scripts/mealie.sh check
```

## Using the script

```sh
scripts/mealie.sh get      '/api/recipes?search=pasta&perPage=10'
scripts/mealie.sh post     /api/recipes/create/url '{"url":"https://example.org/recipe"}'
scripts/mealie.sh post     /api/recipes/create/html-or-json @recipe.json
scripts/mealie.sh patch    /api/recipes/my-slug @patch.json
scripts/mealie.sh get      /api/households/mealplans/42
scripts/mealie.sh put      /api/households/mealplans/42 @entry.json  # full editable body
scripts/mealie.sh delete   /api/households/mealplans/42 --yes
scripts/mealie.sh upload   /api/recipes/create/ai content='…' images=@photo.jpg
scripts/mealie.sh download /api/media/recipes/<uuid>/images/<file> pizza.jpg
```

Paths are relative to `/api`: `/recipes` and `/api/recipes` both work. Bodies are
inline JSON or `@file.json` (passed to curl by file reference, not through argv,
so large imports are fine); quote paths containing `?` or `&`. Output is
pretty-printed JSON on stdout; any non-2xx status (including redirects) exits
non-zero with the error body on stderr. `delete` and destructive `POST .../delete`
require `--yes`. `upload` sends multipart/form-data (`field=@file` uploads a file;
`field=@@literal` sends literal `@literal`); `download` writes raw bytes to a file.
Set `MEALIE_TIMEOUT` (seconds, default 120; environment or env file) for long imports.

## Route to the reference you need

Read only the file for the task at hand:

| Task | Read |
|---|---|
| Auth, pagination, error shapes, update semantics, version drift | `references/api.md` |
| Search, fetch, create, patch, duplicate, delete recipes; import from URL / HTML / JSON-LD / AI | `references/recipes.md` |
| Weekly meal plans: read a date range, create/update/delete entries, plan-a-week workflow | `references/mealplans.md` |
| Shopping lists: create a list, add a recipe's ingredients, check items off | `references/shopping.md` |
| Bulk-import from a shared document folder (public Drive, no OAuth): crawl, classify, parse, import, repair | `references/drive-import.md` |

## Safety rules

- **Read before write.** Updates/deletes: fetch the current object, show the user
  what will change, then write. Creates/imports also land immediately — show the
  proposed payload first. For a week of meal plans, list the proposed menu and get
  agreement before creating entries.
- **Deletes need explicit confirmation naming the object**, then `--yes`. Never
  delete a recipe unless the user asked for that recipe by name.
- **Updates replace, they do not merge.** `PATCH`/`PUT` on a recipe overwrites
  whole array fields (`recipeIngredient`, `notes`, …). Send the complete field,
  or you silently drop what you did not send.
- **Meal-plan entries use `PUT`, not `PATCH`**, and are addressed by integer `id`
  (from the list response), not by slug. Shopping lists and items are addressed by
  UUID `id` — resolve ids from a `GET`, never guess.
- After a batch of writes, re-read (e.g. `GET /api/households/mealplans?start_date=…`)
  and report what is actually there.
