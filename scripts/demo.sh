#!/usr/bin/env bash
set -euo pipefail

# Run the fleet-reference NixOS VM demo headlessly.
# Uses KVM automatically when /dev/kvm is accessible, falling back to TCG otherwise.

if [ -z "${FLEET_DEMO_DRIVER:-}" ]; then
  echo "Building fleet-reference NixOS VM test driver..."
  driver_out="$(nix build --no-link --print-out-paths '.#checks.x86_64-linux.fleet-demo.driver')"
  FLEET_DEMO_DRIVER="$driver_out/bin/nixos-test-driver"
fi

work_dir="$(mktemp -d "${TMPDIR:-/tmp}/fleet-reference-demo.XXXXXX")"
trap 'rm -rf "$work_dir"' EXIT

if [ -r /dev/kvm ] && [ -w /dev/kvm ]; then
  echo "Accelerator: KVM (/dev/kvm)"
else
  echo "Accelerator: TCG software emulation (/dev/kvm unavailable)"
  export QEMU_OPTS="${QEMU_OPTS:-} -accel tcg"
fi

mkdir -p "$work_dir/out"
cd "$work_dir"
exec "$FLEET_DEMO_DRIVER" -o "$work_dir/out" "$@"
