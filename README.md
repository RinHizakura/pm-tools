# pm-tools

## Overview

pm-tools is a suite of tools that facilitate obtaining or configuring
power management settings and states for devices on Linux.

## Tools

### pci

* `aspm_dump.py`: Dump ASPM-related information
* `msi_dump.py`: Dump PCIe MSI/MSI-X related information
* `pcie_setspeed.sh`: Configure the PCIe device Gen speed in runtime
* `pci_health.py`: Report PCIe link/slot/AER anomalies from `lspci -vvv`

### usb

* `xhci-stat.sh`: Get the link power state of the USB devices under the
xHCI controller

### ata

* `pcie_sata_controller.py`: Get the link power state of the SATA devices
under the PCIe SATA controller

### wifi

* `phyrate.sh`: Compute the theoretical 802.11 PHY rate (a/b/g/n/ac/ax/be)
of a connected WiFi interface

### rpm

* `audit/rpm_audit.py`: Observe runtime PM usage counts. Default: list devices kept
active (held refs, refused suspend, error state) with bus/driver/QoS context
to judge. `-n N -- CMD`: run CMD N times and list devices whose usage count
grew (leak hunting). Needs `CONFIG_PM_ADVANCED_DEBUG=y`.
* `scan/rpm_scan.sh`: Scan kernel sources for runtime PM get/put imbalance on error
paths (`pm_runtime_get_sync()` failure without put, extra put after a failed
`pm_runtime_resume_and_get()`), following gotos. Coccinelle rule in
`rpm_scan.cocci`; needs `spatch`. Every hit needs reading.
* `scan/rpm_check.sh`: Each hit starts with an id (hash of file, function and
kind). `rpm_scan.sh drivers | rpm_check.sh` prints hits whose id is not yet in
`findings.json`, a local triage record (git-ignored). Needs `jq`.
