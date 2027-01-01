"""Include generated API declarations, maintained examples and source downloads."""
from pathlib import Path
import sys
import tomllib

from mkdocs.structure.files import File

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / 'scripts'))
from docs_contract import EXAMPLES, api_index_json, audit_docs, render_markdown


def on_config(config):
    # A source checkout can target a newer compiler than the published package.
    pixi = tomllib.loads((ROOT / 'pixi.toml').read_text())
    config.extra['mojo'] = pixi['dependencies']['mojo'].removeprefix('==')
    return config


def on_pre_build(config):
    audit_docs()


def on_files(files, config):
    # Theme assets are static files of the custom theme directory; MkDocs copies them.
    sources = list((ROOT / 'src/fp').rglob('*.mojo')) + list(EXAMPLES.rglob('*.mojo'))
    for path in sorted(sources):
        files.append(File.generated(config, 'downloads/' + path.relative_to(ROOT).as_posix(), abs_src_path=str(path)))
    files.append(File.generated(config, 'assets/api-index.json', content=api_index_json()))
    return files


def on_page_markdown(markdown, page, config, files):
    return render_markdown(markdown, page.file.src_uri)
