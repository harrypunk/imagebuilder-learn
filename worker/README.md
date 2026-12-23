# Fedora k3s worker

This Fedora 45 bootc image runs a k3s agent and joins `https://192.168.249.1:6443`. It deliberately contains no PPPoE, NAT, router NetworkManager profiles, control-plane services, or static IP-forwarding sysctl. Current k3s enables the forwarding sysctls required by its agent networking itself.

## Configure on the build host

Edit the tracked `worker/env.json`:

```json
{
  "hostname": "worker-1",
  "interface": "enp1s0",
  "node_ip": "192.168.249.10"
}
```

Addresses are allocated sequentially:

| Worker | Static IPv4 |
| --- | --- |
| `worker-1` | `192.168.249.10/25` |
| `worker-2` | `192.168.249.11/25` |
| Later workers | Continue through `192.168.249.49/25` as needed |

The generator deliberately restricts worker addresses to `192.168.249.10`–`192.168.249.49`. This provides 40 static workers without overlapping existing infrastructure addresses or the example OpenWrt DHCP range of `.50`–`.100`. If more are ever needed, review and change the DHCP pool before extending the static range.

Each rendered NetworkManager profile uses:

```text
Address:  the selected node_ip with /25
Gateway:  192.168.249.1
DNS:      192.168.249.2
Domain:   lan
IPv6:     disabled
```

For `worker-2`, change `hostname` to `worker-2`, `node_ip` to `192.168.249.11`, and set the actual interface name. Use a separate `TAG=worker-2` when building so automatic updates cannot exchange the two machines' identities.

## Static join token

The router and worker templates share the fixed short token `homelab-k3s-agent`. This is intentionally reproducible, non-secret home-lab configuration. It is an agent-only credential and does not replace the server's existing token or change its bootstrap-data encryption.

The token, hostname, node name, node IP, and NetworkManager profile are rendered on the build host. No hostname, token, network, or service-start commands are needed on the worker. The agent starts automatically after network-online readiness.

## Image contents

- The same versioned k3s binary and air-gap archive as the router, copied from `templocal.lan:5000/k3s-artifacts:v1.37.4-k3s1`.
- Shared `admin` account and LAN registry trust from `common/files/`.
- A rendered static IPv4 NetworkManager profile.
- A rendered hostname and k3s configuration containing the matching node name, node IP, and agent token.
- `k3s-agent.service`, enabled through an image-managed link under `/usr/lib/systemd/system`.
- The same symlink-based air-gap import path under `/var/lib/rancher/k3s/agent/images/`.

## Build and publish

Build and publish the shared artifact first if it is not already available:

```bash
make k3s-artifacts-image k3s-artifacts-push
```

Build and publish `worker-1` from the repository root:

```bash
make worker-image worker-push TAG=worker-1
```

`worker-image` runs `worker-config` automatically. Generated files are written under ignored `output/worker/`:

- `hostname`, installed as `/etc/hostname`.
- `lan.nmconnection`, installed with mode `0600`.
- `k3s-config.yaml`, installed with mode `0600`.

To generate a disk for GNOME Boxes:

```bash
make worker-qcow2 TAG=worker-1
```

The output is `output/worker.qcow2`. It uses the generic `blueprint.toml` for disposable lab login access. Set `interface` to the VM's actual NIC name. Isolated or user-mode NAT networking is not a substitute for connectivity to `192.168.249.1`.

For physical installation or recovery, use the Live USB/raw recovery workflows in the root README and select `templocal.lan:5000/worker:worker-1` as the payload. Install it only on the matching worker.

## Verify

No interactive provisioning is required. After the worker boots, check from the router:

```bash
k3s kubectl get nodes -o wide
k3s kubectl get pods -A -o wide
```

Both `router` and `worker-1` should become `Ready`, and the worker should advertise `192.168.249.10`. Optional local diagnostics on the worker are:

```bash
hostnamectl hostname
ip -br address
ip route
resolvectl dns
systemctl status k3s-agent --no-pager
readlink -f /var/lib/rancher/k3s/agent/images/k3s-airgap-images-amd64.tar.gz
sudo k3s ctr -n k8s.io images list
```

The worker does not receive the cluster-admin kubeconfig. Run cluster checks on the router.

## Updates and rollback

The worker enables `bootc-fetch-apply-updates.timer` and uses the same LAN registry trust as the router. Rebuild the same worker's image with the same `TAG` to update its channel. Changing the static agent token requires updating the router and every worker together.

To test a newly published image with the current finalization workaround:

```bash
sudo bootc upgrade --tag worker-1
sudo ostree admin finalize-staged
sudo ostree admin status
sudo systemctl reboot
```

After reboot, verify the OS deployment, static IP, agent service, and node status. Keep the previous deployment available until networking and the k3s agent are confirmed healthy.
