# Learn Fedora bootc servers progressively

This guide uses **Podman** and the DNF-installed **`image-builder` CLI** to learn server image management in four stages:

1. Build and boot a server in a VM.
2. Publish updates and practise rollback.
3. Install physical machines with a Live USB or a bootable recovery USB.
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

For a worker, edit the tracked `worker/env.json` with its hostname, interface, and static IP. `make router-config` uses Bun and Eta templates in `router/templates/` to generate static NetworkManager profiles in `output/router/network/`. `make worker-config` renders the worker hostname, static NetworkManager profile, and k3s join configuration into `output/worker/`; `worker-image` runs it automatically. The router values file and all generated output are ignored by Git.

Raw Podman commands (run the matching `router-config` or `worker-config` target first):

```bash
# Generic lab image
podman build -t localhost/fedora-lab:45 -f Containerfile .

# Shared k3s artifact image; build and publish it before its first consumer
podman build --network=host \
  -t templocal.lan:5000/k3s-artifacts:v1.37.4-k3s1 \
  -f k3s/Containerfile .

# Router image; paths in router/Containerfile are relative to this root context
podman build --network=host -t templocal.lan:5000/router:45 -f router/Containerfile .

# Machine-specific k3s worker image
podman build --network=host -t templocal.lan:5000/worker:worker-1 -f worker/Containerfile .
```

The root Makefile wraps the same commands and the QCOW2 builds:

```bash
make image          # Generic container
make qcow2          # output/disk.qcow2, built in a VM
make run            # Generic QEMU VM, SSH port 2222
make login          # Rootless Skopeo registry login
make push           # Publish generic image with Skopeo

make k3s-artifacts-image  # Build the version-pinned shared k3s files
make k3s-artifacts-push   # Publish them for router and future worker builds

make router-config  # Generate static NetworkManager profiles
make router-image   # Build router container
make router-qcow2   # output/router.qcow2, built in a VM
make router-run     # Router QEMU VM, SSH port 2223
make router-push    # Publish router image with Skopeo

make worker-config  # Render one worker's hostname and k3s join configuration
make worker-image   # Render and build the k3s agent container
make worker-qcow2   # output/worker.qcow2 for GNOME Boxes
make worker-push    # Publish worker image with Skopeo
```

Import any QCOW2 file into GNOME Boxes instead of using `make run` if preferred. `make clean` removes the shared output directory, generated router configuration, and all VM disks. `.containerignore` excludes `.git`, `node_modules`, the real router values file, and QCOW2 images while allowing generated NetworkManager files into the router build context.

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

### 2.2 Update the VM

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

The update is staged separately from the running deployment. The previous deployment remains available.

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

## Stage 3: Install physical machines without Anaconda

Use this stage only after the VM workflow is comfortable. Two USB approaches are useful for routers and workers:

| USB type | Best use |
| --- | --- |
| **A: Fedora Live/rescue USB + registry** | Simplest installer; install any available router or worker image without building a custom ISO |
| **B: Bootable raw recovery USB + registry/archive** | A runnable rescue system that can also install an internal disk; useful for recovery or offline work |

Both approaches erase the selected target disk. Use compatible machine architecture and test the media in a VM first. Select the correct machine image: the router contains NetworkManager and PPPoE configuration, while each worker image contains its rendered hostname, node identity, and agent token. Do not install one machine's image on another machine.

### Approach A: Live USB + registry

You need:

- A published payload image accessible from a registry.
- A standard Fedora Live/rescue USB with network access and Podman.
- A public copy of `bootc-lab.pub` available in the Live session.
- A target machine whose entire internal disk can be erased.

The Live USB is only the installation environment. Your custom server image replaces the target disk's operating system; no GUI workstation is installed. For the LAN's HTTP registries, configure the matching insecure-registry setting in the Live session before pulling.

#### A1. Identify the target disk

Boot the Live USB on the target machine and run:

```bash
lsblk -d -o NAME,SIZE,MODEL,SERIAL,TRAN
```

Set the registry reference again in this new shell:

```bash
export PAYLOAD_REF=quay.io/YOUR_QUAY_USERNAME/fedora-bootc-server:latest
```

Copy the **public** key into the Live session at `$HOME/.ssh/bootc-lab.pub`. Keep the private key on your administration machine.

#### A2. Run bootc's built-in disk installer

The following command runs `bootc install` from inside the image being installed:

```bash
sudo podman run --rm \
  --privileged \
  --pid=host \
  --ipc=host \
  --security-opt label=disable \
  -v /var/lib/containers:/var/lib/containers \
  -v /dev:/dev \
  -v "$HOME/.ssh/bootc-lab.pub:/run/bootc-authorized_keys:ro" \
  "$PAYLOAD_REF" \
  bootc install to-disk \
    --filesystem ext4 \
    --root-ssh-authorized-keys /run/bootc-authorized_keys \
    /dev/sdX
```

> **Destructive-operation warning:** Replace `/dev/sdX` with the verified **whole target disk**, such as `/dev/nvme0n1` or `/dev/sda`, never one of its partitions. This operation erases the target. Stop if you are uncertain. Do not add `--wipe` merely to bypass a warning without checking the disk again.

This direct installer provides a simple disk layout. Use an external installer such as Anaconda for more complex storage requirements.

Because the container was run as `"$PAYLOAD_REF"`, the installed server tracks that registry reference for future `bootc update` operations.

#### A3. Boot and repeat

1. Shut down after installation.
2. Remove the Live USB.
3. Boot from the internal disk.
4. From the administration machine, connect using its private key:

   ```bash
   ssh -i ~/.ssh/bootc-lab root@SERVER_IP
   ```

5. Set a unique hostname:

   ```bash
   hostnamectl set-hostname server01
   ```

Repeat for each compatible machine. This avoids building a custom ISO, but disk selection and machine configuration are manual. Private registries also require appropriate pull credentials on the installed servers.

### Approach B: Bootable raw recovery USB

This USB is an already-installed, bootable system. It can be used for recovery by itself, or as the environment for a second installation onto an internal disk. The VM is not required.

#### B1. Build a raw recovery image

Select the role's container and blueprint. For the generic lab/worker image, use `blueprint.toml`; for the router, use the router image and `router/blueprint.toml`:

```bash
# Router example; use the appropriate worker reference/blueprint for workers.
export PAYLOAD_REF=templocal.lan:5000/router:45
export BLUEPRINT="$PWD/router/blueprint.toml"

image-builder build \
  --in-vm \
  --bootc-ref "$PAYLOAD_REF" \
  --bootc-default-fs ext4 \
  --blueprint "$BLUEPRINT" \
  --output-dir "$PWD/output" \
  --output-name recovery \
  raw
```

Output:

```text
output/recovery.raw
```

#### Raw image size and sparse blocks

The default raw image has a 10 GiB virtual size, but it is **sparse**: empty blocks may consume no host disk space. Compare:

```bash
ls -lh output/recovery.raw   # Apparent/virtual size
du -h output/recovery.raw    # Allocated host disk space
```

For example, a 10G sparse file may occupy only about 2.2G on the build host. Writing it with `dd`, however, still writes the full 10G to the USB device.

For smaller recovery media, rebuild with an explicit size such as `--image-size "4 GiB"` and test the result. Do not shrink the existing image with `qemu-img resize`, because its partitions and filesystems would not be resized safely. Leave enough room for the intended use; recovery-only media needs less space than a system expected to stage bootc updates.

Compression reduces storage and transfer size, but not the size written to USB:

```bash
zstd -f output/recovery.raw -o output/recovery.raw.zst
```

A `generic-iso` can use a compressed live filesystem, but it requires separate live-boot and initramfs configuration; it is not a drop-in replacement for this raw recovery image.

Do not write a QCOW2 file directly to USB. The raw image includes the selected blueprint's login customizations, so the router example accepts the disposable `admin`/`fedora` login.

#### B2. Write the raw image to USB

Identify the USB stick independently from any future target disk:

```bash
lsblk -d -o NAME,SIZE,MODEL,SERIAL,TRAN
```

Unmount the USB stick, then write to its whole device:

```bash
sudo dd if=output/recovery.raw of=/dev/sdX bs=4M status=progress conv=fsync
sync
```

> **USB destructive-operation warning:** `/dev/sdX` is the USB stick in this command. Verify it carefully; all its existing contents will be erased.

The router recovery USB will activate its real network and PPPoE profiles when booted. Use it only on the intended router. A worker recovery USB contains that worker's node identity and agent token; use it only on the matching worker. Neither worker images nor the generic lab image contain router PPPoE credentials.

#### B3. Boot recovery USB and install the internal disk

1. Boot the destination machine from the recovery USB.
2. Log in using the account included by the raw image's blueprint.
3. Make the role's container available again, either from the LAN registry or by importing an OCI/Docker image archive with Podman. The raw USB does **not** automatically contain a reusable Podman copy of its own OS image. Apply the same HTTP insecure-registry configuration as Approach A when using the LAN registry.
4. Run `lsblk` again and identify the **internal target disk**, not the recovery USB.
5. Set `PAYLOAD_REF` to the role being installed, make `bootc-lab.pub` available in the session, and run the containerized installation command from **A2**.
6. Shut down, remove the recovery USB, and boot the internal disk.

The direct installation in step 5 does not inherit the raw image's blueprint users. The A2 command's `--root-ssh-authorized-keys` option supplies login access to the new internal installation.

A generic recovery USB can install different worker images from the registry. Separate USB sticks are optional: use a router-specific stick for router recovery, and a generic or worker-oriented stick for worker installation and recovery.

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
