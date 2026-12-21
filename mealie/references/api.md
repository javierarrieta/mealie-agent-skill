# Mealie API — shared conventions

Verified against the `openapi.json` served by **Mealie v3.33.0** (fetched 2026-12-20).
Endpoint paths move between Mealie versions (cookbooks relocated in 2.0, for example).
If a path 404s, fetch `$MEALIE_URL/openapi.json` from the instance and check before
assuming the endpoint is gone.

## Auth

```
Authorization: Bearer $MEALIE_TOKEN
```

Tokens are long-lived and created in **Profile → API Tokens**. A token acts with the
full privileges of its user — treat it like a password. `scripts/mealie.sh` sets the
header for you.

`GET /api/households/self` returns the household the token's user belongs to
(`HouseholdOut`: `id`, `name`, `slug`, …). It is the cheapest "does my token work" probe.

**Web UI links** use `/g/<group-slug>/r/<recipe-slug>` (e.g.
`https://meals.example.org/g/home/r/my-recipe`), not `/recipes/<slug>` — the
latter 404s on v3.33.0. Get the group slug from `GET /api/households/<id>/groups`
or the group's own record when sharing links with the user.

## Pagination

List endpoints accept `page` and `perPage` (recipes default to 50; the generic
pagination schema defaults to 10 — **always pass `perPage` explicitly** when you want
more than a handful). Sort with `orderBy` + `orderDirection` (`asc`/`desc`).

**Query params are camelCase; response keys are snake_case.** `?perPage=100` works,
`?per_page=100` is *silently ignored* and you get the 50-item default back — the
envelope echoes `per_page: 50`, so check it when a list looks suspiciously short.
This asymmetry has bitten real bulk imports.

Every list response has the same envelope:

```json
{
  "page": 1,
  "per_page": 50,
  "total": 137,
  "total_pages": 3,
  "items": [ ... ],
  "next": "…|null",
  "previous": "…|null"
}
```

Work through `items`; use `total`/`total_pages` to decide whether to fetch more.
Never trust one oversized `perPage` to cover a whole collection — loop until
`page >= total_pages`:

```python
page, items = 1, []
while True:
    d = get(f'/api/recipes?perPage=100&page={page}')   # camelCase param!
    items += d['items']
    if page >= d['total_pages'] or not d['items']:
        break
    page += 1
```

## Filtering

Most list endpoints take `search` (free text) and `queryFilter` (structured).
Recipe search additionally takes `tags`, `categories`, `foods`, `tools` and
`requireAllTags`/`requireAllCategories`/`requireAllFoods`/`requireAllTools` booleans
for AND semantics instead of the default OR.

## Errors

Non-2xx responses carry a JSON body (`HTTPValidationError` with a `detail` field for
422s). `scripts/mealie.sh` prints it to stderr and exits 1. `204` means success with
an empty body — that is normal, not a failure.

## Update semantics — the one that bites

Mealie **replaces** array and text fields on update; it does not merge. A `PATCH`
carrying `recipeIngredient` with 5 lines against a recipe that has 12 deletes 7.
Before patching: `GET` the object, modify the full field, send the whole thing.

Method split by resource:

| Resource | Addressed by | Update method |
|---|---|---|
| Recipes | `slug` | `PATCH` / `PUT` |
| Meal-plan entries | integer `id` | `PUT` only |
| Shopping lists / items | UUID `id` | `PUT` |

## Identifiers

Recipes have both a UUID (`id`, used in meal-plan `recipeId` references and shopping
list recipe links) and a human-readable `slug` (used in recipe API paths).
Meal-plan entries are integer-id'd; shopping lists and items are UUID-id'd.
Always resolve ids/slugs with a `GET` first; never invent or guess one.

## Idempotency and safety

There is no undo and no dry-run on the API itself. The workflow that keeps this safe:

1. `GET` the current state.
2. Show the user the planned change.
3. Write.
4. `GET` again and verify.
