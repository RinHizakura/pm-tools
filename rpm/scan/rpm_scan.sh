#!/bin/sh
# Scan kernel sources for runtime PM get/put imbalance on error paths.
# Usage: rpm_scan.sh DIR|FILE.c   (e.g. a kernel tree or drivers/dma)
# Needs Coccinelle (spatch). Every hit needs reading: see rpm_scan.cocci.
[ $# -eq 1 ] || { echo "usage: $0 DIR|FILE.c" >&2; exit 1; }
here=$(dirname "$0")
[ -d "$1" ] && set -- --dir "$1"
exec spatch --very-quiet --no-includes -j "$(nproc)" \
	--macro-file "$here/rpm_macros.h" --sp-file "$here/rpm_scan.cocci" "$@"
