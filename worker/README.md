# Fedora k3s worker

This is one unified Fedora 45 bootc image for all k3s workers. It joins `https://192.168.249.1:6443` and deliberately contains no PPPoE, NAT, router NetworkManager profiles, control-plane services, per-worker build configuration, or static IP-forwarding sysctl. Current k3s enables the forwarding sysctls required by its agent networking itself.

## Image contents

- The same versioned k3s binary and air-gap archive as the router, copied from `templocal.lan:5000/k3s-artifacts:v1.37.4-k3s1`.
- Shared `admin` account and LAN registry trust from `common/files/`.
- One generic NetworkManager profile that requests IPv4 through DHCP and disables IPv6.
- The shared static agent token `homelab-k3s-abcdef`.
- A first-boot service that assigns a persistent `worker-<random-id>` hostname.
- `k3s-agent.service`, enabled through an image-managed link under `/usr/lib/systemd/system`.
- The same symlink-based air-gap import path under `/var/lib/rancher/k3s/agent/images/`.

Use OpenWrt DHCP reservations and leases to assign stable addresses. No address, interface, hostname, or token needs to be edited when building the worker image.

## Generated hostnames

`/usr/libexec/worker-hostname` runs through `worker-hostname.service` before NetworkManager and k3s-agent. On a fresh installation it takes the first 12 characters of `/etc/machine-id`, producing a name such as:

```text
worker-1a2b3c4d5e6f
```

K3s uses that OS hostname as its node name by default. The service creates `/var/lib/k3s-worker/hostname-generated` after success, so later boots and image updates retain the same name. Existing hostnames beginning with `worker-` are preserved when migrating an earlier worker-specific installation.

K3s-agent requires this oneshot service and starts only after it completes. A hostname-generation failure therefore prevents joining with an unintended duplicate default name. The service runs before NetworkManager so DHCP can receive the generated hostname.

Use a fresh installation or fresh, unbooted QCOW2 disk for each worker. Cloning an already booted disk also clones its machine ID, hostname, and k3s node identity.

## Static join token

The router's `agent-token` and the worker's `token` are both `homelab-k3s-abcdef`. This is intentionally reproducible, non-secret home-lab configuration. It is an agent-only credential and does not replace the server's existing token or change its bootstrap-data encryption. The short token form deliberately omits the CA verification provided by a full `K10...` token.

Changing this value requires updating the router and every worker together.

## Build and publish

Build and publish the shared artifact first if it is not already available:

```bash
make k3s-artifacts-image k3s-artifacts-push
```

Build and publish the unified worker image once:

```bash
make worker-image worker-push TAG=latest
```

All workers can track this same image and update channel. There is no worker generator or machine-specific tag to maintain.

To generate a disk for GNOME Boxes:

```bash
make worker-qcow2 TAG=latest
```

The output is `output/worker.qcow2`. It uses the generic `blueprint.toml` for disposable lab login access. Attach the VM NIC to the development LAN; isolated or user-mode NAT networking is not a substitute for connectivity to `192.168.249.1`.

To generate the corresponding raw worker disk:

```bash
make worker-raw TAG=latest
```

The output is `output/worker.raw`, also using the generic blueprint. For physical installation or recovery, use root README **Stage 3, Method 1: HTTP raw streaming**. It serves `worker.raw.zst` from `templocal.lan:5001` and streams it directly to the internal target, avoiding a large Podman pull into recovery USB storage. Root Stage 3, Method 2 briefly covers the containerized `bootc install` alternative using `templocal.lan:5000/worker:latest`.

No interactive worker provisioning is required after either installation method.

## Verify

After each fresh worker boots, check from the router:

```bash
k3s kubectl get nodes -o wide
k3s kubectl get pods -A -o wide
```

The new `worker-<random-id>` node should become `Ready` and advertise its DHCP address. Optional local diagnostics on the worker are:

```bash
hostnamectl hostname
ip -br address
ip route
resolvectl dns
systemctl status worker-hostname k3s-agent --no-pager
readlink -f /var/lib/rancher/k3s/agent/images/k3s-airgap-images-amd64.tar.gz
sudo k3s ctr -n k8s.io images list
```

The worker does not receive the cluster-admin kubeconfig. Run cluster checks on the router.

## Updates and rollback

Publish updates to the same worker tag; every worker can consume that unified image without a per-worker rebuild or identity change. Use **Manual upgrade** in the root README on each machine rather than relying on `bootc upgrade --apply` or `bootc-fetch-apply-updates.timer`, which have not activated updates reliably on the tested devices.

The worker image enables the timer, but unattended activation is not dependable in this environment. Pause it on affected machines:

```bash
sudo systemctl disable --now bootc-fetch-apply-updates.timer
```

After the manual upgrade and reboot, verify the OS deployment, DHCP lease, generated hostname, agent service, and node status. Keep the previous deployment available until networking and the k3s agent are confirmed healthy.
