# Learn Fedora bootc servers progressively

This guide uses **Podman** and the DNF-installed **`image-builder` CLI** to learn server image management in four stages:

1. Build and boot a server in a VM.
2. Publish updates and practise rollback.
3. Install physical machines using HTTP raw streaming or containerized `bootc install`.
4. Optionally learn custom Anaconda installer ISOs later.

Do not start with a custom installer ISO. A VM separates bootc concepts from disk-installer complexity.

## Tools and concepts

- **Containerfile**: defines packages, services, and configuration for the server.
- **OCI artifact image**: carries shared, verified files that role images consume with `COPY --from`.
- **Podman**: builds and publishes container and artifact images.
- **`image-builder`**: converts the container into VM or raw disk images.
- **`bootc`**: installs the image and manages later updates and rollbacks.
- **Anaconda**: Fedora's optional external installer; useful for interactive or offline custom ISOs, but not required for basic bootc installation.

Container builds, registry publication, and VM/raw generation run rootless. `image-builder` uses `--in-vm` so disk construction happens inside QEMU, and output belongs to the current user without `chown`. Rootless and rootful Podman have separate image stores; rebuild images with these targets before publishing them. Only physical `bootc install to-disk` operations below require elevated privileges.

## Run everything from the repository root

The repository root is the Podman build context for all images. This lets them share `config/dnf/`, `.containerignore`, and the ignored `output/` directory without copying files from parent directories.

Before building the router, create its values file and edit the interface names and PPPoE settings:

```bash
cp router/env.example.json router/env.json
```

`make router-config` uses Bun and Eta templates in `router/templates/` to generate static NetworkManager profiles in `output/router/network/`. The router values file and generated output are ignored by Git. Workers need no per-machine build configuration: one image uses DHCP and generates a stable unique hostname on first boot.

Raw Podman commands (run `make router-config` before the router command):

```bash
# Generic lab image
podman build -t localhost/fedora-lab:45 -f Containerfile .

# Shared k3s artifact image; build and publish it before its first consumer
podman build --network=host \
  -t templocal.lan:5000/k3s-artifacts:v1.37.4-k3s1 \
  -f k3s/Containerfile .

# Router image; paths in router/Containerfile are relative to this root context
podman build --network=host -t templocal.lan:5000/router:45 -f router/Containerfile .

# Unified k3s worker image
podman build --network=host -t templocal.lan:5000/worker:latest -f worker/Containerfile .
```

The root Makefile wraps the same commands and the QCOW2/raw builds:

```bash
make image          # Generic container
make qcow2          # output/disk.qcow2, built in a VM
make raw            # output/disk.raw with the generic blueprint
make run            # Generic QEMU VM, SSH port 2222
make login          # Rootless Skopeo registry login
make push           # Publish generic image with Skopeo

make k3s-artifacts-image  # Build the version-pinned shared k3s files
make k3s-artifacts-push   # Publish them for router and future worker builds

make router-config  # Generate static NetworkManager profiles
make router-image   # Build router container
make router-qcow2   # output/router.qcow2, built in a VM
make router-raw     # output/router.raw with the router blueprint
make router-run     # Router QEMU VM, SSH port 2223
make router-push    # Publish router image with Skopeo

make worker-image   # Build the unified k3s agent container
make worker-qcow2   # output/worker.qcow2 for GNOME Boxes
make worker-raw     # output/worker.raw with the generic blueprint
make worker-push    # Publish worker image with Skopeo
```

Import any QCOW2 file into GNOME Boxes instead of using `make run` if preferred. `make clean` removes the shared output directory, generated router configuration, and all disk images. `.containerignore` excludes `.git`, `node_modules`, the real router values file, and QCOW2/raw/compressed-raw images while allowing generated NetworkManager files into the router build context.

## Stage 1: Build and boot a VM

### 1.1 Configure the server image

The existing `Containerfile` starts with:

```Dockerfile
FROM quay.io/fedora/fedora-bootc:45
```

For simple SSH-based lab, fedora-bootc has sshd.service enabled:

```Dockerfile
FROM quay.io/fedora/fedora-bootc:45
```

Future package and service changes belong here, not in manual `dnf install` commands on individual bootc servers.

Choose a registry name you control. It will also be the server's later update reference:

```bash
export PAYLOAD_REF=quay.io/YOUR_QUAY_USERNAME/fedora-bootc-server:latest
```

Build locally with Podman:

```bash
podman build \
  -t "$PAYLOAD_REF" \
  -f Containerfile .
```

The image does not need to be pushed yet.

### 1.2 Add SSH access to the VM disk

Create a dedicated lab key if needed:

```bash
ssh-keygen -t ed25519 -f ~/.ssh/bootc-lab
```

Create `blueprint.toml`, replacing the example key with the complete contents of `~/.ssh/bootc-lab.pub`:

```toml
[[customizations.user]]
name = "root"
key = "ssh-ed25519 REPLACE_WITH_YOUR_PUBLIC_KEY"
```

This disposable lab uses root SSH keys to avoid embedding passwords. Production systems should use your normal non-root administration and hardening policy.

The blueprint customizes the generated VM disk; it does not modify the payload container.

### 1.3 Generate a QCOW2 disk

```bash
mkdir -p output

image-builder build \
  --in-vm \
  --bootc-ref "$PAYLOAD_REF" \
  --bootc-default-fs ext4 \
  --blueprint "$PWD/blueprint.toml" \
  --output-dir "$PWD/output" \
  qcow2
```

Output:

```text
output/disk.qcow2
```

A QCOW2 file is an already-installed virtual disk, not an ISO or USB installer.

### 1.4 Boot it with QEMU

```bash
qemu-system-x86_64 \
  -enable-kvm \
  -m 4G \
  -smp 2 \
  -drive file=output/disk.qcow2,if=virtio,format=qcow2 \
  -netdev user,id=net0,hostfwd=tcp::2222-:22 \
  -device virtio-net-pci,netdev=net0 \
  -nographic
```

From another terminal on the build machine:

```bash
ssh -i ~/.ssh/bootc-lab -p 2222 root@127.0.0.1
```

Inspect the deployment:

```bash
bootc status
```

You can also import `disk.qcow2` into another VM tool instead of using the QEMU command.

## Stage 2: Publish updates and practise rollback

### 2.1 Change and publish the image

Make a small visible change to `Containerfile`, then rebuild and publish it:

```bash
make image
make login
make push
```

Publication uses rootless Skopeo to copy from `containers-storage` to the registry. For the router, use `make router-image` followed by `make router-push`.

For CI, these become build and publish job steps. Keep registry credentials in the CI secret store, test before pushing, and consider publishing commit-SHA tags alongside the mutable update-channel tag.

### 2.2 Standard update flow where reliable

As root inside the VM:

```bash
bootc update
bootc status
systemctl reboot
```

After the VM boots, reconnect with SSH and check that the new deployment is active:

```bash
bootc status
```

The update is staged separately from the running deployment. The previous deployment remains available. This is the normal upstream flow, but repeated tests on the current physical devices did not activate updates reliably; use **Manual upgrade** below for those machines.

### 2.3 Roll back

If the new image has a problem:

```bash
bootc rollback
systemctl reboot
```

A good deployment workflow is:

```text
Edit Containerfile -> build -> test -> push -> update one test system
                   -> health checks -> staged fleet rollout
```

Reboot production machines in controlled groups. A bootc rollback is not a substitute for backing up `/var`, `/home`, databases, or other persistent data.

## Manual upgrade

Repeated testing on the current router and worker devices found that neither `bootc upgrade --apply` nor `bootc-fetch-apply-updates.timer` reliably activates a staged deployment. An update can report `Queued for next boot` while rebooting retains the old image digest. In the observed failure, `ostree admin status` showed only the existing deployment and the previous boot had no `ostree-finalize-staged.service` log entries. This is the observed behavior on these devices, not a claim that every bootc installation has the same problem.

Use explicit staging and finalization for the current homelab workflow. Stage **without** `--apply`, finalize the staged deployment, verify it exists, and only then reboot:

```bash
# Replace latest with the intended published tag for this machine.
sudo bootc upgrade --tag latest
sudo ostree admin finalize-staged
sudo ostree admin status
sudo systemctl reboot
```

Run `ostree admin finalize-staged` only after `bootc upgrade` has actually staged an update. Do not run it merely to retry an earlier reboot or when no staged deployment exists.

After reboot, verify the active image and retained rollback deployment:

```bash
bootc status
sudo ostree admin status
```

Also check role-specific health: router networking and k3s on the control plane, or DHCP, generated hostname, and `k3s-agent` on a worker. Keep the previous deployment until those checks pass. Use the rollback procedure above if necessary.

The images may enable `bootc-fetch-apply-updates.timer`, but unattended activation is not dependable on the tested devices. Pause it on affected machines rather than allowing an unexpected apply attempt:

```bash
sudo systemctl disable --now bootc-fetch-apply-updates.timer
```

**The awkward compromise:** bootc and `image-builder` are a pragmatic compromise for this air-gapped homelab, not a perfect unattended lifecycle. They still provide declarative OCI images, local registry distribution, reproducible QCOW2/raw installation media, and deployment rollback without introducing a larger provisioning platform. In exchange, this environment currently requires manual finalization and staged operator verification. Treat that as the normal repository procedure until repeated device testing proves a simpler bootc update path reliable.

## Stage 3: Install physical machines without Anaconda

Use this stage after the VM workflow is comfortable. Two installation methods are available:

| Method | Best use |
| --- | --- |
| **1: HTTP raw streaming (recommended)** | A few physical machines, slow recovery USBs, and low-RAM installer environments; streams directly to the target with little local file I/O |
| **2: Containerized `bootc install`** | Fast installer storage or an already-available payload image; retains the native OCI-image installation workflow |

Both methods erase the selected target disk. Use compatible machine architecture and test the media in a VM first. Select the correct role image: the router contains machine-specific NetworkManager and PPPoE configuration and must only be installed on the router. The unified worker image can be installed on any fresh worker; each generates its own persistent hostname on first boot.

### Method 1: Stream a compressed raw image over HTTP (recommended)

This method avoids a Podman pull entirely. The build machine creates and compresses the disk, `templocal.lan:5001` serves it, and the recovery system performs one streaming decompression and write to the internal disk. It does not store the payload on the recovery USB and needs no custom Anaconda ISO.

1. **Build the role's raw image on the build machine.**

   For the unified worker:

   ```bash
   make worker-raw TAG=latest
   ```

   The output is `output/worker.raw` with the generic `blueprint.toml`. Use `make router-raw` for `output/router.raw` and `router/blueprint.toml`, or `make raw` for the generic `output/disk.raw`.

   Raw images are sparse on the build host: their apparent size may be 10 GiB while allocated host storage is smaller. Compression reduces storage and transfer size, but installation still writes the full virtual size to the target. Check that the target is large enough:

   ```bash
   qemu-img info output/worker.raw | grep 'virtual size'
   ```

2. **Prepare a recovery USB if needed.**

   A standard Fedora Live/rescue USB with `curl`, `zstd`, and `dd` is sufficient. Alternatively, write an unbooted role raw image to a USB stick to obtain a runnable recovery system. First identify the USB device independently from any installation target:

   ```bash
   lsblk -d -o NAME,SIZE,MODEL,SERIAL,TRAN
   ```

   Then write it, replacing `/dev/sdX` with the verified **whole USB device**:

   ```bash
   sudo dd if=output/worker.raw of=/dev/sdX bs=4M status=progress conv=fsync
   sync
   ```

   This erases the USB. A router recovery USB activates the real router network and PPPoE profiles, so use it only on the intended router. A worker recovery USB starts its normal services; stop its agent during recovery as shown below.

3. **Compress and publish the installation image.**

   Use the original, unbooted raw file on the build machine, not a copy of a USB or disk after it has booted and generated machine-local identity:

   ```bash
   zstd -f output/worker.raw -o output/worker.raw.zst
   ```

   Copy `output/worker.raw.zst` into the directory published by the existing HTTP file server at `templocal.lan:5001`.

4. **Boot the recovery environment on the destination machine.**

   Log in with the recovery image's configured account. If it uses the worker image, prevent its agent from temporarily joining the cluster:

   ```bash
   sudo systemctl stop k3s-agent
   ```

   Identify the **whole internal target disk**, not the recovery USB or one of its partitions:

   ```bash
   lsblk -d -o NAME,SIZE,MODEL,SERIAL,TRAN
   ```

5. **Stream directly to the internal disk.**

   Replace `/dev/nvme0n1` with the verified target:

   ```bash
   set -o pipefail
   curl -f http://templocal.lan:5001/worker.raw.zst \
     | zstd -dc \
     | sudo dd of=/dev/nvme0n1 bs=16M status=progress conv=fsync
   sync
   ```

   > **Destructive-operation warning:** The selected target disk is completely overwritten. Stop if its identity or capacity is uncertain. An interrupted transfer can leave a partial, unbootable installation; rerun the complete stream after correcting the problem.

6. **Shut down, remove the recovery USB, and boot the internal disk.**

Raw installation retains the blueprint's login customizations and the image's bootc update reference. The same unbooted worker raw file can install any number of fresh workers without interactive provisioning. Do not clone an already booted disk because that also clones its machine ID, generated hostname, and k3s identity.

### Method 2: Containerized bootc install (alternative)

`bootc install to-disk` must run inside the OCI image being installed. Running `sudo bootc install to-disk` directly from a booted recovery USB does not clone that USB and normally fails because it is not in the required container environment.

Set the desired payload and run it with access to the host's devices and rootful container storage:

```bash
export PAYLOAD_REF=templocal.lan:5000/worker:latest

sudo podman run --rm \
  --privileged \
  --pid=host \
  --security-opt label=disable \
  -v /var/lib/containers:/var/lib/containers \
  -v /dev:/dev \
  "$PAYLOAD_REF" \
  bootc install to-disk --filesystem ext4 /dev/sdX
```

Replace `/dev/sdX` with the verified whole target disk; it will be erased. The installed system tracks `PAYLOAD_REF` for later bootc updates. This direct installation does not inherit a raw recovery image's blueprint users, so provide login credentials separately when needed, such as with `--root-ssh-authorized-keys`.

This method is less suitable for a USB installer because Podman must pull and unpack the full OCI payload into `/var/lib/containers` on the recovery device unless it is already present. That creates substantial reads, writes, temporary storage use, and page-cache pressure on slow flash media; the raw USB does not automatically contain a reusable Podman copy of its own OS image. Prefer it when the installer has fast storage, adequate space and RAM, or the payload is already available locally.

## Stage 4: Optional custom Anaconda ISO

Return to a custom installer ISO when you need:

- An offline ISO containing the payload.
- Interactive disk, user, and network configuration.
- Unattended installations with Kickstart.
- Complex storage layouts or a polished installer for other users.

Anaconda is Fedora's installer. It partitions disks, applies machine-specific settings, invokes bootc installation logic, and configures boot. It is not required by `bootc install to-disk`.

The native `image-builder ... generic-iso` workflow requires a second container containing Anaconda and its boot environment. That additional complexity is why it is deferred here.

Upstream example:

`http://git.lan/fork/image-builder/doc/20-advanced/20-bootc/10-isos.md`

## References

- `image-builder` CLI usage: `/home/j9/work/fork/image-builder/doc/01-usage.md`
- bootc installation: <https://bootc-dev.github.io/bootc/bootc-installation.7.html>
- Fedora bootc documentation: <https://docs.fedoraproject.org/en-US/bootc/>
