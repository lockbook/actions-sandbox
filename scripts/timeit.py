import os
import statistics
import subprocess
import sys
import time

rounds, label = int(sys.argv[1]), sys.argv[2]
runs = {"base": (sys.argv[3], sys.argv[4]), "head": (sys.argv[5], sys.argv[6])}
args = sys.argv[7:]
times = {name: [] for name in runs}
for _ in range(rounds):
    for name, (data, binary) in runs.items():
        env = {**os.environ, "LOCKBOOK_PATH": data}
        start = time.perf_counter()
        code = subprocess.run([binary, *args], env=env, capture_output=True).returncode
        times[name].append((time.perf_counter() - start) * 1000)
        if code != 0:
            print(f"time {label} {name}: exit {code}")
for name, samples in times.items():
    print(
        f"time {label} {name}: median {statistics.median(samples):.0f} ms, "
        f"min {min(samples):.0f}, max {max(samples):.0f}, n={len(samples)}"
    )
