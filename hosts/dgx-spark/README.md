# DGX Spark

The personal target is `dgx-spark`. The upstream Omarchnix `spark` example
is a reference workstation. This host uses the headless profile, the GB10
hardware module, Docker with NVIDIA CDI and two distinct Orb identities.
Do not install this target over DGX OS before the external NVMe trial.

## Validate

```sh
nix eval --raw .#nixosConfigurations.dgx-spark.config.system.build.toplevel.drvPath
nix build .#spark-tools
./result/bin/turbo-lean --version
./result/bin/lean-native --version
bash hosts/dgx-spark/test-updates.sh
```

Use the public CI inventory override for test builds without private inventory access.
The active host needs read-only access to the locked nixos-inventory input, including
a pinned GitHub SSH host key. Keep runtime secrets outside the Nix store.

## Trial and cutover

- Boot `dgx-spark-trial` on a separate ARM64 UEFI disk labeled SPARKROOT (ext4) and SPARKEFI
  (vfat, at least 2 GiB). The boot loader leaves EFI variables alone.
  Retain the internal drive, verify Secure Boot compatibility, set a local
  password for th0rgal at install time and test console recovery.
- Verify nvidia-smi, vulkaninfo --summary, NVIDIA CDI, the target container
  images and sustained inference and training before moving production.
  The community kernel and driver require hardware validation. The installed
  linfer binaries use the host/Vulkan build, without Android DSP payloads.
- Restore vault unlock and binds, service data, host keys and approved
  harness executables separately. This trial does not migrate Hindsight.
  Never start two writers against the same production state.
- Register a dedicated ARM64 builder identity with lean.ci. Provision
  nix_builder_leanci_key in secrets/dgx-spark.yaml through sops-nix or
  mount it as /run/secrets/nix_builder_leanci_key, root-only. The gateway
  CA is public. Set inventory.leanci.enableGateway to false for cache-only
  operation. Check /etc/nix/machines and use a small uncached build with
  --max-jobs 0 to verify offload. Set inventory.sparkBuilderKeys to a list
  of approved workstation builder public keys to accept restricted ssh-ng builds.
- Supply inventory.meshByHost.dgx-spark with a dedicated paloma instance
  and inventory.sparkCoreIPv4 with Core's mesh address. Restore signed mesh
  state before starting. Only Core on that interface can reach the worker
  ports. The trial target and public stub leave worker autostart disabled.
- Drain the old identities. Restore /etc/sandboxed-node.env and
  /etc/sandboxed-node-admin.env as root-only files. Keep the respective
  bind addresses on the mesh, ports 3088 and 3089, and SANDBOXED_NODE_WORK_DIR
  set to /var/lib/sandboxed-node and /var/lib/spark-admin/jobs. Preserve
  owners and existing transfer destinations. Check both worker heartbeats
  and a disposable mission before restoring capacity. Neither worker receives
  Docker socket access.

## GPU jobs

Place an operator-owned compose.yaml in /etc/spark/inference with pinned,
preloaded images, health checks, restart policies, explicit loopback or mesh
bindings, CDI devices and cgroup_parent set to inference.slice. Verify that
Docker uses the systemd cgroup driver. Start spark-inference.service after
the model volume is ready. Set a checkpoint bind mount for training. For example:

```sh
sudo spark-train -v /srv/checkpoints:/checkpoints "$PINNED_TRAINING_IMAGE" python train.py
```

CPU and I/O weights do not reserve GPU memory. Drain inference before a
large training run that needs the unified memory pool. The training wrapper
does not interrupt other jobs. The compose service is optional.

## Updates

Every 15 minutes spark-tools checks the two upstream default branch heads.
The installed packaging recipe builds both as one tested pair, preserving
the last good pair on fetch or build failure. New commands use the new
link. Running processes keep their executable. Drain long jobs before
changing toolchains mid-build. To freeze or roll back, stop the timer and
service and remove only the tools symlink in /var/lib/spark-tools to fall
back to the locked system pair. Update the baseline pins with
`nix flake update spark-turbo spark-native` after verification.

spark-stage independently checks nixos-config/main every 15 minutes and
builds the locked system under /var/lib/spark-stage/system. It never switches
the booted system or reboots. Review the revision and the closure diff,
then use the standard nixos-rebuild boot workflow at that exact revision
in a maintenance window. Keep a known-good generation. Inspect failures
with `journalctl -u spark-tools -u spark-stage`. A compiler or lean-sys pin
change can require a packaging update. No live auto-upgrade of NVIDIA
drivers, Orb daemons or inference containers is performed.
