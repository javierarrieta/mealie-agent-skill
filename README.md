# mealie-agent-skill

An agent skill for driving a self-hosted [Mealie](https://mealie.io) instance
over its REST API: search and update recipes, import from URL / HTML / AI,
compose weekly meal plans, and build shopping lists.

No MCP server, no extra container — just a `SKILL.md`, distilled API
references, and a thin authenticated `curl` wrapper. The endpoint details
were verified against a live Mealie v3.33.0 instance's own `openapi.json`,
not guessed from docs or the demo server.

## Install

Point your agent's skill loader at the `mealie/` directory: clone this repo,
then symlink or copy `mealie/` into your skills directory (e.g.
`~/.pi/agent/skills/mealie` or `~/.claude/skills/mealie`).

## Setup

The skill never contains a token. Provide credentials via environment or a
git-ignored `.mealie.env` in the working directory (mode 600); `.mealie.env`,
then `.env`, in the working directory are read unless `MEALIE_ENV` points
elsewhere:

    MEALIE_URL=https://meals.example.org
    MEALIE_TOKEN=<token>        # Mealie → Profile → API Tokens

`MEALIE_BASE_URL`, `MEALIE_API_TOKEN` and `MEALIE_API_KEY` are accepted as
aliases; environment variables win over the file. Verify with:

    mealie/scripts/mealie.sh check

## Layout

    mealie/SKILL.md                router: setup, safety rules, which reference to read
    mealie/references/api.md       auth, pagination, errors, update semantics
    mealie/references/recipes.md   search/read/create/update + the four import paths
    mealie/references/mealplans.md weekly menus: date ranges, entries, plan-a-week workflow
    mealie/references/shopping.md  lists, items, the meal-plan → shopping-list bridge
    mealie/scripts/mealie.sh       the wrapper: check/get/post/put/patch/delete/upload/download

## Safety

Writes hit the live instance immediately and Mealie has no undo. The skill
instructions require read-before-write, explicit confirmation for deletes, and
showing the payload for creates/imports; the wrapper itself enforces `--yes` for
`delete` and destructive `POST .../delete`, and warns that updates replace whole
array fields rather than merging.

## Version note

Distilled from Mealie v3.33.0. If an endpoint 404s after an upgrade, fetch
`$MEALIE_URL/openapi.json` and re-check the path before assuming it is gone —
`references/api.md` says the same.

## License

MIT — see [LICENSE](LICENSE).
