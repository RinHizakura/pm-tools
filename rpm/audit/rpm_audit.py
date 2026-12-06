#!/usr/bin/env python3
"""Observe runtime PM usage counts of every device.

Snapshot (default): sample /sys/devices/**/power twice, INTERVAL seconds
apart, and list devices that are runtime-PM enabled, stayed active with no
suspended time gained, and have no active children keeping them up:

  held   usage_count > 0
  stuck  usage_count == 0 but still active (idle/suspend callback refused)
  error  runtime_status is "error" (a callback failed, runtime PM is wedged)

These are observations, not verdicts: many refs are held on purpose (PCI
core's probe ref in drivers without runtime PM, USB port peers, ...). Each
line carries the bus, driver and PM QoS state needed to judge it.

Delta (-- CMD...): snapshot usage counts, run CMD N times, wait SETTLE
seconds for async puts, snapshot again, and list devices whose usage grew.
Growth that scales with N after a balanced operation is a leak.

Needs CONFIG_PM (power/runtime_status) and CONFIG_PM_ADVANCED_DEBUG
(power/runtime_usage). Devices with power/control=on (the PCI default) never
run their runtime PM paths; they are listed first, and --auto writes
"auto" to all of them first.
"""
import argparse
import pathlib
import shlex
import subprocess
import sys
import time


def read(d, name):
    try:
        return (d / name).read_text().strip()
    except OSError:
        return None


def snapshot(root):
    # rglob does not follow symlinks, so each device is seen once
    return {p.parent.parent: {n: read(p.parent, n) for n in (
                "runtime_status", "runtime_enabled", "control",
                "runtime_usage", "runtime_active_kids",
                "runtime_suspended_time", "autosuspend_delay_ms",
                "pm_qos_no_power_off")}
            for p in root.rglob("power/runtime_status")}


def classify(a, b):
    """a, b: one device's attributes at the start and end of the interval."""
    if b["runtime_status"] == "error":
        return "error"
    if b["runtime_status"] != "active" or b["control"] == "on":
        return None
    if b["runtime_enabled"] not in (None, "enabled"):
        return None
    if a["runtime_suspended_time"] != b["runtime_suspended_time"]:
        return None
    if (b["runtime_active_kids"] or "0") != "0":
        return None
    return "held" if int(b["runtime_usage"]) > 0 else "stuck"


def link_name(dev, name):
    p = dev / name
    return p.resolve().name if p.exists() else "none"


def print_table(title, header, rows):
    print(title)
    if not rows:
        print("  (none)")
        return
    widths = [max(len(r[i]) for r in [header, *rows]) for i in range(len(header))]
    for r in [header, *rows]:
        print("  " + "  ".join(c.ljust(w) for c, w in zip(r, widths)).rstrip())


def device_cols(root, dev):
    """BUS, DRIVER, DEVICE: the columns every table ends with."""
    return [link_name(dev, "subsystem"), link_name(dev, "driver"),
            str(dev.relative_to(root))]


def check_kernel(root, devs):
    if not devs:
        sys.exit(f"no power/runtime_status under {root}: kernel needs CONFIG_PM=y")
    if all(s["runtime_usage"] is None for s in devs.values()):
        sys.exit("no power/runtime_usage: kernel needs CONFIG_PM_ADVANCED_DEBUG=y")


def allow_all(devs):
    """Write "auto" to every power/control that is "on" (needs root)."""
    for dev, s in devs.items():
        if s["control"] == "on":
            try:
                (dev / "power" / "control").write_text("auto")
            except PermissionError:
                sys.exit("--auto needs root to write power/control")


def report_forbidden(root, devs):
    """List devices with runtime PM forbidden: their PM paths go unaudited."""
    rows = [device_cols(root, dev)
            for dev, s in sorted(devs.items()) if s["control"] == "on"]
    if rows:
        print_table(f"Not audited: power/control=on ({len(rows)} devices, use --auto)",
                    ["BUS", "DRIVER", "DEVICE"], rows)
        print()


def report_active(root, before, interval):
    """Snapshot mode: devices that stayed active over INTERVAL."""
    time.sleep(interval)
    rows = []
    for dev, after in sorted(snapshot(root).items()):
        state = dev in before and classify(before[dev], after)
        if state:
            rows.append([state, after["runtime_usage"],
                         after["pm_qos_no_power_off"] or "-",
                         after["autosuspend_delay_ms"] or "-",
                         *device_cols(root, dev)])
    print_table(f"Kept active over {interval:g}s",
                ["STATE", "USAGE", "NO_POWER_OFF", "DELAY_MS", "BUS", "DRIVER", "DEVICE"],
                rows)


def report_growth(root, before, cmd, n, settle):
    """Delta mode: devices whose usage count grew across N runs of CMD."""
    failed = sum(subprocess.run(cmd).returncode != 0 for _ in range(n))
    time.sleep(settle)

    rows = []
    for dev, after in sorted(snapshot(root).items()):
        old = before.get(dev, {}).get("runtime_usage")
        new = after["runtime_usage"]
        if old is None or new is None:
            continue  # device appeared or vanished during the run
        grew = int(new) - int(old)
        if grew > 0:
            rows.append([f"+{grew}", f"{old} -> {new}", after["runtime_status"],
                         *device_cols(root, dev)])
    title = f"Usage growth after {n} runs of: {shlex.join(cmd)}"
    if failed:
        title += f"  ({failed}/{n} runs exited non-zero)"
    print_table(title, ["GREW", "USAGE", "STATUS", "BUS", "DRIVER", "DEVICE"], rows)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("-i", "--interval", type=float, default=5,
                    help="snapshot: seconds between the two samples")
    ap.add_argument("-n", type=int, default=10, help="delta: times to run CMD")
    ap.add_argument("--settle", type=float, default=2,
                    help="delta: seconds to wait after the last run")
    ap.add_argument("--auto", action="store_true",
                    help='write "auto" to every power/control=on first; '
                         "this changes power policy until reboot")
    ap.add_argument("--root", type=pathlib.Path, default=pathlib.Path("/sys/devices"))
    ap.add_argument("cmd", nargs=argparse.REMAINDER,
                    help="delta: -- CMD [ARGS...], the workload to repeat")
    args = ap.parse_args()
    cmd = args.cmd[1:] if args.cmd[:1] == ["--"] else args.cmd

    before = snapshot(args.root)
    check_kernel(args.root, before)
    if args.auto:
        allow_all(before)
        before = snapshot(args.root)
    report_forbidden(args.root, before)
    if cmd:
        report_growth(args.root, before, cmd, args.n, args.settle)
    else:
        report_active(args.root, before, args.interval)


if __name__ == "__main__":
    main()
