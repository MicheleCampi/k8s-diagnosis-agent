"""Offline tests of the blind grading sheet."""
import json
import pathlib
import random
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent.parent / "hack"))
import grading_sheet as g  # noqa: E402

D = {"healthy": False, "component": "X", "mechanism": "Y", "evidence": ["a", "b"], "fix": "Z"}


class Sheet(unittest.TestCase):
    def test_authors_are_hidden_and_nothing_is_lost(self):
        with tempfile.TemporaryDirectory() as t:
            case = pathlib.Path(t) / "09"
            (case / "model-a/1").mkdir(parents=True)
            (case / "model-a/1/result.json").write_text(json.dumps({"diagnosis": D}))
            (case / "baseline.json").write_text(json.dumps({"diagnosis": {"rule": "R1", "component": "C", "mechanism": "M"}}))
            (case / "ledger.json").write_text(json.dumps({"runs": [
                {"model": "model-a", "run": 1, "status": "diagnosed"}, {"model": "model-a", "run": 2, "status": "not run"}]}))
            sheet, key = g.build(pathlib.Path(t), {"09": {"component": "k", "mechanism": "m"}}, random.Random(1))
        for word in ("model-a", "baseline", "R1"):
            self.assertNotIn(word, sheet)
        self.assertEqual(sheet.count("### Answer"), 2)
        self.assertEqual(sorted((k["author"], k["run"], k["status"]) for k in key),
                         [("baseline", 1, "diagnosed"), ("model-a", 1, "diagnosed"), ("model-a", 2, "not run")])


if __name__ == "__main__":
    unittest.main()
