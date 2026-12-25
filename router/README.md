# Fedora development router

A Fedora 45 bootc machine provides PPPoE Internet access, IPv4 forwarding, and NAT for the development network. OpenWrt is the authoritative DHCP/DNS server.

The Fedora image configures only `192.168.249.1/25`. The home network and its `192.168.249.128/25` addressing are managed outside this image.

## Deliberate scope

- Development network: `192.168.249.0/25`.
- IPv4 only; IPv6 is disabled on generated NetworkManager profiles.
- SELinux disabled through the bootc-managed `selinux=0` kernel argument.
- No filtering firewall.
- No local DNS/DHCP application or database on Fedora.
- LAN registries and bootstrap file servers use plain HTTP.
- One repository, with no Ansible requirement.

Because PPPoE connects directly to the ISP, no filtering firewall is a deliberate security tradeoff.

## Network and wiring

| Device/interface | Configuration |
| --- | --- |
| Fedora `br-lan` | `192.168.249.1/25`; development gateway |
| Fedora four-port PCIe NIC | Four members of `br-lan` |
| Fedora onboard Ethernet | Fifth member of `br-lan`; no separate IP address |
| OpenWrt port1 | `192.168.249.2/25`; authoritative DHCP/DNS |
| Fedora SFP interface | One PPPoE Internet connection and the only default route |

```text
                              PPPoE/SFP Internet
                                     |
                              Fedora router
                          br-lan 192.168.249.1/25
                +----------------+----------------+
                |                                 |
     Four PCIe Ethernet ports                Onboard Ethernet
     -> development switch/clients           -> OpenWrt port1
                                                192.168.249.2/25
```

OpenWrt advertises to development clients:

```text
Gateway: 192.168.249.1
DNS:     192.168.249.2
Domain:  lan
```

Example DHCP range: `192.168.249.50`–`192.168.249.100`.

OpenWrt uses `192.168.249.1` as its own default gateway and does not perform NAT. It provides these local records:

```text
192.168.249.5  templocal.lan
192.168.249.1  registry.lan
```

## Fedora responsibilities

- Terminate PPPoE and provide Internet access to development clients.
- Assign only `192.168.249.1/25` to `br-lan`.
- Attach all five Ethernet interfaces to `br-lan`.
- Enable `net.ipv4.ip_forward=1`.
- Retain outbound PPPoE masquerade and TCP MSS clamping.
- Use OpenWrt at `192.168.249.2` for DNS.
- Route `192.168.249.128/25` to the home network through OpenWrt at `192.168.249.2`.
- Do not provide DHCP or configure a home-network interface.

`br-lan` uses `never-default=true`. Its connected route to `192.168.249.0/25` is created automatically, and its static home route is `192.168.249.128/25 via 192.168.249.2`. PPPoE supplies the only default route.

OpenWrt already has connected routes to both networks and uses Fedora as its default gateway. It must permit forwarding between its development and home interfaces. No NAT is needed between the LANs.

## Router image contents

`router/Containerfile` includes:

- Fedora 45 bootc, `ppp`, and `NetworkManager-ppp`.
- IPv4 forwarding in `/usr/lib/sysctl.d/50-router.conf`.
- PPPoE NAT and MSS clamping in `/etc/nftables/router.nft`.
- Safe nftables reloads that replace only the router table instead of flushing future k3s/CNI rules.
- HTTP trust for `templocal.lan:5000` and `registry.lan`.
- Static NetworkManager keyfiles generated before the Podman build.

The base SELinux policy configuration remains readable during image construction. `/usr/lib/bootc/kargs.d/00-disable-selinux.toml` supplies `selinux=0` for installed systems.

## Generate NetworkManager profiles

Create the ignored values file if needed:

```bash
cp router/env.example.json router/env.json
```

Set the actual interface names and PPPoE credentials. `onboard_interface` identifies the fifth bridge port; there is deliberately no `onboard_address`. The only LAN address is:

```json
"lan_address": "192.168.249.1/25"
```

An older values file may still contain `onboard_address`; it is unused and can be removed.

Generate from the repository root:

```bash
make router-config
```

The generator writes these files to `output/router/network/`:

- `br-lan.nmconnection`
- `br-port-1.nmconnection` through `br-port-5.nmconnection`
- `isp1.nmconnection`

It does not delete other files. Manually remove stale generated profiles after topology changes.

`br-port-5` is onboard Ethernet. All generated profiles are root-only and the Containerfile copies them with one wildcard `COPY`.

The bridge profile learns DNS from `192.168.249.2`; the PPPoE profile ignores ISP-provided DNS.

## Build and review

Build each stage explicitly:

```bash
make router-config
make router-image
make router-qcow2
```

`router-image` depends on `router-config`, so running `make router-image` alone is safe: it regenerates the NetworkManager profiles before invoking Podman. The explicit `router-config` step above is optional when using the Make targets, but remains required before a raw `podman build` command.

The VM disk is `output/router.qcow2`. Import it into GNOME Boxes or use `make router-run`. For a physical installation or recovery disk, run `make router-raw`; the output is `output/router.raw` and uses `router/blueprint.toml`.

QCOW2 and raw builds declare an `admin` user through `router/blueprint.toml`, with password `fedora`, membership in `wheel` for `sudo`, Fish as the login shell, and the configured SSH key. The container installs Fish but no longer creates users or resets passwords through a boot-time service. Do not use `fedora` outside this home lab. On an existing installation, blueprint changes do not rewrite the account; after upgrading to an image containing Fish, run `sudo usermod --shell /usr/bin/fish admin` once and start a new login session.

Blueprint customizations apply to the generated disk, not the container payload. A direct containerized `bootc install` does not inherit this account; supply login credentials separately, such as a root SSH key. Occasional machine settings such as timezone are managed manually over SSH rather than through a custom first-boot service.

## Hostname and k3s node name

New installations receive OS hostname `router` from `router/files/hostname`, and k3s explicitly uses node name `router`. On the existing machine that was manually named `k3s`, `/etc` merging may retain the local hostname. Set it once before upgrading and rebooting:

```bash
sudo hostnamectl set-hostname router
```

Changing the existing k3s node name creates a new node identity. After reboot, confirm that `router` is ready before deleting the stale `k3s` entry and its old node-password secret:

```bash
k3s kubectl get nodes -o wide
k3s kubectl delete node k3s
```

Do not run the delete command if `router` has not become `Ready`, or if the old node name is still the only registered control-plane node.

Review the installed system:

```bash
hostnamectl hostname
ip -br link
ip -br address
bridge link
ip route
nmcli device status
nmcli connection show
resolvectl dns
sysctl net.ipv4.ip_forward
sudo nft list table ip router
```

Verify:

- `br-lan` has `192.168.249.1/25`.
- Onboard Ethernet is a bridge port and has no independent IP address.
- Only PPPoE provides the default route.
- `192.168.249.128/25` routes through OpenWrt at `192.168.249.2`.
- OpenWrt `192.168.249.2` is listed as DNS.
- IPv4 forwarding is `1`.
- A development client receives gateway `192.168.249.1` and DNS `192.168.249.2`.

After changing nftables files in a later image, reload without flushing k3s/CNI rules:

```bash
sudo systemctl reload nftables
```

## Build and publish updates

Normal changes no longer require a Live USB or reinstallation:

```bash
# On the build machine
make router-config
make router-image
make router-push
```

To build and publish a specific tag for a controlled upgrade:

```bash
make router-image router-push ROUTER_TAG=fix-admin
```

Replace `fix-admin` with the intended published tag. The installed router tracks the image reference selected during installation, such as `templocal.lan:5000/router:latest`.

Repeated testing on the current devices has shown that `bootc upgrade --apply` and automatic timer activation do not reliably activate staged deployments. The router container no longer enables `bootc-fetch-apply-updates.timer`. Use **Manual upgrade** in the root README for every update instead of relying on unattended activation.

After rebooting, verify the deployment:

```bash
sudo bootc status
```

If a new image breaks networking or another service, use the local console to roll back:

```bash
sudo bootc rollback
sudo systemctl reboot
```

Live USB installation is now only for initial provisioning or recovery, not ordinary image changes.

## Registry configuration

`common/files/lan-registries.conf` permits plain HTTP for Podman/bootc access to both LAN registries. `common/files/k3s-registries.yaml` independently configures both HTTP endpoints for k3s/containerd on every node; Podman configuration does not configure k3s.

Intended registry roles:

- `http://templocal.lan:5000`: low-level infrastructure images such as gateway, TLS, and database components.
- `http://registry.lan:80`: later end-user applications such as memo, media, and chat, plus their supporting images. The port may be omitted from image references.

Use explicit local image references:

```text
templocal.lan:5000/router:latest
templocal.lan:5000/gateway/component:version
registry.lan/my-app/server:1.0.0
```

## k3s control plane

The router and future workers share the versioned OCI artifact image `localhost/k3s-artifacts:v1.37.4-k3s1`. `k3s/Containerfile` builds it from these existing LAN artifacts:

| Artifact | HTTP source |
| --- | --- |
| k3s binary | `http://templocal.lan:5001/k3s` |
| Air-gap images | `http://templocal.lan:5001/k3s-airgap-images-amd64.tar.gz` |
| Checksums | `http://templocal.lan:5001/sha256sum-amd64.txt` |

The binary and archive are verified against `sha256sum-amd64.txt` when the artifact image is built. Its final `scratch` stage contains only `/k3s`, `/k3s-airgap-images-amd64.tar.gz`, and `/sha256sum-amd64.txt`. The archive remains gzip-compressed; k3s supports `.tar.gz` air-gap archives directly, so no zstd conversion is needed.

Build and publish the artifact before building its first consumer, and whenever the k3s artifacts change:

```bash
make k3s-artifacts-image k3s-artifacts-push
```

The artifact tag is deliberately independent of `ROUTER_TAG` used for router releases. `router/Containerfile` consumes it with `COPY --from=k3s-artifacts`; future workers can reuse those two instructions without downloading the files again or inheriting router configuration. Artifact builds and router builds use host networking so they can reach HTTP services bound to host-local LAN addresses.

Image-managed files:

- `/usr/local/bin/k3s`: the pinned k3s executable.
- `/usr/lib/k3s/agent/images/k3s-airgap-images-amd64.tar.gz`: image archive.
- `/etc/rancher/k3s/config.yaml`: sets the node name to `router`, binds the node, API, and advertised address to `192.168.249.1`, configures the static agent-only token, writes the admin kubeconfig with mode `0644`, and disables Traefik.
- `/etc/rancher/k3s/registries.yaml`: configures `http://templocal.lan:5000` and `http://registry.lan:80` for containerd.
- `/usr/lib/systemd/system/k3s.service`: control-plane service with an image-managed enablement link.
- `/usr/lib/systemd/system/k3s-token-upload.service`: oneshot upload of the generated node token to localdata after k3s is ready.

For the symlink import test, the service creates or replaces `/var/lib/rancher/k3s/agent/images/k3s-airgap-images-amd64.tar.gz` as a symlink to the immutable archive under `/usr/lib`. This avoids copying the archive while retaining a stable machine-local path. k3s state remains under `/var/lib/rancher` across OS updates.

The world-readable `/etc/rancher/k3s/k3s.yaml` allows `admin` to run `k3s kubectl` without `sudo`. It contains cluster-admin credentials, so mode `0644` is a home-lab convenience rather than a multi-user security boundary. Standalone `kubectl`, if installed, also needs its configuration path:

```bash
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
kubectl get nodes
```

### Token stability and recovery

The router does not override `agent-token` or `agent-token-file`. On an already initialized SQLite/kine cluster, setting either can leave `/var/lib/rancher/k3s/server/cred/passwd` inconsistent with the stored bootstrap record and cause every second restart to fail. This matches upstream k3s issue [#15181](https://github.com/k3s-io/k3s/issues/15181); the related fix is not yet available in the pinned release. Use the cluster-generated `/var/lib/rancher/k3s/server/node-token` instead. Its full `K10...` form also authenticates the cluster CA during worker joining.

If the custom token has already caused `passwd newer than datastore`, recover once without deleting the datastore:

```bash
sudo systemctl stop k3s
sudo cp -a /etc/rancher/k3s/config.yaml /root/k3s-config.yaml.bak
sudo sed -i '/^agent-token:/d' /etc/rancher/k3s/config.yaml
sudo mv /var/lib/rancher/k3s/server/cred/passwd \
  "/root/k3s-cred-passwd.$(date +%s).bak"
sudo systemctl start k3s
```

Verify with `systemctl status k3s --no-pager` and `k3s kubectl get nodes`. Do not automate deletion of `cred/passwd`, because that only masks the next restart failure.

The image-managed `k3s-token-upload.service` runs after k3s is ready and uploads the generated token to `http://localdata.lan/k3sdata/node-token` with `curl -f --retry 5 --retry-delay 5 -X PUT`. It starts automatically on later boots. To enable AWS Signature V4 authentication, copy `.env.example` to `.env` and set `LOCALDATA_AWS_ACCESS_KEY_ID` and `LOCALDATA_AWS_SECRET_ACCESS_KEY` before running `make router-image`. The build writes `/etc/localdata/curlrc`, which the upload unit reads with `curl --config`.

For an immediate upload after recovery or token rotation, run:

```bash
sudo systemctl restart k3s-token-upload
systemctl status k3s-token-upload --no-pager
```

Worker builds then retrieve the token with `make worker-token`; no SSH connection is needed.

Traefik is disabled declaratively and will be actively uninstalled from an existing cluster. ServiceLB remains enabled for a future Envoy Gateway `LoadBalancer` service. The shared air-gap archive still contains Traefik images, but k3s should not deploy Traefik resources or pods.

Build and publish a new tag from the repository root:

```bash
make router-image router-push ROUTER_TAG=test-k3s-import
```

On the router, follow **Manual upgrade** in the root README with tag `test-k3s-import`, then review k3s after reboot.

Review k3s after reboot:

```bash
systemctl status k3s --no-pager
stat -c '%a %n' /etc/rancher/k3s/k3s.yaml
k3s kubectl get nodes -o wide
k3s kubectl get pods -A
sudo k3s ctr -n k8s.io images list
journalctl -u k3s -b --no-pager | tail -100
```

The node should become `Ready`, the kubeconfig mode should be `644`, and the containerd image list should contain the preloaded images without contacting public registries. CoreDNS, local-path-provisioner, and metrics-server should run; Traefik should be absent after its existing resources finish uninstalling.

## Next stages

1. Verify the k3s control plane is `Ready` and all core images are preloaded.
2. Configure `registry.lan:80` for application images.
3. Build the unified worker container once, then create per-node raw disks with static hostnames and k3s node identities.
4. Rehearse a complete LAN-only OS and k3s update/rollback.
