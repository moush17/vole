# Runs the three reports in turn and prints the tables: python3 bench/report.py <folder for the files> [pictures] [runs]
# VOLE_EBIN is the ebin folder of a built Vole. BENCH_FONT and BENCH_FAMILY are the file and the name of the font. `python3` has skia-python, numpy, pycairo and PyGObject with Pango.
import json, os, statistics, subprocess, sys, tempfile, time

here = os.path.dirname(os.path.abspath(__file__))
folder = sys.argv[1]
pictures, runs = (int(x) for x in (sys.argv[2:] + ["100", "3"][len(sys.argv) - 2 :]))
font = os.environ.get("BENCH_FONT", os.path.join(here, "../test/fonts/DejaVuSans.ttf"))
family = os.environ.get("BENCH_FAMILY", "DejaVu Sans")
# Beside the ebin folder: the quick form of the protocols of Elixir, which each project of mix has.
quick = os.path.join(os.path.dirname(os.path.normpath(os.environ["VOLE_EBIN"])), "consolidated")
sides = {
    "Vole": (["elixir", "-pa", os.environ["VOLE_EBIN"], "-pa", quick, f"{here}/report.exs"], font, "report.exs"),
    "Skia": ([sys.executable, f"{here}/report_skia.py"], font, "report_skia.py"),
    "Cairo": ([sys.executable, f"{here}/report_cairo.py"], family, "report_cairo.py"),
}


# The wall time in ms, the largest memory in MB, and the rows of the program: build, draw, file, all in microseconds, and the bytes.
def run(side, kind, times):
    command, name, _ = sides[side]
    with tempfile.TemporaryFile("w+") as said:
        start = time.perf_counter()
        p = subprocess.Popen(command + [f"{folder}/data", f"{folder}/{side.lower()}.{kind}", name, str(times)], stdout=said, stderr=subprocess.DEVNULL)
        _, status, usage = os.wait4(p.pid, 0)
        wall = (time.perf_counter() - start) * 1000
        said.seek(0)
        assert status == 0, (side, kind, status)
        return wall, usage.ru_maxrss / 1024, json.loads(said.read().splitlines()[-1])


def spread(values):
    return f"{statistics.median(values):.0f} ({min(values):.0f} to {max(values):.0f})"


for kind in ("png", "pdf"):
    first, last = {s: [] for s in sides}, {s: [] for s in sides}
    # One run of each that does not count, for the files and the shaders that the system keeps.
    for side in sides:
        run(side, kind, 1)
    for _ in range(10):
        for side in sides:
            first[side].append(run(side, kind, 1))
    for _ in range(runs):
        for side in sides:
            last[side].append(run(side, kind, pictures))
    print(f"\n{kind.upper()}, the middle (lowest to highest). First: 10 programs. Picture {pictures}: the middle of the last 10 pictures in each of {runs} programs\n")
    print("| | New program to its file, ms | Picture in a server, ms | build / draw / file, ms | Memory, 1 picture / all, MB | Bytes | Lines |")
    print("|---|---|---|---|---|---|---|")
    for side in sides:
        tail = [[statistics.median(row[i] for row in rows[-10:]) / 1000 for i in range(4)] for _, _, rows in last[side]]
        parts = " / ".join(f"{statistics.median(t[i] for t in tail):.0f}" for i in range(3))
        lines = sum(1 for line in open(f"{here}/{sides[side][2]}") if line.strip() and not line.strip().startswith("#"))
        memory = f"{statistics.median(m for _, m, _ in first[side]):.0f} / {statistics.median(m for _, m, _ in last[side]):.0f}"
        print(f"| {side} | {spread([w for w, _, _ in first[side]])} | {spread([t[3] for t in tail])} | {parts} | {memory} | {first[side][0][2][0][4]:,} | {lines} |", flush=True)
