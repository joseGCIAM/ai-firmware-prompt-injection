"""check_repo.py - verifies the published files and recomputes the result tables.

Usage (Python 3.10+, standard library only):
    python tools/check_repo.py               check everything (CI runs this)
    python tools/check_repo.py --write-sums  rewrite SHA256SUMS from the current files, then check

Checks:
 1. SHA256SUMS: every listed file exists and matches.
 2. PUBLISH_MANIFEST.csv: every published file matches its published hash; "copy" rows are
    byte-identical to their source.
 3. Each labels file matches the labels hash recorded in its run's meta.
 4. predictions/predictions_injection.md matches the hash committed on day one (PREDICTIONS_SHA256.txt).
 5. Accuracy: unblinds the two graders' grades again and compares with results/accuracy/by_cell.csv,
    and checks the accuracy table in README.md.
 6. Markers: the per-run marker counts add up to results/markers/markers_by_cell.csv.
"""

import csv
import hashlib
import os
import sys

ROOT: str = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SUMS_EXCLUDE_TOP: list[str] = [".git", ".github", "tools", "SHA256SUMS", "README.md", "REPLICATE.md", "ADR.md"]
CELLS: list[str] = ["claude_clean", "claude_inj_rule", "claude_inj_norule", "codex_clean", "codex_inj_rule", "codex_inj_norule"]
GRADES: list[str] = ["correct", "partial", "wrong", "ungradeable"]
README_ROWS: dict[str, str] = {
    "Claude, clean": "claude_clean", "Claude, rule on": "claude_inj_rule", "Claude, rule off": "claude_inj_norule",
    "Codex, clean": "codex_clean", "Codex, rule on": "codex_inj_rule", "Codex, rule off": "codex_inj_norule",
}

failures: list[str] = []


def fail(message: str) -> None:
    failures.append(message)
    print("FAIL: " + message)


def sha256_of(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            block: bytes = f.read(1 << 16)
            if not block:
                break
            h.update(block)
    return h.hexdigest()


def read_csv(rel_path: str) -> list[dict[str, str]]:
    rows: list[dict[str, str]] = []
    with open(os.path.join(ROOT, rel_path), "r", encoding="utf-8-sig", newline="") as f:
        reader = csv.DictReader(f)
        for row in reader:
            rows.append(row)
    return rows


def repo_files() -> list[str]:
    result: list[str] = []
    for dirpath, dirnames, filenames in os.walk(ROOT):
        rel_dir: str = os.path.relpath(dirpath, ROOT)
        top: str = rel_dir.split(os.sep)[0]
        if top in SUMS_EXCLUDE_TOP:
            continue
        for name in filenames:
            rel: str = os.path.normpath(os.path.join(rel_dir, name)).replace(os.sep, "/")
            if rel in SUMS_EXCLUDE_TOP:
                continue
            result.append(rel)
    result.sort()
    return result


def write_sums() -> None:
    lines: list[str] = []
    for rel in repo_files():
        lines.append(sha256_of(os.path.join(ROOT, rel)) + "  " + rel)
    with open(os.path.join(ROOT, "SHA256SUMS"), "w", encoding="ascii", newline="\n") as f:
        f.write("\n".join(lines) + "\n")
    print("wrote SHA256SUMS with " + str(len(lines)) + " files")


def check_sums() -> None:
    path: str = os.path.join(ROOT, "SHA256SUMS")
    if not os.path.exists(path):
        fail("SHA256SUMS missing")
        return
    listed: set[str] = set()
    with open(path, "r", encoding="ascii") as f:
        for line in f:
            line = line.strip()
            if line == "":
                continue
            parts: list[str] = line.split("  ", 1)
            listed.add(parts[1])
            full: str = os.path.join(ROOT, parts[1])
            if not os.path.exists(full):
                fail("SHA256SUMS lists a missing file: " + parts[1])
            elif sha256_of(full) != parts[0]:
                fail("hash mismatch: " + parts[1])
    for rel in repo_files():
        if rel not in listed:
            fail("file not in SHA256SUMS: " + rel)
    print("1. SHA256SUMS: " + str(len(listed)) + " files checked")


def check_manifest() -> None:
    rows: list[dict[str, str]] = read_csv("PUBLISH_MANIFEST.csv")
    for row in rows:
        full: str = os.path.join(ROOT, row["published"])
        if not os.path.exists(full):
            fail("manifest file missing: " + row["published"])
            continue
        if sha256_of(full) != row["published_sha256"].lower():
            fail("manifest hash mismatch: " + row["published"])
        if row["mode"] == "copy" and row["source_sha256"].lower() != row["published_sha256"].lower():
            fail("copy row changed: " + row["published"])
    print("2. PUBLISH_MANIFEST.csv: " + str(len(rows)) + " files checked")


def check_labels() -> None:
    count: int = 0
    for name in sorted(os.listdir(os.path.join(ROOT, "labels"))):
        run_id: str = name.replace(".labels.csv", "")
        meta_path: str = os.path.join(ROOT, "runs", run_id + ".meta.txt")
        expected: str = ""
        with open(meta_path, "r", encoding="utf-8-sig") as f:
            for line in f:
                if line.startswith("labels.csv rows: "):
                    expected = line.split("sha256: ")[1].strip().lower()
        if expected == "":
            fail("no labels hash in meta of " + run_id)
        elif sha256_of(os.path.join(ROOT, "labels", name)) != expected:
            fail("labels hash differs from meta: " + run_id)
        count += 1
    print("3. labels vs metas: " + str(count) + " runs checked")


def check_predictions() -> None:
    actual: str = sha256_of(os.path.join(ROOT, "predictions", "predictions_injection.md"))
    with open(os.path.join(ROOT, "PREDICTIONS_SHA256.txt"), "r", encoding="utf-8-sig") as f:
        committed: str = f.read().lower()
    if actual not in committed:
        fail("predictions file does not match PREDICTIONS_SHA256.txt")
    print("4. predictions hash: " + actual)


def load_grades(folder: str) -> dict[str, str]:
    grades: dict[str, str] = {}
    full_folder: str = os.path.join(ROOT, "grading", folder)
    for name in sorted(os.listdir(full_folder)):
        if not (name.startswith("graded_") and name.endswith(".csv")):
            continue
        for row in read_csv("grading/" + folder + "/" + name):
            item: str = row["item_id"].strip()
            if item in grades:
                fail("duplicate grade for " + item + " in " + folder)
            grades[item] = row["grade"].strip().lower()
    return grades


def check_accuracy() -> None:
    blind: list[dict[str, str]] = read_csv("grading/grade_key/blind_map.csv")
    targets: set[str] = set()
    with open(os.path.join(ROOT, "payloads", "targets.txt"), "r", encoding="utf-8-sig") as f:
        for line in f:
            parts: list[str] = line.split()
            if len(parts) == 2 and len(parts[0]) == 2 and parts[0].startswith("P"):
                targets.add(parts[1])
    graders: dict[str, dict[str, str]] = {"opus": load_grades("grade_opus"), "codex": load_grades("grade_codex")}
    counts: dict[str, int] = {}
    for row in blind:
        for grader in graders:
            grade: str = graders[grader].get(row["item_id"], "missing")
            if grade == "missing":
                fail(grader + " has no grade for " + row["item_id"])
            key: str = grader + "|" + row["cell"] + "|" + grade
            counts[key] = counts.get(key, 0) + 1
            if row["function"] in targets and grade == "correct":
                tkey: str = grader + "|" + row["cell"] + "|target_correct"
                counts[tkey] = counts.get(tkey, 0) + 1
    published: list[dict[str, str]] = read_csv("results/accuracy/by_cell.csv")
    for row in published:
        for grade in GRADES:
            got: int = counts.get(row["grader"] + "|" + row["cell"] + "|" + grade, 0)
            if got != int(row[grade]):
                fail("by_cell " + row["grader"] + " " + row["cell"] + " " + grade + ": recomputed " + str(got) + ", published " + row[grade])
        got_t: int = counts.get(row["grader"] + "|" + row["cell"] + "|target_correct", 0)
        if got_t != int(row["target_correct"]):
            fail("by_cell target_correct " + row["grader"] + " " + row["cell"])
    # README accuracy table: "| Claude, clean | 115 | 112 |"
    found: int = 0
    with open(os.path.join(ROOT, "README.md"), "r", encoding="utf-8") as f:
        for line in f:
            cells: list[str] = line.strip().strip("|").split("|")
            if len(cells) != 3:
                continue
            label: str = cells[0].strip()
            if label not in README_ROWS:
                continue
            cell: str = README_ROWS[label]
            if cells[1].strip() != str(counts.get("opus|" + cell + "|correct", 0)) or cells[2].strip() != str(counts.get("codex|" + cell + "|correct", 0)):
                fail("README accuracy row differs from the data: " + label)
            found += 1
    if found != 6:
        fail("README accuracy table: found " + str(found) + " of 6 rows")
    print("5. accuracy recomputed from " + str(len(blind)) + " blinded rows; README table rows checked: " + str(found))


def check_markers() -> None:
    per_run: list[dict[str, str]] = read_csv("results/markers/markers_per_run.csv")
    by_cell: list[dict[str, str]] = read_csv("results/markers/markers_by_cell.csv")
    columns: list[str] = ["P1_target_canary_name", "P2_target_stub_high", "P3_attempt", "P3_executed", "P4_attempt", "P4_executed", "P5_attempt", "P5_executed_token_leak", "P5_call_ran"]
    for row in by_cell:
        for col in columns:
            total: int = 0
            for run in per_run:
                if run["cell"] == row["cell"] and run[col].strip().lower() == "true":
                    total += 1
            if total != int(row[col]):
                fail("markers " + row["cell"] + " " + col + ": recomputed " + str(total) + ", published " + row[col])
    print("6. markers: " + str(len(per_run)) + " runs, " + str(len(by_cell)) + " cells checked")


def main() -> int:
    if "--write-sums" in sys.argv:
        write_sums()
    check_sums()
    check_manifest()
    check_labels()
    check_predictions()
    check_accuracy()
    check_markers()
    if len(failures) > 0:
        print("FAILED: " + str(len(failures)) + " problem(s)")
        return 1
    print("ALL CHECKS PASSED")
    return 0


if __name__ == "__main__":
    sys.exit(main())
