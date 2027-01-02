"""Documentation inventories and rendering; no MkDocs or CLI dependency."""
import json
import posixpath
import re
import textwrap
from pathlib import Path

from declaration_contract import declarations
from export_contract import audit_exports
from fp_tools.runtime import ROOT
from module_layout import PUBLIC_PACKAGES, split_public_name
from api_reference import PACKAGE_LAYOUT, api_index, documentation_owners, package_markdown, package_page_stem

CONTENT = ROOT / 'docs/content'
EXAMPLES = ROOT / 'docs/examples'
DIRECTIVE = re.compile(r'<!--\s*(api|example|source):\s*([^>]*?)\s*-->')
FENCE = re.compile(r'(^```[^\n]*\n.*?^```[ \t]*$)', re.M | re.S)


def data(name):
    return json.loads((ROOT / 'docs' / name).read_text())


def relative(page, destination):
    return posixpath.relpath(destination, posixpath.dirname(page) or '.')


def _example_bar(key, page):
    """The header line of an example: its file name and a download link."""
    # A Markdown link, so MkDocs resolves the download for the page's own URL.
    source = relative(page, 'downloads/' + key)
    return (f'<div class="example-bar" markdown="span"><span class="example-file">{posixpath.basename(key)}</span> '
            f'[Download]({source}){{ .example-download }}</div>')


def example_markdown(key, page):
    """A complete program as one unit: its file, the code, how to run it and what it prints."""
    spec = data('examples.json')['examples'][key]
    code = (ROOT / key).read_text().rstrip()
    return (f'<div class="example" markdown="1">\n{_example_bar(key, page)}\n\n'
            f'```mojo\n{code}\n```\n\n'
            f'<div class="example-run" markdown="1"><span class="example-label">Run from the repository root</span> '
            f'`pixi run mojo run -I src {key}`</div>\n\n'
            f'<div class="example-output" markdown="1"><span class="example-label">Output</span>\n\n'
            f'```text\n{spec["stdout"].rstrip()}\n```\n\n</div>\n</div>\n')


def source_markdown(key, page):
    """Show a maintained example file that is not run on its own (a module or a device program)."""
    code = (ROOT / key).read_text().rstrip()
    return f'<div class="example" markdown="1">\n{_example_bar(key, page)}\n\n```mojo\n{code}\n```\n\n</div>\n'


def package_page(package, page):
    def page_of(owner, name):
        return relative(page, f'reference/{package_page_stem(owner)}.md') + '#' + name
    def source_of(provider):
        return relative(page, f'downloads/src/fp/{provider}.mojo')
    def example_of(path):
        return relative(page, 'downloads/' + path)
    return package_markdown(package, data('api.json'), page_of, source_of, example_of)


def api_index_json():
    return json.dumps(api_index(data('api.json')), separators=(',', ':'))


def render_markdown(text, page):
    def replace(match):
        kind, value = match.groups()
        if kind == 'api':
            assert value in PUBLIC_PACKAGES, f'Unknown API package: {value}'
            return package_page(value, page)
        if kind == 'example':
            return example_markdown(value, page)
        return source_markdown(value, page)
    return ''.join(part if index % 2 else DIRECTIVE.sub(replace, part)
                   for index, part in enumerate(FENCE.split(text)))


def _excerpt_matches(example, program):
    """Match whole, consecutive lines while allowing the surrounding block's indent."""
    code = example.splitlines()
    lines = program.splitlines()
    if not 2 <= len(code) <= 6 or not example.strip():
        return False
    return any(
        textwrap.dedent('\n'.join(lines[i:i + len(code)])) == example
        for i, line in enumerate(lines) if line.lstrip() == code[0]
    )


def api_problems(package, api):
    from api_reference import primaries
    problems = []
    owners = documentation_owners(api)
    layout = PACKAGE_LAYOUT.get(package, {})
    featured = set(layout.get('core_types', ())) | set(layout.get('key_functions', ()))
    programs = data('examples.json')['examples']
    if not api['packages'][package]['summary']:
        problems.append('package docstring')
    def check(label, overloads):
        if not all(o['summary'] for o in overloads):
            problems.append(f'{label}: an overload without a summary line')
        for o in primaries(overloads):
            problems.extend(f'{label}: parameter {p["name"]}' for p in o['parameters'] if not p['description'])
            problems.extend(f'{label}: argument {a["name"]}' for a in o['args'] if not a['description'])
            if o['returns'] and o['returns']['type'] not in ('', 'None') and not o['returns']['doc']:
                problems.append(f'{label}: return value')
            if o['raises'] and not o['raises_doc']:
                problems.append(f'{label}: raised error')
    for full, entry in api['entries'].items():
        owner, name = split_public_name(full, api['packages'])
        if owner != package or owners[full] != package:
            continue
        examples = [o['example'] for o in entry.get('overloads', [entry]) if 'example' in o]
        if name in featured and len(examples) != 1:
            problems.append(f'{name}: expected one example on the primary declaration')
        for example in examples:
            path = example['path']
            if path not in programs:
                problems.append(f'{name}: unregistered example {path}')
            elif not _excerpt_matches(example['code'], (ROOT / path).read_text()):
                problems.append(f'{name}: excerpt differs from {path}')
        if entry['kind'] == 'function':
            check(name, entry['overloads'])
            continue
        if not entry['summary']:
            problems.append(f'{name}: summary')
        problems += [f'{name}: parameter {p["name"]}' for p in entry['parameters'] if not p['description']]
        for method, overloads in entry.get('methods', {}).items():
            check(f'{name}.{method}', overloads)
    return problems


def audit_operation_index(text, operations):
    """Check the rows against the same signatures used for the public exports."""
    package = None
    covered = set()
    for number, line in enumerate(text.splitlines(), 1):
        if line.startswith('## '):
            heading = re.fullmatch(r'## `fp\.([\w.]+)`', line)
            package = heading[1] if heading else None
            continue
        if not package or not line.startswith('| ') or line.startswith('| Owner |'):
            continue
        where = f'operation-basis.md:{number}'
        owners, names, total, rule, scope = (s.strip() for s in line.strip('|').split('|'))
        assert rule and scope in {'Local', 'Conditional', 'Protocol', 'Host'}, f'{where}: missing rule or scope'
        count = 0
        for owner in owners.split(', '):
            prefix = package if owner == 'Module' else package + '.' + owner.strip('`')
            for name in names.split(', '):
                key = prefix + '.' + name.strip('`')
                assert key in operations, f'{where}: unknown operation {key}'
                assert key not in covered, f'{where}: duplicate operation {key}'
                covered.add(key)
                count += len(operations[key])
        assert count == int(total), f'{where}: expected {count} signatures, found {total}'
    missing = operations.keys() - covered
    assert not missing, 'Missing operation routes: ' + ', '.join(sorted(missing))
    return len(covered)


def audit_docs():
    reviewed = audit_exports()
    index = CONTENT / 'architecture' / 'operation-basis.md'
    operations = audit_operation_index(index.read_text(), declarations())
    exports = data('public-exports.json')
    modules, examples = [], set()
    pages = sorted(CONTENT.rglob('*.md'))
    for page in pages:
        text = page.read_text()
        assert text.startswith('# '), f'Missing page title: {page}'
        # Executable Mojo comes from maintained files, never drifting copies.
        assert not re.search(r'^```mojo\s*$', text, re.M), f'Use an example directive: {page}'
        outside_fences = ''.join(FENCE.split(text)[::2])
        for kind, value in DIRECTIVE.findall(outside_fences):
            if kind == 'api':
                modules.append(value)
            elif kind == 'example':
                examples.add(value)
            elif kind == 'source':
                path = ROOT / value
                assert path.is_file() and path.suffix == '.mojo' and path.is_relative_to(EXAMPLES), \
                    f'Source directive must name a file in docs/examples: {page}: {value}'
    # Every public package has one reference page rendered from its docstrings.
    assert sorted(modules) == sorted(PUBLIC_PACKAGES), 'API package pages differ from the public packages'
    api = data('api.json')
    assert set(api['entries']) == set(exports['exports']), 'docs/api.json is stale; run python scripts/api_docs.py'
    for package in modules:
        problems = api_problems(package, api)
        assert not problems, f'Undocumented API in fp.{package}:\n  ' + '\n  '.join(problems)
    manifest = data('examples.json')['examples']
    assert examples == set(manifest), 'Unused or missing executable example'
    for name, spec in manifest.items():
        assert (ROOT / name).is_file() and name.endswith('.mojo')
        assert isinstance(spec['stdout'], str) and spec['stdout'].endswith('\n')
    return dict(pages=len(pages), exports=reviewed['exports'], operations=operations, modules=len(exports['modules']),
                packages=len(modules), examples=len(examples))
