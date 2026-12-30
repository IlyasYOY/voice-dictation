"""Score an ASR test log using the v1 corpus manifest and AAC durations."""
import re
import subprocess
import sys
from pathlib import Path
from statistics import median


def tokens(text):
    return re.findall(r"[^\W_]+", text.casefold().replace("ё", "е"))


def errors(reference, hypothesis):
    row = list(range(len(hypothesis) + 1))
    for i, word in enumerate(reference, 1):
        updated = [i]
        for j, other in enumerate(hypothesis, 1):
            updated.append(min(updated[-1] + 1, row[j] + 1, row[j - 1] + (word != other)))
        row = updated
    return row[-1]


def main(folder, *paths):
    manifest = Path(folder).joinpath("fixtures.tsv").read_text().splitlines()
    refs, durations = {}, {}
    for line in manifest:
        key, voice, text, *hint = line.split("\t")
        refs[key] = (tokens(text), tokens(hint[0])[0] if hint else None)
        durations[key] = float(subprocess.check_output([
            "ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0",
            str(Path(folder) / (key + ".m4a")),
        ]))
    words = {hint for _, hint in refs.values() if hint} | {"сосновка", "dockyard"}
    print(f"Audio: {sum(durations.values()):.3f}s")
    for path in paths:
        results = {}
        for line in Path(path).read_text().splitlines():
            if not line.startswith("ASR\t"):
                continue
            _, model, hints, key, ms, text = line.split("\t", 5)
            group = results.setdefault((model, hints), {})
            assert key not in group
            group[key] = (tokens(text), int(ms))
        if not results:
            raise ValueError("Empty test log")
        for (model, hints), group in results.items():
            assert group.keys() == refs.keys()
            print(path, model, hints)
            for prefix in ["ru", "en", "mixed", ""]:
                keys = [key for key in group if key.startswith(prefix)]
                e = sum(errors(refs[k][0], group[k][0]) for k in keys)
                n = sum(len(refs[k][0]) for k in keys)
                print(f"{prefix or 'All'} {e}/{n} = {e/n:.1%}", end="  ")
            recall = sum(term in group[k][0] for k, (_, term) in refs.items() if term)
            fp = sum(bool(words.intersection(group[k][0])) for k, (_, term) in refs.items() if not term)
            elapsed = [ms for _, ms in group.values()]
            rtf = sum(elapsed) / 1000 / sum(durations.values())
            rest = sum(elapsed[1:]) / 1000 / (sum(durations.values()) - durations[next(iter(group))])
            print(f"recall {recall}/6  FPR {fp}/6  first {elapsed[0]} ms  median {median(elapsed)} ms  RTF {rtf:.3f}  remaining RTF {rest:.3f}")


if __name__ == "__main__":
    main(*sys.argv[1:])
