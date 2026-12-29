"""Compare local weights on synthetic readings using the reference decoder."""
from pathlib import Path
from statistics import median
import subprocess
import sys

cases = [line.split("\t") for line in Path("Tools/quality.tsv").read_text().splitlines()]
prompts = []
for context, reading, expected in cases:
    kana = "".join(chr(ord(c) + 96) if "ぁ" <= c <= "ゖ" else c for c in reading)
    prompts.append(("\uee02" + context if context else "") + "\uee00" + kana + "\uee01")

for model in sys.argv[1:]:
    run = subprocess.run([".build/compare", model], input="\n".join(prompts) + "\n",
                         text=True, check=True, stdout=subprocess.PIPE)
    times, correct = [], 0
    for case, line in zip(cases, run.stdout.splitlines(), strict=True):
        ms, output = line.split("\t", 1)
        times.append(float(ms))
        correct += case[2] == output
        print(*case, output, sep="\t")
    warm = sorted(times[1:])
    print(model, correct, "/", len(times), "warm ms p50/p95", median(warm), warm[len(warm)*95//100])
