# Fedora k3s worker

The worker uses **one unified Fedora 45 bootc container image** and **one small blueprint per physical node**. The container supplies the OS, DHCP, k3s agent, and registry configuration. The blueprint supplies login credentials and a stable hostname/Kubernetes node identity for the resulting QCOW2 or raw disk.

There are deliberately no admin-user, hostname-generation, first-boot, or automatic OS-update services in the worker container.

## Container and blueprint boundary

The current image-builder/Fedora bootc path does not provide one easy, consistent solution for users, timezone, hostname, and first-boot configuration across raw images and direct `bootc install`. In particular, this bootc disk path does not support `customizations.hostname` or `customizations.timezone`, but it does support users, files, and directories.

This repository therefore uses:

- **Containerfile** for shared packages, files, DHCP, and k3s.
- **Blueprint** for disk-specific users, `/etc/hostname`, and k3s `node-name`.
- **Manual SSH administration** for occasional settings such as timezone and for OS upgrades.

Direct containerized installation does not inherit blueprint users or files. Supply login credentials and node identity separately when using that alternative.

## Per-node blueprints

`worker/blueprints/worker-1.toml` and `worker-2.toml` each create the disposable `admin` account plus:

```text
/etc/hostname
/etc/rancher/k3s/config.yaml.d/10-node-name.yaml
```

For example, worker 1 receives:

```yaml
node-name: worker-1
```

The k3s node name is explicit and independent of DHCP or hostname discovery. `k3s-agent.service` has:

```ini
ConditionPathExists=/etc/rancher/k3s/config.yaml.d/10-node-name.yaml
ConditionPathExists=/etc/rancher/k3s/node-token
```

Consequently, a per-node raw/QCOW2 installation starts its agent automatically with the correct static identity **after its generated join token is provisioned**. An uncustomized direct installation remains unjoined instead of registering an accidental default hostname or retrying without credentials.

## Join token retrieval

`worker-image` runs `worker-token` first, downloading `K3S_TOKEN_URL` (default `http://localdata.lan/k3sdata/node-token`) into `output/worker/node-token` with `curl -f`. Override `K3S_TOKEN_URL` if needed. The Containerfile installs the downloaded token at `/etc/rancher/k3s/node-token`.

For authenticated access, copy `.env.example` to `.env` and set `LOCALDATA_AWS_ACCESS_KEY_ID` and `LOCALDATA_AWS_SECRET_ACCESS_KEY`. Make reads these values for signed curl requests and passes them to the router image build.

## Build and publish

Build and publish the shared artifact if needed, then build the unified worker container once:

```bash
make k3s-artifacts-image k3s-artifacts-push
make worker-image worker-push
```

`WORKER_TAG` is defined only in the Makefile; override it when intentionally publishing a different worker release. The local image uses `localhost/worker:${WORKER_TAG}`, while publication writes both `templocal.lan:5000/worker:${WORKER_TAG}` and remote `latest`. Disk builds use the local source and record remote `latest` for bootc updates. Router releases use the independent `ROUTER_TAG` value instead.

Build a disk for a specific node by setting `NODE`:

```bash
# output/worker-1.qcow2, using worker/blueprints/worker-1.toml
make worker-qcow2 NODE=worker-1

# output/worker-2.raw, using worker/blueprints/worker-2.toml
make worker-raw NODE=worker-2
```

Use the QCOW2 file in GNOME Boxes. For physical installation, run `make compress-raw` to create the corresponding `NODE.raw.zst`, then use root README **Stage 3, Method 1: HTTP raw streaming**. Install each raw disk only on its intended node.

To add another worker, copy a blueprint, replace the hostname and `node-name`, and build with the new `NODE` name. The container image does not need to change.

## First boot and manual settings

Log in using the blueprint-provided `admin` account. DHCP, hostname, and k3s node identity are already configured by the per-node disk. Check the agent:

```bash
hostnamectl hostname
ip -br address
systemctl status k3s-agent --no-pager
```

Set optional local preferences such as timezone manually over SSH rather than adding another image-managed service:

```bash
sudo timedatectl set-timezone Region/City
```

For an uncustomized direct installation, create the same node-name drop-in manually, set `/etc/hostname` if desired, and then run `sudo systemctl start k3s-agent`. The image-managed enablement link starts it on later boots once the identity file exists.

## Pin storage workloads to a static node

Use the explicit k3s node name for `hostPath`, local persistent volumes, or other node-local filesystem storage:

```yaml
nodeSelector:
  kubernetes.io/hostname: worker-1
```

This avoids depending on the worker's DHCP address. Use persistent-volume claims and appropriate node affinity where the storage driver supports them; `hostPath` still requires careful backup and placement because its data does not follow a pod to another node.

Do not change `node-name` casually after applications depend on it. A rename creates a different Kubernetes node identity.

## Migrating an existing worker

Before upgrading a worker from an older image that generated its hostname, create the identity drop-in using its **current Kubernetes node name** so the new agent condition preserves that identity. For a node currently named `worker-1`:

```bash
sudo mkdir -p /etc/rancher/k3s/config.yaml.d
printf 'node-name: worker-1\n' | sudo tee /etc/rancher/k3s/config.yaml.d/10-node-name.yaml
sudo chmod 0600 /etc/rancher/k3s/config.yaml.d/10-node-name.yaml
```

Replace `worker-1` with the actual name shown by `k3s kubectl get nodes` or `hostnamectl hostname`. If deliberately changing to a new static name, expect a new Kubernetes node identity and remove the old node only after the replacement is `Ready`.

## Verify

After each worker boots, check from the router:

```bash
k3s kubectl get nodes -o wide
k3s kubectl get pods -A -o wide
```

`router`, `worker-1`, and any other configured workers should become `Ready`. The workers can advertise different DHCP addresses over time without changing their node names. Optional local diagnostics are:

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

## Reinstalling a node with the same name

A reinstall removes the machine-local k3s node password while the cluster retains the old node-password secret. Before reinstalling a worker with the same `node-name`, back up its local data and delete its old Kubernetes node so the secret is removed:

```bash
k3s kubectl delete node worker-1
```

This is different from an in-place bootc upgrade, which preserves `/etc` and `/var` and normally retains node identity.

## Updates and rollback

The worker container does not enable `bootc-fetch-apply-updates.timer`. Publish updates to the same unified worker tag and use **Manual upgrade** in the root README on each machine. The per-node blueprint files persist under `/etc`, so OS updates do not require rebuilding node-specific container images.

After upgrading and rebooting, verify the OS deployment, DHCP lease, static hostname, agent service, and node status. Keep the previous deployment available until networking and the k3s agent are confirmed healthy.
