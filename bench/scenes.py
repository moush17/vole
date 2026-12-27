# Runs the scenes on the card in turn and prints the table: python3 bench/scenes.py <folder for the files> [frames] [runs]
# VOLE_EBIN is the ebin folder of a built Vole. BENCH_FONT is the file of the font. `python3` has skia-python, numpy, glfw and PyOpenGL. No other program may use the card.
# A card that waits goes down to a slow clock, and then each frame looks some times as slow. So before each frame the card works for BENCH_BUSY milliseconds (20), outside of all times. nvidia-smi, when it is there, says the clock.
import json, os, shutil, statistics, subprocess, sys, threading, time

os.environ.setdefault("BENCH_BUSY", "20")

here = os.path.dirname(os.path.abspath(__file__))
folder = sys.argv[1]
frames, runs = (int(x) for x in (sys.argv[2:] + ["1000", "3"][len(sys.argv) - 2 :]))
font = os.environ.get("BENCH_FONT", os.path.join(here, "..", "test", "fonts", "DejaVuSans.ttf"))
scenes = ["paths", "sprites", "letters", "shadows", "images", "page"]
# Beside the ebin folder: the quick form of the protocols of Elixir, which each project of mix has.
quick = os.path.join(os.path.dirname(os.path.normpath(os.environ["VOLE_EBIN"])), "consolidated")
sides = {
    "Vole": [shutil.which("elixir"), "-pa", os.environ["VOLE_EBIN"], "-pa", quick, f"{here}/scenes.exs", folder, font, str(frames)],
    "Skia": [sys.executable, f"{here}/scenes_skia.py", folder, font, str(frames), "gl", "0"],
    "Skia, dynamic MSAA": [sys.executable, f"{here}/scenes_skia.py", os.path.join(folder, "dynamic"), font, str(frames), "gl", "dynamic"],
}


# The middle and 99 of 100.
def middle(values):
    values = sorted(values)
    return statistics.median(values), values[len(values) * 99 // 100]


clock = []
smi = shutil.which("nvidia-smi")
if smi:
    smi = subprocess.Popen([smi, "--query-gpu=clocks.gr", "--format=csv,noheader,nounits", "-lms", "100"], stdout=subprocess.PIPE, text=True)
    threading.Thread(target=lambda: [clock.append(int(line)) for line in smi.stdout if line.strip().isdigit()], daemon=True).start()

rows = {}
for run in range(runs):
    for side, command in sides.items():
        print(time.strftime("%H:%M:%S"), side, file=sys.stderr, flush=True)
        program = subprocess.Popen(command + scenes, stdout=subprocess.PIPE, text=True)
        for line in program.stdout:
            if line.startswith("{"):
                one = json.loads(line)
                rows.setdefault((one["scene"], side), []).append([middle(v) for v in zip(*((make, draw, make + draw, card) for make, draw, card in one["frames"]))] + [(statistics.median(clock or [0]),)])
                clock.clear()
        program.wait() == 0 or sys.exit(f"{side} ended with {program.returncode}")
if smi:
    smi.kill()

print(f"\n{frames} frames, {runs} runs in turn. In ms: the middle, and 99 of 100, each the middle of the runs, with the lowest and the highest run\n")
print("| Scene | | Make | Draw | Make and draw | Card | Clock, MHz |")
print("|---|---|---|---|---|---|---|")
for scene in scenes:
    for side in sides:
        cells = []
        for column in range(4):
            for part in (0, 1):
                values = [run[column][part] for run in rows[scene, side]]
                cells.append(f"{statistics.median(values):.2f} ({min(values):.2f} to {max(values):.2f})")
        print(f"| {scene} | {side} | " + " | ".join(f"{a}, {b}" for a, b in zip(cells[::2], cells[1::2])) + " | " + ", ".join(f"{run[4][0]:.0f}" for run in rows[scene, side]) + " |")
