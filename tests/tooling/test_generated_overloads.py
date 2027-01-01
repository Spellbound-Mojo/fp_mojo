"""The plain-function overloads in fp.functions match their generator."""
from pathlib import Path
import sys
import tempfile
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[2]/'scripts'))
from fp_tools.codegen import sync_targets
from fp_tools.runtime import ROOT
import generate_partial as partial
import generate_capture as capture
import generate_context as context
import generate_native_conventions as native
import generate_plain_overloads as generator
import generate_combinator_syntax as combinators
import generate_result_syntax as results
import generate_traversal_syntax as traversals
import generate_nary_syntax as nary
import generate_sequencing_syntax as sequencing
import generate_effect_syntax as effects


class GeneratedOverloadTests(unittest.TestCase):
    def test_search_polarity_is_shared_across_surfaces(self):
        from generate_iterator_syntax import predicate_searches
        from operation_specs import PREDICATE_SEARCHES
        generated = predicate_searches("free")
        for name, op in PREDICATE_SEARCHES.items():
            self.assertTrue(op.borrowing)
            methods = generated.split(f"def {name}[")[1:]
            if op.searching:
                self.assertEqual(len(methods), 1)
                self.assertIn("return _find[", methods[0].split("def ")[0])
            else:
                self.assertEqual(len(methods), 4)
                self.assertIn(f"return _fold_consumer(source^, _Test[C, {op.all_values}](predicate^))", methods[0].split("def ")[0])
                for factory in methods[1:]:
                    self.assertIn(f", {op.all_values}] where", factory.split("def ")[0])

    def test_fold_transforms_only_adapt_native_callbacks(self):
        from generate_iterator_syntax import fold_transformations
        methods = fold_transformations()
        for name in ('map', 'contramap', 'filter_map', 'filter'):
            self.assertEqual(methods.count(f'def {name}['), 2)
            self.assertEqual(methods.count(f'return self^.{name}('), 2)
        self.assertNotIn('where ', methods)
        self.assertNotIn('_consume(', methods)

    def test_selected_context_matches_the_generator(self):
        self.assertEqual(context.OUTPUT.read_text(), context.source())

    def test_pipeline_native_error_order(self):
        conditions = [context.ThinError("Self.E", "X"), "Other", context.ThinError("Self.E", "Y")]
        self.assertEqual(context.pipeline_guards(conditions), (
            "_CommonError[_CommonError[Self.E, X], Y]",
            "_CommonErrorCompatible[Self.E, X] and Other and _CommonErrorCompatible[_CommonError[Self.E, X], Y]",
        ))
        self.assertEqual(context.pipeline_guards(["Self.E != Never"]), ("Self.E", "Self.E != Never"))

    def test_context_documentation_preserves_handwritten_regions(self):
        before = ('    def run_io(deinit self, token: CancellationToken) -> Outcome:\n'
                  '        """Preserve the token and return an IO outcome."""\n'
                  '        return execute(self.value^, token)\n')
        generated = ('    def map[C: Movable & Deinitable](deinit self, var function: C) -> Self.V:\n'
                     '        """Map through the selected family."""\n'
                     '        return apply(function^, self.value^)\n')
        after = ('    def custom(var finalizer: Recipe) -> Recipe:\n'
                 '        """Keep this domain-specific contract intact."""\n'
                 '        return finalizer^\n')
        for start, end, _ in context.SECTIONS:
            with self.subTest(section=start):
                rendered = context.documented(before + start + generated + end + after)
                self.assertTrue(rendered.startswith(before + start))
                self.assertTrue(rendered.endswith(end + after))
                self.assertIn('Args:\n            function:', rendered)
                self.assertEqual(rendered, context.documented(rendered))

    def test_partial_arities_match_the_generator(self):
        self.assertEqual(partial.OUTPUT.read_text(), partial.source())

    def test_capture_signatures_match_the_generator(self):
        self.assertEqual(capture.OUTPUT.read_text(), capture.source())
        self.assertEqual(capture.ARGUMENT_OUTPUT.read_text(), capture.arguments_source())

    def test_capture_projects_only_bound_owned_operands(self):
        body = capture.native(("o", "r", "o"), True)
        for slot in ("Self.A", "Self.A2"):
            self.assertIn(f"_NativeOwnedArg[{slot}]", body)
            self.assertNotIn(f"conforms_to({slot},", body)
        self.assertIn("conforms_to(Self.B, TrivialRegisterPassable)", body)
        self.assertIn("conforms_to(R, RegisterPassable)", body)

    def test_native_invocation_reuses_admitted_effect_and_result(self):
        # Admission distinguishes explicit Never, pure and implicit void.
        # Once the callback is bound, only closures need a void witness.
        body = capture.native(("m", "r", "o"), True)
        self.assertNotIn("raises Never", body)
        self.assertIn("var **kwargs: Self.K) raises E thin -> R", body)
        self.assertIn("var **kwargs: Self.K) raises E]", body)
        self.assertNotIn(" thin:", body)

    def test_native_invocation_matches_the_generator(self):
        self.assertEqual(native.OUTPUT.read_text(), native.source())
        self.assertEqual(native.RESOURCE_OUTPUT.read_text(), native.resource_source())
        self.assertEqual(native.PROJECTION_OUTPUT.read_text(), native.projection_source())
        self.assertEqual(native.SCOPED_OUTPUT.read_text(), native.scoped_source())
        self.assertEqual(native.ALGEBRA_OUTPUT.read_text(), native.algebra_source())
        self.assertEqual(native.PARALLEL_OUTPUT.read_text(), native.parallel_source())

    def test_sync_targets_check_mode_does_not_modify_files(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            target = root / 'sample.mojo'
            target.write_text('old\n')
            code, stale = sync_targets([(target, 'new\n')], check=True, root=root)
            self.assertEqual(code, 1)
            self.assertEqual(stale, ['sample.mojo'])
            self.assertEqual(target.read_text(), 'old\n')
            code, stale = sync_targets([(target, 'new\n')], check=False, root=root)
            self.assertEqual(code, 0)
            self.assertEqual(stale, ['sample.mojo'])
            self.assertEqual(target.read_text(), 'new\n')
            code, stale = sync_targets([(target, 'new\n')], check=True, root=root)
            self.assertEqual(code, 0)
            self.assertEqual(stale, [])

    def test_sources_match_the_generator(self):
        folder = ROOT/'src/fp/functions'
        for name, render in (('pipeline.mojo', generator.pipeline_source),
                             ('composition.mojo', generator.composition_source),
                             ('tupled.mojo', generator.tupled_source),
                             ('untupled.mojo', generator.untupled_source),
                             ('products.mojo', generator.products_source)):
            with self.subTest(module=name):
                path = folder/name
                self.assertEqual(path.read_text(), render(path),
                                 'run python scripts/generate_plain_overloads.py')

        native = ROOT / 'src/fp/callables/_nary.mojo'
        self.assertEqual(native.read_text(), nary.native())
        metadata = ROOT / 'src/fp/algebra/_nary.mojo'
        self.assertEqual(metadata.read_text(), generator.spliced(
            metadata, nary.types(), nary.START, nary.END, nary.HEADER))

    def test_result_methods_match_the_generator(self):
        path = ROOT / 'src/fp/data/_result.mojo'
        self.assertEqual(path.read_text(), generator.spliced(
            path, results.methods(), results.START, results.END, results.HEADER))

    def test_terminal_sources_match_the_generator(self):
        for name, mode, indent in (('reductions', 'free', ''), ('chaining', 'iter', '    ')):
            path = ROOT / f'src/fp/iteration/{name}.mojo'
            expected = generator.spliced(path, combinators.terminal_methods(mode),
                                         indent + combinators.START, indent + combinators.END,
                                         indent + combinators.HEADER)
            self.assertEqual(path.read_text(), expected)

    def test_traversal_sources_match_the_generator(self):
        for name, mode, indent in (('derived', 'free', ''), ('chaining', 'iter', '    ')):
            path = ROOT / f'src/fp/iteration/{name}.mojo'
            expected = generator.spliced(path, traversals.methods(mode),
                                         indent + traversals.START, indent + traversals.END,
                                         indent + traversals.HEADER)
            self.assertEqual(path.read_text(), expected)

    def test_sequencing_sources_match_the_generator(self):
        path = ROOT / 'src/fp/iteration/chaining.mojo'
        self.assertEqual(path.read_text(), generator.spliced(
            path, sequencing.methods(),
            sequencing.START, sequencing.END, sequencing.HEADER))

    def test_effect_sources_match_the_generator(self):
        for module, mode, indent in (
            ('iteration/effectful.mojo', 'free', ''),
            ('algebra/conditional.mojo', 'conditional', ''),
            ('iteration/chaining.mojo', 'iter', '    '),
        ):
            with self.subTest(module=module):
                path = ROOT / 'src/fp' / module
                self.assertEqual(path.read_text(), generator.spliced(
                    path, effects.methods(mode), indent + effects.START,
                    indent + effects.END, indent + effects.HEADER))

    def test_later_stages_name_their_own_input(self):
        # A mismatched call must still select the overload and reach the stage check.
        self.assertEqual(generator.stage(1, 2)[0], 'def(var P2) raises E2 thin -> A3')
        self.assertIn('P1: Movable & Deinitable', generator.decls(2, 1))
        self.assertEqual(generator.stage(1, 0)[0], 'def(var A0) raises E0 thin -> A1')


if __name__ == '__main__':
    unittest.main()
