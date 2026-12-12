# archive/

Kept for reference only. Nothing here is used by `build.sh`.

- `vm-scripts/` holds the original numbered `01_`..`39_` scripts. They ran inside a Windows-hosted QEMU (TCG) VM and
  mutated one persistent build disk pass by pass. Their kernel edits now live in `patches/linux/`, the uniLoader
  edit in `patches/uniloader/`, the kernel config in `kernel/dreamlte_defconfig`, and the rootfs steps in
  `build.sh` + `rootfs/`. The `inspect_*` / `check_*` ones are one-off debugging dumps that are still handy when
  poking at UFS or PCIe.
- `build-manifests/` holds the SHA-256 manifests of the old pass1..pass6f Odin tarballs.
