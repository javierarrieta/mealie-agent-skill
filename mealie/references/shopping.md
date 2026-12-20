# Shopping lists

Under `/api/households/shopping`. Lists and items are addressed by **UUID `id`**
(resolve from a `GET`; never guess). Verified against Mealie v3.33.0.

## Lists

| What | Call |
|---|---|
| List all lists | `GET /households/shopping/lists` |
| One list **with its items** | `GET /households/shopping/lists/{list_id}` → `ShoppingListOut` (includes `listItems[]`) |
| Create | `POST /households/shopping/lists` `{"name": "Week 52"}` |
| Rename / update | `PUT /households/shopping/lists/{list_id}` |
| Delete a list (and its items) | `DELETE /households/shopping/lists/{list_id}` |

`ShoppingListOut` key fields: `id`, `name`, `listItems[]`, `labelSettings`,
`recipeReferences`, `extras`.

## The meal-plan → shopping-list bridge

The single most useful call for weekly menus — adds **every ingredient of a
recipe** to a list in one shot:

```
POST /households/shopping/lists/{list_id}/recipe/{recipe_id}
{"recipeIncrementQuantity": 1}
```

- Both path ids are UUIDs: the list's `id`, and the recipe's `id` (not slug).
- Body is optional; `recipeIncrementQuantity` (default 1) multiplies quantities —
  set it to the `recipeScale` you planned, or omit and scale afterwards.
- You can override individual ingredients by passing `recipeIngredients[]`
  (structured `RecipeIngredient-Input` objects) in the same body.
- 200 returns the updated list **with all items** — read `listItems` from the
  response to confirm what landed.
- Remove a recipe's items again (destructive POST; `--yes` required):
  `scripts/mealie.sh post /api/households/shopping/lists/{list_id}/recipe/{recipe_id}/delete --yes`.

So "build the week's groceries" is: read the meal-plan range → for each linked
recipe, one POST to the bridge → report the resulting list.

## Items

| What | Call |
|---|---|
| Add one | `POST /households/shopping/items` |
| Add many | `POST /households/shopping/items/create-bulk` (body: **array** of the same shape) |
| Read / update / delete one | `GET` / `PUT` / `DELETE /households/shopping/items/{item_id}` |
| Bulk update (e.g. check off a whole category) | `PUT /households/shopping/items` with an array body |

Create shape (`ShoppingListItemCreate`):

```json
{
  "shoppingListId": "<uuid, required>",
  "food": {"name": "Tomaten"},
  "quantity": 500,
  "unit": {"name": "g"},
  "labelId": null,
  "checked": false,
  "display": "",
  "note": null
}
```

- `food` accepts an inline object (`{"name": …}` — Mealie matches or creates the
  food) or omit it and use `foodId` for an existing food's uuid. Same pattern for
  `unit` / `unitId`.
- `display` is the free-text line as an alternative to structured food+quantity —
  simpler, but not linkable and not mergeable with recipe ingredients.
- `labelId` references a shopping-list label (aisle/zone); `labelSettings` on the
  list define the palette. Optional.
- Checking something off in the shop = `GET` the item, set `checked` to `true`,
  then `PUT` the complete item back (updates replace).
