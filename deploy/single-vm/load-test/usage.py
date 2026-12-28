"""Writes what each container uses, every 5 seconds, until the stop file is there:
   usage.py usage.csv <stop file> postgres=<container id> backend=<container id> ..."""
import csv
import os
import sys
import time

CGROUP = "/sys/fs/cgroup/system.slice/docker-{}.scope/{}"


def read(container, name):
    with open(CGROUP.format(container, name), encoding="ascii") as f:
        return f.read()


def numbers(container, name):
    return {k: int(v) for k, v in (line.split() for line in read(container, name).splitlines())}


def main():
    services = dict(a.split("=", 1) for a in sys.argv[3:])
    before = {}
    with open(sys.argv[1], "w", newline="", encoding="ascii") as f:
        out = csv.writer(f)
        out.writerow(["time", "service", "cpus", "waited_for_cpu_pct", "memory_mib", "file_cache_mib", "peak_mib"])
        while not os.path.exists(sys.argv[2]):
            now = time.time()
            for service, container in services.items():
                try:
                    cpu = numbers(container, "cpu.stat")
                    memory = numbers(container, "memory.stat")
                    used, peak = (int(read(container, n)) for n in ("memory.current", "memory.peak"))
                except FileNotFoundError:  # the container is gone or restarting
                    before.pop(service, None)
                    continue
                if service in before:
                    then, old = before[service]
                    periods = cpu["nr_periods"] - old["nr_periods"]
                    out.writerow([
                        round(now, 1), service,
                        round((cpu["usage_usec"] - old["usage_usec"]) / 1e6 / (now - then), 3),
                        round(100 * (cpu["nr_throttled"] - old["nr_throttled"]) / periods if periods else 0, 1),
                        *(round(b / 2**20, 1) for b in (used, memory["file"], peak)),
                    ])
                before[service] = (now, cpu)
            f.flush()
            time.sleep(5)


main()
