# Learn Fedora bootc servers progressively

This guide uses **Podman** and the DNF-installed **`image-builder` CLI** to learn server image management in four stages:

1. Build and boot a server in a VM.
2. Publish updates and practise rollback.
3. Install physical machines with a normal Live USB and `bootc install`.
4. Optionally learn custom Anaconda installer ISOs later.

Do not start with a custom installer ISO. A VM separates bootc concepts from disk-installer complexity.

## Tools and concepts

- **Containerfile**: defines packages, services, and configuration for the server.
- **Podman**: builds and publishes the container image.
- **`image-builder`**: converts the container into a VM disk image.
- **`bootc`**: installs the image and manages later updates and rollbacks.
- **Anaconda**: Fedora's optional external installer; useful for interactive or offline custom ISOs, but not required for basic bootc installation.

Use `sudo podman build` with `sudo image-builder` so both access root's container storage.

## Run everything from the repository root

The repository root is the Podman build context for both images. This lets them share `config/dnf/`, `.containerignore`, and the ignored `output/` directory without copying files from parent directories.

Before building the router, create its values file and edit the interface names and PPPoE settings:

```bash
cp router/env.example.json router/env.json
```

`make router-config` uses Bun and Eta templates in `router/templates/` to generate static NetworkManager profiles in `output/router/network/`. The real values file and generated output are ignored by Git.

Raw Podman commands (run `make router-config` before the router command):

```bash
# Generic lab image
sudo podman build -t localhost/fedora-lab:45 -f Containerfile .

# Router image; paths in router/Containerfile are relative to this root context
sudo podman build --network=host -t templocal.lan:5000/router:45 -f router/Containerfile .
```

The root Makefile wraps the same commands and the QCOW2 builds:

```bash
make image          # Generic container
make qcow2          # output/disk.qcow2
make run            # Generic QEMU VM, SSH port 2222

make router-config  # Generate static NetworkManager profiles
make router-image   # Generate config + build router container
make router-qcow2   # output/router.qcow2
make router-run     # Router QEMU VM, SSH port 2223
```

Import either QCOW2 file into GNOME Boxes instead of using `make run` if preferred. `make clean` removes the shared output directory, generated router configuration, and both VM disks. `.containerignore` excludes `.git`, `node_modules`, the real router values file, and QCOW2 images while allowing generated NetworkManager files into the router build context.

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
sudo podman build \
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

sudo image-builder build \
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

Make it accessible to your user if necessary:

```bash
sudo chown -R "$(id -u):$(id -g)" output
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
sudo podman build -t "$PAYLOAD_REF" -f Containerfile .
sudo podman login quay.io
sudo podman push "$PAYLOAD_REF"
```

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

Use this stage only after the VM workflow is comfortable.

You need:

- A published payload image accessible from a registry.
- A standard Fedora Live/rescue USB with network access and Podman.
- A public copy of `bootc-lab.pub` available in the Live session.
- A target machine whose entire internal disk can be erased.

The Live USB is only the installation environment. Your custom server image replaces the target disk's operating system; no GUI workstation is installed.

### 3.1 Identify the target disk

Boot the Live USB on the target machine and run:

```bash
lsblk -d -o NAME,SIZE,MODEL,SERIAL,TRAN
```

Set the registry reference again in this new shell:

```bash
export PAYLOAD_REF=quay.io/YOUR_QUAY_USERNAME/fedora-bootc-server:latest
```

Copy the **public** key into the Live session at `$HOME/.ssh/bootc-lab.pub`. Keep the private key on your administration machine.

### 3.2 Run bootc's built-in disk installer

The following command runs `bootc install` from inside the image being installed:

```bash
sudo podman run --rm \
  --privileged \
  --pid=host \
  --ipc=host \
  --security-opt label=type=unconfined_t \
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

### 3.3 Boot and repeat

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
