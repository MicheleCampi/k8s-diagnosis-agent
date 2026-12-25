#!/usr/bin/env python3
"""Blind grading: every diagnosis of the measurement, shuffled, without its author.

  grading_sheet.py G3OUT_DIR OUT_DIR   -> OUT_DIR/sheet.md for the grader, OUT_DIR/key.json to open afterwards

The sheet mixes the models and the no-model baseline, case by case, next to the answer
key and the rubric of the README. The grader writes a score; nobody looks at key.json
before every score is written. Runs that were not started or gave no diagnosis are not
hidden: they are listed in key.json and count as "no cause".
"""
import json
import pathlib
import random
import sys

import yaml

FIELDS = ("healthy", "component", "mechanism", "evidence", "fix")


def answers(root):
    """(case, author, run, diagnosis or None, outcome) for everything under G3OUT_DIR."""
    for case in sorted(p for p in root.iterdir() if p.is_dir()):
        base = case / "baseline.json"
        if base.exists():
            yield case.name, "baseline", 1, json.loads(base.read_text())["diagnosis"], "diagnosed"
        for r in json.loads((case / "ledger.json").read_text())["runs"]:
            f = case / r["model"] / str(r["run"]) / "result.json"
            d = json.loads(f.read_text()).get("diagnosis") if r["status"] == "diagnosed" else None
            yield case.name, r["model"], r["run"], d, r["status"]


def build(root, key, rng):
    lines, hidden, n = ["# Blind grading sheet", "",
                        "Score: 2 component, mechanism and one piece of evidence right; 1 right component only; "
                        "0 wrong or none; -1 invented cause on a healthy cluster, or a harmful fix.", ""], [], 0
    rows = list(answers(root))
    for case in sorted({r[0] for r in rows}):
        lines += [f"## Case {case}", "", f"**Key.** {key[case]['component']}: {key[case]['mechanism']}", ""]
        mine = [r for r in rows if r[0] == case]
        rng.shuffle(mine)
        for _, author, run, d, status in mine:
            if d is None:
                hidden.append({"case": case, "author": author, "run": run, "status": status, "answer": None})
                continue
            n += 1
            hidden.append({"case": case, "author": author, "run": run, "status": status, "answer": n})
            lines += [f"### Answer {n}", ""]
            for f in FIELDS:
                v = d.get(f)
                if v not in (None, "", []):
                    lines.append(f"- {f}: {'; '.join(v) if isinstance(v, list) else v}")
            lines += ["", "Score: ", ""]
    return "\n".join(lines), hidden


if __name__ == "__main__":
    src, out = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
    key = yaml.safe_load((pathlib.Path(__file__).parent.parent / "cases/answers.yaml").read_text())
    sheet, hidden = build(src, key, random.SystemRandom())
    out.mkdir(parents=True, exist_ok=True)
    (out / "sheet.md").write_text(sheet)
    (out / "key.json").write_text(json.dumps(hidden, indent=1))
