"""Build strict MkDocs, then inspect rendered links, assets, search inventory, and doc policy."""
from html.parser import HTMLParser
from pathlib import Path
import json
import re
import subprocess
import sys
from urllib.parse import unquote, urlsplit

from docs_contract import audit_docs, CONTENT, DIRECTIVE, FENCE
from fp_tools.runtime import ROOT

INTERNAL_DIRS = frozenset({'architecture', 'theory', 'format', 'contributing', 'downloads'})
JARGON_PATTERNS = (
    (re.compile(r'\bAppendix\s+[A-Z](?:\.\d+)+\b'), 'internal appendix citation'),
    (re.compile(r'\bDefinition\s+[A-Z]-\d+[a-z]?\b'), 'internal definition code'),
    (re.compile(r'\bProposition\s+[A-Z]-\d+[a-z]?\b'), 'internal proposition code'),
    (re.compile(r'\((?:XG\d+|G\d+(?:[–-]G\d+)?|H-\d+[–-]H-\d+|F-\d+|P-\d+)\)'), 'internal spec/gate tag'),
    (re.compile(r'\b(?:TODO|FIXME|XXX|TBD)\b'), 'unfinished placeholder'),
)
PRIVATE_RENDERED = re.compile(r'(?<![\w./-])_(?:[A-Z][A-Za-z0-9_]*|_disambiguate)\b')
MAX_API_TOC_ITEMS = 45


class Page(HTMLParser):
    def __init__(self, text):
        super().__init__()
        self.ids = set()
        self.links = []
        self.feed(text)

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if 'id' in attrs:
            assert attrs['id'] not in self.ids, f'Duplicate HTML id: {attrs["id"]}'
            self.ids.add(attrs['id'])
        for name in ('href', 'src'):
            if name in attrs:
                self.links.append(attrs[name])


def site_prefix():
    """The path the site is served under, from `site_url` (`/fp_mojo/`), or `/`."""
    found = re.search(r'^site_url:\s*(\S+)', (ROOT / 'mkdocs.yml').read_text(), re.M)
    return urlsplit(found[1]).path.rstrip('/') + '/' if found else '/'


def audit_policy(site=None, root=ROOT):
    """Enforce Spellbound Mojo documentation policy on nav, Markdown, api.json, and rendered HTML."""
    # S5: Architecture and Contributing must come after Tutorials and API reference.
    mkdocs_lines = (root / 'mkdocs.yml').read_text().splitlines()
    in_nav, sections = False, []
    for line in mkdocs_lines:
        if re.match(r'^nav:\s*$', line):
            in_nav = True
            continue
        if in_nav:
            if line and not line.startswith((' ', '\t', '-')):
                break
            m = re.match(r'^\s{0,2}-\s+([^:]+):', line)
            if m:
                sections.append(m.group(1).strip().strip('"\'').lower())

    def pos(keywords):
        return next((i for i, s in enumerate(sections) if any(k in s for k in keywords)), None)

    arch, contrib = pos(('architecture',)), pos(('contributing',))
    api_sec, tut = pos(('api reference', 'reference')), pos(('tutorial',))
    assert arch is None or api_sec is None or arch > api_sec, 'Architecture must appear below API reference in mkdocs.yml'
    assert arch is None or tut is None or arch > tut, 'Architecture must appear below Tutorials in mkdocs.yml'
    assert contrib is None or api_sec is None or contrib > api_sec, 'Contributing must appear below API reference in mkdocs.yml'

    # S2 & S3: Zero internal jargon on user-facing pages; key info above `<!-- api: ... -->`.
    user_pages = [(root / 'README.md', Path('README.md'))] + [
        (p, p.relative_to(root / 'docs/content'))
        for p in sorted((root / 'docs/content').rglob('*.md'))
    ]
    for path, rel in user_pages:
        if any(part in INTERNAL_DIRS for part in rel.parts):
            continue
        text = path.read_text()
        prose = ''.join(part if i % 2 == 0 else '' for i, part in enumerate(FENCE.split(text)))
        for pat, label in JARGON_PATTERNS:
            found = pat.search(prose)
            assert not found, f'Forbidden {label} `{found.group(0)}` in {rel}'
        if 'reference' in rel.parts and rel.name != 'index.md':
            api_m = re.search(r'<!--\s*api:\s*[^>]+-->', prose)
            if api_m:
                after = [l for l in prose[api_m.end():].splitlines() if l.strip()]
                assert len(after) <= 25, f'Key info buried below `<!-- api: ... -->` in {rel} ({len(after)} trailing lines)'

    # D3/D4/D5: Check api.json docstrings for `Self.`, private identifiers, jargon, and filler.
    api = json.loads((root / 'docs/api.json').read_text())
    self_re = re.compile(r'\bSelf\.[A-Za-z_]\w*\b')
    filler_ret = re.compile(r'^(?:the\s+)?(?:result|value|output|return\s+value|answer)\.?$', re.I)

    def check_doc(sym, summary, desc, args, ret_doc, raises_doc):
        blob = '\n'.join(filter(None, [summary, desc, '\n'.join(d for _, d in args), ret_doc or '', raises_doc or '']))
        assert not self_re.search(blob), f'Docstring for {sym} leaks `{self_re.search(blob).group(0)}`'
        assert not PRIVATE_RENDERED.search(blob), f'Docstring for {sym} leaks private identifier `{PRIVATE_RENDERED.search(blob).group(0)}`'
        for pat, label in JARGON_PATTERNS:
            assert not pat.search(blob), f'Docstring for {sym} contains {label} `{pat.search(blob).group(0)}`'
        assert not (ret_doc and filler_ret.match(ret_doc.strip())), f'Filler Returns docstring on {sym}: {ret_doc}'

    for full, entry in api['entries'].items():
        if entry['kind'] == 'function':
            for o in entry['overloads']:
                check_doc(full, o['summary'], o['description'], [(a['name'], a.get('description', '')) for a in o['args']],
                          (o['returns'] or {}).get('doc', ''), o['raises_doc'])
        else:
            check_doc(full, entry['summary'], entry['description'], [], '', '')
            for mname, ovs in entry.get('methods', {}).items():
                for o in ovs:
                    check_doc(f'{full}.{mname}', o['summary'], o['description'],
                              [(a['name'], a.get('description', '')) for a in o['args']],
                              (o['returns'] or {}).get('doc', ''), o['raises_doc'])

    # S6 & S7: Rendered API reference HTML checks (no leaked private IDs in API sections; bounded TOC).
    max_toc = 0
    if site and site.is_dir():
        for html_file in sorted((site / 'reference').rglob('*.html')):
            text = html_file.read_text()
            toc_m = re.search(r'<aside class="page-toc"[^>]*>(.*?)</aside>', text, re.S)
            if toc_m:
                toc_items = len(re.findall(r'<li>', toc_m.group(1)))
                max_toc = max(max_toc, toc_items)
                assert toc_items <= MAX_API_TOC_ITEMS, (
                    f'Right-hand TOC on {html_file.relative_to(site)} has {toc_items} items (limit {MAX_API_TOC_ITEMS})'
                )
            # Check generated API body (strip embedded `.example` source blocks).
            main_m = re.search(r'<main\b[^>]*>(.*?)</main>', text, re.S)
            body = main_m.group(1) if main_m else text
            body = re.sub(r'<div class="example".*?</div>\s*</div>\s*</div>', '', body, flags=re.S)
            body = re.sub(r'\s(?:href|src)="[^"]*"', '', body)
            body = re.sub(r'<[^>]+>', ' ', body)
            leaks = sorted(set(PRIVATE_RENDERED.findall(body)))
            assert not leaks, f'Leaked private identifier(s) in {html_file.relative_to(site)}: {leaks}'
    return dict(max_api_toc_items=max_toc, policy_passed=True)


def audit_site(site, prefix='/'):
    pages = {p: Page(p.read_text()) for p in site.rglob('*.html')}
    checked = 0
    for path, page in pages.items():
        for link in page.links:
            url = urlsplit(link)
            if url.scheme or url.netloc:
                continue
            if url.path.startswith('/'):
                # Absolute paths, as in the 404 page, start with the served prefix.
                assert url.path.startswith(prefix), f'Link outside the site: {path}: {link}'
                target = (site / unquote(url.path[len(prefix):])).resolve()
            else:
                target = (path.parent / unquote(url.path)).resolve() if url.path else path
            if target.is_dir():
                target = target / 'index.html'
            assert target.is_relative_to(site), f'Link escapes site: {path}: {link}'
            assert target.is_file(), f'Missing site target: {path}: {link}'
            if url.fragment and target in pages:
                assert unquote(url.fragment) in pages[target].ids, f'Missing anchor: {path}: {link}'
            checked += 1
    search = json.loads((site / 'search/search_index.json').read_text())
    indexed = {d['location'].split('#')[0] for d in search['docs']}
    for page in CONTENT.rglob('*.md'):
        if any(kind == 'api' for kind, _ in DIRECTIVE.findall(page.read_text())):
            location = page.relative_to(CONTENT).with_suffix('').as_posix() + '/'
            assert location in indexed, f'Unindexed API topic: {location}'
    api_idx_file = site / 'assets/api-index.json'
    assert api_idx_file.is_file(), 'Missing generated assets/api-index.json'
    api_idx = json.loads(api_idx_file.read_text())
    assert len(api_idx) > 0, 'Empty assets/api-index.json'
    for sym in api_idx:
        url = urlsplit(sym['url'])
        target = (site / unquote(url.path)).resolve()
        if target.is_dir():
            target = target / 'index.html'
        assert target in pages, f'API index missing page: {sym["url"]}'
        assert unquote(url.fragment) in pages[target].ids, f'API index missing anchor: {sym["url"]}'
        for field in ('signature', 'summary'):
            leak = PRIVATE_RENDERED.search(sym.get(field, ''))
            assert not leak, f'API index leaks `{leak.group(0)}` in {sym["qualified"]} {field}'
    return dict(html_pages=len(pages), local_targets=checked, search_documents=len(search['docs']),
                api_index_symbols=len(api_idx))


def main():
    inventory = audit_docs()
    subprocess.run([sys.executable, '-m', 'mkdocs', 'build', '--strict'], cwd=ROOT, check=True)
    site_dir = (ROOT / '.cache/docs-site').resolve()
    rendered = audit_site(site_dir, site_prefix())
    policy = audit_policy(site_dir)
    result = dict(passed=True, inventory=inventory, rendered=rendered, policy=policy)
    print(json.dumps(result, indent=2))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
