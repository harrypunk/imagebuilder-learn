# Fedora bootc server USB installer

Build a minimal Fedora 45 server image and a reusable Anaconda USB installer using **Podman** and the DNF-installed **`image-builder` CLI**. No containerized image builder is used.

## Concepts

- **bootc container**: the operating-system image installed on each server.
- **`image-builder`**: converts containers into an installer ISO.
- **Anaconda**: Fedora's installer. It partitions the selected disk, configures users/networking, installs the bootc image, and sets up the bootloader.
- **Kickstart**: Anaconda's configuration language. Here it tells Anaconda which bootc image to install and which registry image to track for updates.
- **`bootc`**: manages later OS updates and rollbacks on installed servers.

The text installer is used with `inst.text`; no GUI workstation is installed.

Two containers are required:

```text
Containerfile           -> server payload -------+
                                                  +-> image-builder -> ISO -> USB
Containerfile.installer -> Anaconda environment --+
```

The payload is the server. The installer environment is temporary and is not installed as the server's desktop or management tooling.

## Requirements

- Fedora 45 `x86_64` build machine and compatible target machines.
- Podman and the DNF-installed `image-builder` CLI.
- Sufficient storage for container builds, OSBuild cache, and the ISO.

```bash
image-builder version
```

This guide uses `image-builder` 92 and its native `generic-iso` type.

## 1. Server payload

The existing `Containerfile` defines the server:

```Dockerfile
FROM quay.io/fedora/fedora-bootc:45
```

Add server packages and services there as needed. For example:

```Dockerfile
RUN dnf install -y openssh-server tmux \
    && dnf clean all \
    && systemctl enable sshd.service
```

Package changes should be built into a new image rather than installed manually on each bootc server.

## 2. Installer environment

Create `Containerfile.installer`:

```Dockerfile
FROM quay.io/fedora/fedora-bootc:45

ARG PAYLOAD_REF=quay.io/example/fedora-bootc-server:latest

RUN dnf install -qy \
    anaconda \
    anaconda-install-img-deps \
    anaconda-dracut \
    dracut-config-generic \
    dracut-network \
    net-tools \
    grub2-efi-x64-cdboot \
    plymouth \
    default-fonts-core-sans \
    default-fonts-other-sans \
    google-noto-sans-cjk-fonts \
    jq \
    xorrisofs \
    squashfs-tools \
    && dnf clean all

RUN mkdir -p /boot/efi && cp -ra /usr/lib/efi/*/*/EFI /boot/efi

RUN mkdir -p /usr/lib/image-builder/bootc
RUN cat <<EOF > /usr/lib/image-builder/bootc/iso.yaml
label: "Fedora-bootc-Server"
grub2:
  timeout: 5
  entries:
    - name: "Install Fedora bootc server"
      linux: \${kernelpath} \${root} inst.text console=tty0
      initrd: \${initrdpath}
EOF

COPY <<EOT /usr/share/anaconda/interactive-defaults.ks
bootc --source-imgref containers-storage:${PAYLOAD_REF} --target-imgref ${PAYLOAD_REF}
EOT

RUN echo "install:x:0:0:root:/root:/usr/libexec/anaconda/run-anaconda" >> /etc/passwd \
    && echo "install::14438:0:99999:7:::" >> /etc/shadow \
    && passwd -d root

RUN mv /usr/share/anaconda/list-harddrives-stub /usr/bin/list-harddrives \
    && mv /etc/yum.repos.d /etc/anaconda.repos.d \
    && ln -s /lib/systemd/system/anaconda.target /etc/systemd/system/default.target \
    && rm -v /usr/lib/systemd/system-generators/systemd-gpt-auto-generator

RUN ln -s /usr/lib/systemd/system/anaconda-shell@.service /usr/lib/systemd/system/autovt@.service

RUN mkdir -p /usr/lib/systemd/logind.conf.d
COPY <<EOT /usr/lib/systemd/logind.conf.d/anaconda-shell.conf
[Login]
ReserveVT=2
EOT

RUN mkdir -p "$(realpath /root)" \
    && kernel=$(kernel-install list --json pretty | jq -r '.[] | select(.has_kernel == true) | .version') \
    && DRACUT_NO_XATTR=1 dracut --force -v --zstd --reproducible --no-hostonly \
       --add "anaconda" \
       "/usr/lib/modules/${kernel}/initramfs.img" "${kernel}"

RUN mkdir -p /etc/systemd/user/pipewire.service.d/
COPY <<EOT /etc/systemd/user/pipewire.service.d/allowroot.conf
[Unit]
ConditionUser=
EOT

RUN mkdir -p /etc/systemd/user/pipewire.socket.d/
COPY <<EOT /etc/systemd/user/pipewire.socket.d/allowroot.conf
[Unit]
ConditionUser=
EOT
```

`source-imgref` is the payload embedded in the ISO. `target-imgref` is the registry reference servers use for future updates.

## 3. Build both containers

Choose a registry namespace you control:

```bash
export PAYLOAD_REF=quay.io/YOUR_QUAY_USERNAME/fedora-bootc-server:latest
```

Build with root's Podman so `sudo image-builder` can access the same storage:

```bash
sudo podman build --pull=always \
  -t "$PAYLOAD_REF" \
  -f Containerfile .

sudo podman build --pull=always \
  --build-arg PAYLOAD_REF="$PAYLOAD_REF" \
  -t localhost/fedora-bootc-installer:45 \
  -f Containerfile.installer .
```

Verify:

```bash
sudo image-builder bootc inspect --ref "$PAYLOAD_REF"
sudo image-builder bootc inspect --ref localhost/fedora-bootc-installer:45
```

The first image does not need to be pushed to build an offline ISO. Push updates before servers try to retrieve them.

## 4. Build the installer ISO

```bash
mkdir -p output

sudo image-builder build \
  --bootc-ref localhost/fedora-bootc-installer:45 \
  --bootc-installer-payload-ref "$PAYLOAD_REF" \
  --bootc-default-fs ext4 \
  --output-dir "$PWD/output" \
  generic-iso
```

Output:

```text
output/install.iso
```

Optionally change its ownership:

```bash
sudo chown -R "$(id -u):$(id -g)" output
```

Test the ISO in a VM before installing on physical machines.

## 5. Create the USB installer

Identify the USB device:

```bash
lsblk -d -o NAME,SIZE,MODEL,TRAN
```

Unmount it, then write to the **whole device**:

```bash
sudo dd if=output/install.iso of=/dev/sdX bs=4M status=progress conv=fsync
sync
```

> **Warning:** `/dev/sdX` is a placeholder. Select the correct USB device, not `/dev/sdX1`; the selected device will be erased.

## 6. Install servers

For each machine:

1. Boot from USB.
2. Select **Install Fedora bootc server**.
3. Select the target disk and configure users/networking in Anaconda.
4. Reboot after installation and remove the USB.
5. Set a unique hostname if needed:

   ```bash
   sudo hostnamectl set-hostname server01
   ```

The same ISO can install multiple compatible machines. Its embedded payload is a fixed snapshot and does not require registry access during installation.

## 7. Updates, rollback, and CI/CD

Publish a new server image after changing and testing `Containerfile`:

```bash
sudo podman build --pull=always -t "$PAYLOAD_REF" -f Containerfile .
sudo podman push "$PAYLOAD_REF"
```

In CI, store registry credentials in the CI secret store, run these build/push steps, and test the image before deployment.

Update a server and reboot into the staged deployment:

```bash
bootc status
sudo bootc update
sudo systemctl reboot
```

Roll back if necessary:

```bash
sudo bootc rollback
sudo systemctl reboot
```

Update a test server first, then roll out to other machines in controlled groups. A tag such as `latest` is the update channel; additional version or commit tags provide traceability.

An existing ISO does not change when a new image is pushed. Rebuild the ISO for a newer offline snapshot, or update newly installed servers with `bootc update`.

### Optional network installer

To download the payload during installation instead of embedding it:

1. Push the payload.
2. Change the Kickstart line to:

   ```text
   bootc --source-imgref registry:${PAYLOAD_REF} --target-imgref ${PAYLOAD_REF}
   ```

3. Rebuild the installer container.
4. Omit `--bootc-installer-payload-ref` when running `image-builder build`.

This produces a smaller ISO but requires network and registry access during installation.

## References

- Native ISO guide: `/home/j9/work/fork/image-builder/doc/20-advanced/20-bootc/10-isos.md`
- CLI usage: `/home/j9/work/fork/image-builder/doc/01-usage.md`
- Fedora bootc: <https://docs.fedoraproject.org/en-US/bootc/>
