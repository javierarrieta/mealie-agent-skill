#!/usr/bin/env python3
"""Bulk-import recipe text documents into Mealie via schema.org JSON-LD.

Usage:
  import_recipes.py --manifest manifest.json [--folder X] [--dry-run]
                    [--skip-pattern REGEX] [--workers N] [--limit N]

Manifest: JSON list of {"name", "path", "url", "local"} entries, where `local`
is a path to an exported .txt document (see references/drive-import.md for the
crawl/download/classify pipeline that produces it).

Dedupes against existing Mealie recipe names (alphanumeric-normalized), POSTs
create/html-or-json, then PATCHes a "Source doc" note with the entry URL (the
import endpoint drops notes). Writes import_report.json in the working
directory with a per-file outcome. Env: MEALIE_SKILL_DIR (skill root holding
scripts/mealie.sh + .mealie.env), MEALIE_IMPORT_WORKDIR (report/tmp dir).
"""
import json, os, re, subprocess, argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
from collections import Counter

SKILL = os.environ.get('MEALIE_SKILL_DIR') or os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MEALIE = os.path.join(SKILL, 'scripts', 'mealie.sh')
WS = os.environ.get('MEALIE_IMPORT_WORKDIR') or os.getcwd()

ING_HEADERS = re.compile(r'^\s*(ingredients?|ingredientes|para la (masa|salsa|mezcla)|for the)\b', re.I)
STEP_HEADERS = re.compile(r'^\s*(instructions?|instrucciones|preparaci[oó]n|preparacion|elaboraci[oó]n|elaboration|directions|method|mise en place|steps?)\b', re.I)
NOTE_HEADERS = re.compile(r'^\s*(notes?|notas|comentarios|tips?|lisa.s tips|trucs|conseils|astuces?|smarts?)\b', re.I)
SKIP_HEADERS = re.compile(r'^\s*(FOR MORE|RELATED|YOU MAY ALSO|TAMBI[EÉ]N\s|MORE RECIPES|WATCH (HOW|THE)|FOLLOW (ME|US)|READ (MORE|THE)|PIN IT|SHARE|SOURCE)\b', re.I)
BULLET = re.compile(r'^\s*[*\-•·▪]\s*')
STEP_MARKER = re.compile(r'^(STEP|PASO|STAGE)\s*\.?\s*\d+\s*\.?\s*$', re.I)
NUMBERED = re.compile(r'^\s*(\d{1,2})[\.\)]\s+')
URL_LINE = re.compile(r'^\s*(https?://\S+)\s*$')
QTY_HINT = re.compile(r'\b(\d+([./,]\d+)?|½|¼|¾|cups?|tbsp|tsp|gr|kg|ml|l|oz|cucharada|cucharilla|harina|aceite|sal|pimienta|dientes|lonchas)\b', re.I)
JUNK_LINE = re.compile(r'(\d+\s+(second|minute|hour)s?\s+of\b|from\s+\d+\s+votes|^\d+X\d+X\d*'
                       r'|(PREP|COOK|TOTAL)\s*TIME\s*:|SERVINGS?\s*:|US CUSTOMARY|\bMETRIC\b'
                       r'|^(READ|WATCH|SAVE|PIN|SHARE|ADVERTISEMENT|TABLE OF CONTENTS)\b|^\W*$)', re.I)
STEP_VERB = re.compile(r'^\s*(add|combine|heat|mix|stir|cook|bake|preheat|bring|pour|trim|cut|chop|slice|dice|mince|peel|wash|drain|rinse|season|garnish|serve|let|turn|remove|place|arrange|fold|whisk|beat|grease|line|spray|toss|roast|simmer|boil|fry|saut[eé]|rehogar|a[nñ]adir|calentar|mezclar|verter|cocinar|pelar|lavar|fre[ií]r|dorar|retirar|pochar|sofre[ií]r|envolver|batir|derretir|incerporar|incorporar|precalentar|poner|retirar)\b', re.I)
GENERIC_NAME = re.compile(r'^(recipe|receta|doc|document|untitled|sin t[ií]tulo|copia de.*|photo.*|image.*|new recipe.*|.*cathy torrecilla)$', re.I)

def clean(s):
    s = s.replace('\ufeff', '').replace('\r', '')
    return re.sub(r'[ \t]+', ' ', s).strip()

def title_ok(t):
    if not t or len(t.strip()) < 3: return False
    if JUNK_LINE.search(t): return False
    if not re.search(r'[A-Za-zÁÉÍÓÚÜÑáéíóúüñÇçèÉê]', t): return False
    return True

def is_ing_header(l):
    if ING_HEADERS.match(l): return True
    return len(l) < 60 and bool(re.search(r'\b(ingredients?|ingredientes)\b', l, re.I))

def is_step_like(item):
    if STEP_VERB.match(item): return True
    return len(item) > 90 and not re.match(r'^[\d½¼¾]', item)

def parse_doc(text, drive_name):
    lines = [clean(l) for l in text.split('\n')]
    lines = [l for l in lines if l]
    if not lines:
        return None

    url = None
    for l in lines:
        m = URL_LINE.match(l)
        if m: url = m.group(1); break
    if not url:
        m = re.search(r'https?://[^\s\)\]]+', text)
        if m and len(m.group()) < 150: url = m.group()

    # title: prefer the Drive file name (family-chosen); else first good line
    title = re.sub(r'\s+', ' ', re.sub(r'[_]+', ' ', drive_name)).strip()
    if not title_ok(title) or GENERIC_NAME.match(title):
        title = None
        for l in lines[:6]:
            if URL_LINE.match(l) or is_ing_header(l) or STEP_HEADERS.match(l): continue
            if len(l) <= 80 and title_ok(l) and not l.rstrip().endswith('?'):
                title = re.sub(r'\s+', ' ', l).strip(' -:–—')
                break
    if not title:
        title = (drive_name.strip() or 'Untitled recipe')[:120]

    ingredients, steps, notes = [], [], []
    mode = None
    for l in lines:
        if not BULLET.match(l) and not NUMBERED.match(l):
            if is_ing_header(l): mode = 'ing'; continue
            if STEP_HEADERS.match(l): mode = 'steps'; continue
            if NOTE_HEADERS.match(l): mode = 'notes'; continue
            if SKIP_HEADERS.match(l): mode = 'skip'; continue
        if mode == 'skip': continue
        if URL_LINE.match(l): continue
        if BULLET.match(l):
            item = BULLET.sub('', l).strip()
            if not item or len(item) >= 1000 or JUNK_LINE.search(item): continue
            if STEP_MARKER.match(item): mode = 'steps'; continue
            if mode == 'steps': steps.append(item)
            elif mode == 'notes': notes.append(item)
            elif mode == 'ing' and is_step_like(item): steps.append(item)
            elif mode is None and is_step_like(item) and len(item) > 60: steps.append(item)
            else: ingredients.append(item)
            continue
        m = NUMBERED.match(l)
        if m:
            steps.append(NUMBERED.sub('', l).strip()); mode = 'steps'; continue
        if JUNK_LINE.search(l): continue
        if mode == 'steps' and len(l) > 20:
            steps.append(l)
        elif mode == 'ing' and len(l) < 150:
            ingredients.append(l)
        elif mode is None and re.match(r'^[\d½¼¾]', l) and QTY_HINT.search(l) and len(l) < 120:
            ingredients.append(l)
        elif mode == 'notes':
            notes.append(l)

    if not steps:  # header-less docs: plain lines are the method
        for l in lines:
            if len(l) > 15 and not BULLET.match(l) and not NUMBERED.match(l) \
               and not URL_LINE.match(l) and not is_ing_header(l) \
               and not STEP_HEADERS.match(l) and not NOTE_HEADERS.match(l) \
               and not SKIP_HEADERS.match(l):
                steps.append(l)

    def dd(seq):
        seen, out = set(), []
        for x in seq:
            k = re.sub(r'[^a-z0-9]', '', x.lower())
            if k and k not in seen: seen.add(k); out.append(x)
        return out
    ingredients, steps, notes = dd(ingredients), dd(steps), dd(notes)

    if len(ingredients) < 2 or not steps:
        return None
    return {'name': title[:120], 'ingredients': ingredients, 'steps': steps,
            'url': url, 'notes': notes[:5]}

def to_jsonld(r):
    obj = {'@context': 'https://schema.org', '@type': 'Recipe',
           'name': r['name'], 'recipeIngredient': r['ingredients'],
           'recipeInstructions': r['steps']}
    if r['url']:
        obj['url'] = r['url']
        obj['description'] = f"Imported from family Google Drive. Source: {r['url']}"
    if r['notes']:
        obj['description'] = (obj.get('description', '') + ' | Notes: ' + ' '.join(r['notes']))[:500]
    return obj

def norm_name(n):
    return re.sub(r'[^a-z0-9áéíóúüñçèéê]', '', n.lower().replace('-', ' ')).strip()

def existing_names():
    """Normalized names of all existing recipes, paginated (one request is never enough)."""
    names, page = set(), 1
    while True:
        r = subprocess.run([MEALIE, 'get', f'/api/recipes?perPage=100&page={page}'],
                           capture_output=True, text=True, cwd=SKILL, timeout=120)
        try:
            d = json.loads(r.stdout)
        except Exception:
            break
        batch = d.get('items', [])
        names.update(norm_name(i['name']) for i in batch)
        if page >= d.get('total_pages', 1) or not batch:
            break
        page += 1
    return names

def clean_summaries(slug):
    """The schema.org importer stuffs step text (or a paraphrase) into
    instruction.summary; the UI renders summary as a heading above the text,
    so every step looks duplicated. Clear summaries after import — they are
    importer artifacts, not content. Step titles must be a few descriptive
    words at most (section labels); never full step text, never "Step N"."""
    try:
        r = subprocess.run([MEALIE, 'get', f'/api/recipes/{slug}'],
                           capture_output=True, text=True, cwd=SKILL, timeout=60)
        rec = json.loads(r.stdout)
        ins_list = rec.get('recipeInstructions') or []
        if not any((i.get('summary') or '').strip() for i in ins_list):
            return 'clean-ok'
        new_list = [{'id': i.get('id'), 'title': (i.get('title') or ''), 'summary': '',
                     'text': i.get('text') or '',
                     'ingredientReferences': i.get('ingredientReferences') or [],
                     'noteReferences': i.get('noteReferences') or [],
                     'durationSeconds': i.get('durationSeconds')} for i in ins_list]
        p = subprocess.run([MEALIE, 'patch', f'/api/recipes/{slug}',
                            json.dumps({'recipeInstructions': new_list}, ensure_ascii=False)],
                           capture_output=True, text=True, cwd=SKILL, timeout=60)
        return 'clean-ok' if p.returncode == 0 else 'clean-failed'
    except Exception:
        return 'clean-skipped'


def post_one(i, e, r):
    pf = f'{WS}/tmp_payload_{i}.json'
    with open(pf, 'w') as f:
        json.dump({'data': json.dumps(to_jsonld(r), ensure_ascii=False),
                   'includeTags': False, 'includeCategories': False}, f, ensure_ascii=False)
    try:
        proc = subprocess.run([MEALIE, 'post', '/api/recipes/create/html-or-json', f'@{pf}'],
                              capture_output=True, text=True, cwd=SKILL, timeout=180)
        code, out = proc.returncode, (proc.stdout or proc.stderr).strip()
    except subprocess.TimeoutExpired:
        code, out = 1, 'timeout'
    finally:
        try: os.remove(pf)
        except OSError: pass
    if code == 0:
        slug = out.strip('"')
        linked = 'no-url'
        if e.get('url'):
            try:
                p2 = subprocess.run(
                    [MEALIE, 'patch', f'/api/recipes/{slug}',
                     json.dumps({'notes': [{'title': 'Source doc', 'text': e['url']}]},
                                ensure_ascii=False)],
                    capture_output=True, text=True, cwd=SKILL, timeout=60)
                linked = 'ok' if p2.returncode == 0 else f'failed: {(p2.stderr or p2.stdout).strip()[:80]}'
            except Exception as ex:
                linked = f'failed: {ex}'
        summary_clean = clean_summaries(slug)
        return {**e, 'outcome': 'imported', 'slug': slug, 'name': r['name'],
                'n_ing': len(r['ingredients']), 'n_steps': len(r['steps']),
                'source_link': linked, 'summary_clean': summary_clean}
    return {**e, 'outcome': f'api-error: {out[:150]}', 'name': r['name']}

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--manifest', required=True,
                    help='JSON list of {name, path, url, local} entries')
    ap.add_argument('--folder', default=None,
                    help='only process entries whose path matches this folder')
    ap.add_argument('--skip-pattern', default=None,
                    help='regex; entries with a matching name/path are skipped '
                         "(e.g. 'libro' for book-reference sheets)")
    ap.add_argument('--dry-run', action='store_true')
    ap.add_argument('--limit', type=int, default=0)
    ap.add_argument('--workers', type=int, default=4)
    args = ap.parse_args()

    entries = json.load(open(args.manifest))
    todo, skipped = [], []
    for e in entries:
        if not e.get('local') or not str(e['local']).endswith('.txt'):
            continue
        if args.folder and (e.get('path') or '').strip('/') != args.folder.strip('/'):
            continue
        if args.skip_pattern and (re.search(args.skip_pattern, e.get('name') or '', re.I)
                                  or re.search(args.skip_pattern, e.get('path') or '', re.I)):
            skipped.append(e)
            continue
        todo.append(e)
    if args.limit: todo = todo[:args.limit]

    existing = set() if args.dry_run else existing_names()
    report, seen = [], set()

    parsed = []
    for i, e in enumerate(todo):
        try:
            text = open(e['local'], encoding='utf-8', errors='replace').read()
        except OSError as ex:
            report.append({**e, 'outcome': f'read-error: {ex}'}); continue
        r = parse_doc(text, e.get('name', ''))
        if not r:
            report.append({**e, 'outcome': 'unparseable'}); continue
        nn = norm_name(r['name'])
        if nn in existing or nn in seen:
            report.append({**e, 'outcome': f'skipped-duplicate: {r["name"]}', 'name': r['name']})
            continue
        seen.add(nn)
        parsed.append((i, e, r))

    if args.dry_run:
        for i, e, r in parsed:
            report.append({**e, 'outcome': 'dry-run-ok', 'parsed': r})
    else:
        done = 0
        with ThreadPoolExecutor(max_workers=args.workers) as ex:
            futs = {ex.submit(post_one, i, e, r): i for i, e, r in parsed}
            for fut in as_completed(futs):
                report.append(fut.result())
                done += 1
                if done % 10 == 0:
                    print(f'progress: {done}/{len(parsed)}', flush=True)

    for e in skipped:
        report.append({**e, 'outcome': 'skipped-book-ref'})

    with open(f'{WS}/import_report.json', 'w') as f:
        json.dump(report, f, indent=1, ensure_ascii=False)
    c = Counter(r['outcome'].split(':')[0] for r in report)
    print('DONE:', dict(c))
    for r in report:
        if not r['outcome'].startswith(('imported', 'dry-run', 'skipped-dup', 'skipped-book')):
            print(f"  [{r['outcome'][:60]}] {r['path']}/{r.get('name') or os.path.basename(r.get('local') or '?')}")

if __name__ == '__main__':
    main()