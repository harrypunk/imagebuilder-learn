# Fedora k3s worker

This is a reusable Fedora 45 bootc image for k3s agent nodes. It joins the control plane at `https://192.168.249.1:6443` and deliberately contains no PPPoE, NAT, router NetworkManager profiles, or control-plane services.

## Image contents

- The same versioned k3s binary and air-gap archive as the router, copied from `templocal.lan:5000/k3s-artifacts:v1.37.4-k3s1`.
- Shared `admin` account, LAN registry trust, and IPv4 forwarding from `common/files/`.
- One generic NetworkManager profile that requests IPv4 through DHCP on a single LAN interface and disables IPv6.
- `k3s-agent.service`, enabled through an image-managed link under `/usr/lib/systemd/system`.
- The same symlink-based air-gap import path under `/var/lib/rancher/k3s/agent/images/`.

Use OpenWrt DHCP reservations when stable worker addresses are needed. The initial profile is intended for one connected LAN interface; a multi-homed worker needs its own reviewed network configuration.

The image does not contain a hostname or cluster credential. Set a unique hostname and install the agent token once on each worker. Both persist under `/etc` across bootc updates.

## Build and publish

Build and publish the shared artifact first if it is not already available:

```bash
make k3s-artifacts-image k3s-artifacts-push
```

Build and publish a worker release from the repository root:

```bash
make worker-image worker-push TAG=test-worker
```

To generate a disk for GNOME Boxes instead:

```bash
make worker-qcow2 TAG=test-worker
```

The output is `output/worker.qcow2`. It uses the generic `blueprint.toml` for disposable lab login access. Attach the VM NIC to the development LAN; isolated or user-mode NAT networking is not a substitute for connectivity to `192.168.249.1`.

For physical installation or recovery, use the Live USB/raw recovery workflows in the root README and select `templocal.lan:5000/worker:test-worker` as the payload.

## Provision one worker

Boot the worker and log in through its console. Confirm DHCP connectivity:

```bash
ip -br address
ip route
resolvectl dns
```

Set a unique hostname, replacing `worker-1` with the intended name:

```bash
sudo hostnamectl set-hostname worker-1
```

On the router, display the agent token:

```bash
sudo cat /var/lib/rancher/k3s/server/agent-token
```

Copy the complete `K10...` token without exposing it in shell history. On the worker, run this command, paste the token, press Enter, and then Ctrl-D:

```bash
sudo sh -c 'umask 077; cat > /etc/rancher/k3s/agent-token'
```

Verify its permissions and start the agent:

```bash
sudo chmod 0600 /etc/rancher/k3s/agent-token
sudo systemctl start k3s-agent
systemctl status k3s-agent --no-pager
```

`ConditionPathExists=/etc/rancher/k3s/agent-token` makes the service remain skipped when the token has not been provisioned. Starting the service manually is therefore required immediately after installing the token; subsequent boots start it automatically.

The worker does not receive the cluster-admin kubeconfig. Run cluster checks on the router:

```bash
k3s kubectl get nodes -o wide
k3s kubectl get pods -A -o wide
```

Both `router` and `worker-1` should become `Ready`. To inspect the worker's imported images locally:

```bash
readlink -f /var/lib/rancher/k3s/agent/images/k3s-airgap-images-amd64.tar.gz
sudo k3s ctr -n k8s.io images list
```

Repeat provisioning with a different hostname for each additional worker. The reusable image and join token do not replace per-machine hostname uniqueness.

## Updates and rollback

The worker enables `bootc-fetch-apply-updates.timer` and uses the same LAN registry trust as the router. Test a specific published tag with the same staged-finalization procedure currently used on the router:

```bash
sudo bootc upgrade --tag test-worker
sudo ostree admin finalize-staged
sudo ostree admin status
sudo systemctl reboot
```

After reboot, verify the OS deployment, agent service, and node status. Keep the previous deployment available until networking and the k3s agent are confirmed healthy.
