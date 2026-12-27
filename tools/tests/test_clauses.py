"""Check how the clause check reads the compiler and its exceptions, without a compiler."""

from contextlib import redirect_stdout
import io
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'repo'))
import clauses


OUTPUT = """std/modules/m/src/a.swg:3:9-14: error[strict_err_unsaid_effect]: the signature of 'M.Bag.clear' does not say 'ends .items' and '.shown keeps node', which its body does
    mtd clear(node: *Node)
help: add 'where ends .items' and 'where .shown keeps node' to it
std/modules/m/src/a.swg:9:5-9: error[strict_err_unsaid_effect]: 'M.Shape.reset' does not say 'ends me', which 'M.Bag.Shape.reset' does
std/modules/m/src/a.swg:12:9-12: error[strict_err_function_too_large]: 'M.big' handles more places than the memory checker can follow
command error: sema m, 3 errors, 2 ms
"""


class ClauseTests(unittest.TestCase):
    def test_reads_each_clause(self):
        findings, others = clauses.read_findings('m', OUTPUT)
        self.assertFalse(others)
        self.assertEqual(list(findings), [('m', 'M.Bag.clear', 'ends .items'), ('m', 'M.Bag.clear', '.shown keeps node'),
                                          ('m', 'M.Shape.reset', 'ends me'), ('m', 'M.big', 'too large')])

    def test_another_error_is_no_finding(self):
        findings, others = clauses.read_findings('m', 'a.swg:1:1-2: error[sema_err_unknown_symbol]: unknown \'x\'\n')
        self.assertTrue(others)
        self.assertFalse(findings)

    def test_an_exception_needs_a_reason_and_a_finding(self):
        with tempfile.TemporaryDirectory(prefix='swag clauses ') as directory:
            path = Path(directory) / 'clauses.txt'
            path.write_text('# text\nm | M.big | too large |\n', 'utf-8')
            with self.assertRaises(ValueError):
                clauses.read_exceptions(path)
            path.write_text('m | M.big | too large | It is one table\nm | M.old | ends me | It was so\n', 'utf-8')
            accepted = clauses.read_exceptions(path)
        self.assertEqual(accepted, {('m', 'M.big', 'too large'): 1, ('m', 'M.old', 'ends me'): 2})
        findings, _ = clauses.read_findings('m', OUTPUT)
        text = io.StringIO()
        with redirect_stdout(text):
            self.assertTrue(clauses.compare('m', findings, accepted))
        self.assertIn('clauses m: 1 accepted, 3 missing, 1 to remove', text.getvalue())
        self.assertIn("tools/repo/clauses.txt:2: 'M.old'", text.getvalue())


if __name__ == '__main__':
    unittest.main()
