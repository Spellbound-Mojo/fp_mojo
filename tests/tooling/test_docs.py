"""Prevent silent omissions and accidental expansion in published documentation."""
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'scripts'))
import docs_contract
import api_docs
import api_reference


class DocumentationContractTests(unittest.TestCase):
    def test_mojo_doc_excerpt_keeps_indentation_and_code(self):
        # mojo doc indents the whole block on a trait but not on a function.
        for indent in ('', '    '):
            doc = api_docs._documentation(dict(summary='Visit the children.', description=(
                'Walk in order.\n\nExamples:\n'
                f'{indent}```mojo\n{indent}for child in children:\n'
                f'{indent}    visit(child)\n{indent}```\n\n'
                'See also:\n    `docs/examples/graph_traversal.mojo`'
            )))
            self.assertEqual(doc['description'], 'Walk in order.')
            self.assertEqual(doc['example']['code'], 'for child in children:\n    visit(child)')
            self.assertEqual(doc['example']['path'], 'docs/examples/graph_traversal.mojo')
        with self.assertRaisesRegex(ValueError, 'See also'):
            api_docs._documentation(dict(description='Examples:\n```mojo\nf()\ng()\n```'))

    def test_example_is_a_contiguous_block_of_the_reviewed_program(self):
        matches = docs_contract._excerpt_matches
        program = 'def compute():\n    if ready:\n        send()\n    finish()\n'
        self.assertTrue(matches('if ready:\n    send()', program))
        self.assertFalse(matches('if ready:\nsend()', program))
        self.assertFalse(matches('if ready:\n    finish()', program))
        self.assertFalse(matches('ready:\n    send()', program))
        self.assertFalse(matches('if ready:\n    send(1)', program))

    def test_featured_overload_has_one_registered_example(self):
        api = docs_contract.data('api.json')
        calls = api['entries']['functions.flow']['overloads']
        primary = api_reference._best_primary('functions.flow', calls)
        self.assertIsNot(primary, calls[0])
        usage = primary.pop('example')
        def problems():
            return ' '.join(docs_contract.api_problems('functions', api))
        self.assertIn('flow: expected one example', problems())
        primary['example'] = dict(usage, path='docs/examples/unknown.mojo')
        self.assertIn('flow: unregistered example', problems())
        primary['example'] = dict(usage, code='var f = flow(a, b)\nf(5)')
        self.assertIn('flow: excerpt differs', problems())
        primary['example'] = calls[0]['example'] = usage
        self.assertIn('flow: expected one example', problems())

    def test_rendered_reference_uses_the_docstring_program(self):
        page = docs_contract.package_page('functions', 'reference/functions.md')
        start = page.index('{ #flow .api-name }')
        section = page[start:page.index('\n### ', start)]
        self.assertEqual(section.count('**Example**'), 1)
        self.assertIn('```mojo\nvar transform = flow(add_one, double)', section)
        self.assertIn('(../downloads/docs/examples/composition_reuse.mojo)', section)
        self.assertLess(section.index('**Example**'), section.index('<details'))
        self.assertNotIn('See also:', section)

    def test_keyword_parameter_retains_its_documentation(self):
        signature = 'def when[`guard`: def(Int) thin -> Bool](value: Int) -> Bool'
        node = dict(parameters=[dict(name='guard', description='Select a clause.')],
                    args=[dict(name='value', description='The subject.')])
        overload = api_docs._overload(node, signature)
        self.assertEqual(overload['signature'], signature)
        self.assertEqual(overload['parameters'][0]['name'], 'guard')
        self.assertEqual(overload['parameters'][0]['description'], 'Select a clause.')

    def test_operation_index_accounts_for_every_name_and_overload_once(self):
        heading = '## `fp.effects.async_runtime`\n'
        row = '| Module, `Runtime` | `run` | 3 | Drive a root. | Host |\n'
        declarations = {'effects.async_runtime.run': [1], 'effects.async_runtime.Runtime.run': [2, 3]}
        check = docs_contract.audit_operation_index
        self.assertEqual(check(heading + row, declarations), 2)
        for invalid, message in [
            ('', 'Missing operation routes'),
            (row * 2, 'duplicate operation'),
            (row.replace('run', 'stale'), 'unknown operation'),
            (row.replace('3', '2'), 'expected 3 signatures'),
            (row.replace('Drive a root.', ''), 'missing rule'),
        ]:
            with self.subTest(message=message), self.assertRaisesRegex(AssertionError, message):
                check(heading + invalid, declarations)

    def test_complete_reviewed_inventory(self):
        result = docs_contract.audit_docs()
        self.assertEqual(result['exports'], 593)
        self.assertEqual(result['operations'], 1183)
        self.assertEqual(result['modules'], 13)
        self.assertEqual(result['examples'], 162)

    def test_relocated_identity_keeps_its_public_reference(self):
        rendered = docs_contract.package_page('functions', 'reference/functions.md')
        self.assertTrue('{ #Identity .api-name }' in rendered, 'Missing Identity reference entry')
        self.assertTrue('downloads/src/fp/callables/_identity.mojo' in rendered, 'Missing relocated source link')
        self.assertFalse('callables.md#Identity' in rendered, 'Identity was linked to its private implementation package')
        self.assertTrue('callables.md#as_unary' in rendered, 'Missing existing as_unary re-export link')
        self.assertFalse('{ #as_unary .api-name }' in rendered, 'Duplicate as_unary reference entry')
        self.assertTrue('callables.md#as_binary' in rendered, 'Missing as_binary re-export link')
        self.assertFalse('{ #as_binary .api-name }' in rendered, 'Duplicate as_binary reference entry')

    def test_relocated_identity_docstring_is_still_audited(self):
        api = docs_contract.data('api.json')
        api['entries']['functions.Identity']['summary'] = ''
        self.assertIn('Identity: summary', docs_contract.api_problems('functions', api))

    def test_literal_directive_in_code_is_not_expanded(self):
        text = '# Authoring\n\n```text\n<!-- api: not_a_module -->\n```\n'
        self.assertEqual(docs_contract.render_markdown(text, 'authoring.md'), text)

    def test_undocumented_entry_rejected(self):
        original = docs_contract.data
        def changed(name):
            value = original(name)
            if name == 'api.json':
                value['entries']['functions.identity']['overloads'][0]['args'][0]['description'] = ''
            return value
        with patch.object(docs_contract, 'data', changed):
            with self.assertRaisesRegex(AssertionError, 'Undocumented API in fp.functions'):
                docs_contract.audit_docs()

    def test_unlisted_example_rejected(self):
        original = docs_contract.data
        def changed(name):
            value = original(name)
            if name == 'examples.json':
                value['examples'].pop('docs/examples/quickstart.mojo')
            return value
        with patch.object(docs_contract, 'data', changed):
            with self.assertRaisesRegex(AssertionError, 'executable example'):
                docs_contract.audit_docs()

    def test_signature_cleaner_hides_private_plumbing(self):
        import api_reference
        raw = 'def map[C: _UnaryViewable, //, J: Monad = _Binding[_InferredApplicative[C.Result]]](deinit self, var function: C) raises MapContract[J, Self.V, C].Error -> Pipeline[Self.I, MapContract[J, Self.V, C].Out, Self.E] where _CarrierCompatible[J, C.Result]'
        cleaned = api_reference.display_signature(raw, compact=True, drop_self=True)
        self.assertNotIn('Self.', cleaned)
        self.assertNotIn('_UnaryViewable', cleaned)
        self.assertNotIn('_Binding', cleaned)
        self.assertNotIn('_InferredApplicative', cleaned)
        self.assertNotIn('_CarrierCompatible', cleaned)
        self.assertNotIn('self', cleaned)

    def test_expandable_api_rows_and_symbol_index(self):
        rendered_data = docs_contract.package_page('data', 'reference/data.md')
        self.assertIn('data-api-toolbar', rendered_data)
        self.assertIn('<details class="api-row" id="Result.map"', rendered_data)
        rendered_iter = docs_contract.package_page('iteration', 'reference/iteration.md')
        self.assertIn('<details class="api-row" id="find"', rendered_iter)
        index = api_reference.api_index(docs_contract.data('api.json'))
        by_qual = {s['qualified']: s for s in index}
        self.assertIn('fp.data.Result.map', by_qual)
        self.assertEqual(by_qual['fp.data.Result.map']['url'], 'reference/data/#Result.map')
        self.assertIn('fp.control.while_loop', by_qual)
        self.assertEqual(by_qual['fp.control.while_loop']['url'], 'reference/control-flow/#while_loop')

    def test_policy_checks_pass_on_repo(self):
        import check_docs
        result = check_docs.audit_policy(site=None)
        self.assertTrue(result['policy_passed'])

    def test_adt_and_matching_pages_have_no_private_plumbing_tokens(self):
        import re
        for pkg, page in (('adt', 'reference/adt.md'), ('matching', 'reference/matching.md')):
            rendered = docs_contract.package_page(pkg, page)
            # Strip HTML attributes and links, inspect visible API text and signatures.
            visible = re.sub(r'<[^>]+>', ' ', rendered)
            visible = re.sub(r'\(\.\./downloads/[^)]+\)', '', visible)
            priv = sorted(set(
                m.group(0) for m in re.finditer(r'(?<![A-Za-z0-9_])_[A-Za-z][A-Za-z0-9_]*', visible)
                if not (m.group(0).startswith('__') and m.group(0).endswith('__'))
                and m.group(0) != '_detach_target'
            ))
            self.assertEqual(priv, [], f'Private token leak in {page}: {priv}')


if __name__ == '__main__':
    unittest.main()
