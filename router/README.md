# Home LAN router plan

A Fedora 45 bootc machine acts as the LAN router and a single k3s control plane. Agent nodes may join later.

## Deliberate home-LAN scope

- IPv4 only; disable IPv6 on NetworkManager connections.
- SELinux disabled; do not install the k3s SELinux package.
- No filtering firewall.
- Keep the nftables configuration required for PPPoE IPv4 masquerade and TCP MSS clamping.
- Pi-hole runs outside k3s as a simple container on the router.
- All LAN registries and bootstrap file servers use plain HTTP; no internal CA or TLS setup.
- Start without Ansible. Keep OS and provisioning files in this repository.

Because the router connects directly to the ISP through PPPoE, no filtering firewall is a deliberate security tradeoff. Bind services to LAN addresses where possible and do not expose LAN registries through the WAN.

## Network layout

| Interface | Address and purpose |
| --- | --- |
| Onboard Ethernet | `192.168.233.2/24`; ordinary connection to the existing `192.168.233.0/24` LAN, not a WAN |
| Four-port PCIe NIC | Bridge `br-lan` with `192.168.249.1/24`; four LAN bridge ports |
| SFP PCIe NIC | One PPPoE Internet connection with the only IPv4 default route |

Only PPPoE provides the default Internet route. The onboard Ethernet connection does not provide a default gateway or DNS.

The router is the LAN gateway, DNS server, and DHCP server at `192.168.249.1`.

## LAN services

| Name/address | Service | Purpose |
| --- | --- | --- |
| `192.168.249.1` | Pi-hole container on the router | LAN DNS and DHCP, outside k3s |
| `templocal.lan:5000` | Temporary HTTP OCI registry | Initial bootc and bootstrap container images |
| `http://templocal.lan:5001` | Temporary HTTP file server | Version-pinned k3s binary, air-gap archives, and related files |
| `registry.lan:80` | Permanent HTTP OCI registry | Images used by later k3s workloads and deployments |

`templocal.lan` initially uses the existing infrastructure-host plan at `192.168.249.5`. Pi-hole will provide its DNS record and the record for `registry.lan`.

The registry and file servers should not run on the router NVMe. Keep their image and file storage on the infrastructure host.

## Provisioning model

Use a simple single-repository layout:

- `Containerfile`: common OS packages, enabled services, sysctl settings, and static configuration.
- Blueprint: users and other supported customizations when building QCOW2/raw images with `image-builder`.
- Small versioned provisioning scripts: machine-specific setup that a blueprint cannot handle.
- NetworkManager profiles and PPPoE secrets installed as root-only files; never commit real credentials.

A blueprint is not applied by direct `bootc install to-disk`, and native `customizations.firstboot` is unsupported for bootc in the current tooling. If first-boot automation is needed, install a simple idempotent systemd oneshot service from the Containerfile and store its completion marker under `/var`.

## Pi-hole

Run Pi-hole directly with Podman on the router, not as a k3s workload.

- Use host networking or explicitly provide the required DNS and DHCP ports.
- Store Pi-hole configuration under `/var/lib/pihole`; this data is small compared with registry storage.
- Configure LAN DNS and DHCP to advertise `192.168.249.1` as DNS and gateway.
- Disable the systemd-resolved stub listener so the container can provide DNS on the router.
- Verify `/etc/resolv.conf` no longer sends local queries to the disabled `127.0.0.53` stub.
- Start Pi-hole before relying on `templocal.lan` or `registry.lan` DNS names.

When Pi-hole is implemented, configure resolved to use `192.168.249.1` and disable its stub listener.

## Bootstrap sequence

1. **Initial name resolution:** before Pi-hole is running, use a temporary `/etc/hosts` entry mapping `templocal.lan` to `192.168.249.5` on the installation machine.
2. **Base images:** fetch bootc and other bootstrap images from `templocal.lan:5000`.
3. **Router and DNS:** install the router, configure the static LAN interfaces, and start Pi-hole.
4. **Permanent LAN DNS:** create `templocal.lan` and `registry.lan` records in Pi-hole. Agents receive DNS and gateway settings through DHCP.
5. **k3s files:** download the pinned k3s binary, matching air-gap archive, and installation files from `http://templocal.lan:5001`.
6. **k3s:** install the single control plane without downloading from public APIs. Keep its state under `/var/lib/rancher`.
7. **Workload registry:** use `registry.lan:80` for application images and subsequent deployments.

Example image references:

```text
templocal.lan:5000/router:45
templocal.lan:5000/pihole/pihole:PINNED_VERSION
registry.lan/my-app/server:1.0.0
```

Port 80 may be omitted from `registry.lan` image references, but the registry endpoint is `http://registry.lan:80`.

## HTTP registry configuration

HTTP must be enabled separately for each client type:

- Podman/bootc: mark the LAN registries as insecure in the containers registry configuration.
- k3s/containerd: create `/etc/rancher/k3s/registries.yaml` on every server and agent before starting or restarting k3s.
- Use explicit HTTP endpoints, including `http://registry.lan:80` and `http://templocal.lan:5000` where needed.

Configuring Podman does not configure k3s, and configuring k3s does not configure bootc.

All workload manifests should reference local registry images explicitly. Do not rely on implicit Docker Hub names or downloads from public registries.

## k3s and nftables notes

- Pin the k3s version and use the matching air-gap image archive.
- SELinux is disabled, so the k3s SELinux RPM is unnecessary.
- Keep k3s API and node addresses on the LAN.
- K3s manages its own iptables/nftables rules even though there is no filtering firewall.
- Do not use a global `flush ruleset` when reloading the router's nftables configuration; it can remove k3s networking rules.
- Retain outbound PPPoE masquerade and MSS clamping from the existing router template.

## Implementation order

1. **Complete:** build and test the bootc OS in a VM.
2. **Complete:** configure the onboard LAN connection, `br-lan`, PPPoE, NAT, and MSS clamping.
3. **Current step:** start Pi-hole directly with Podman and verify LAN DNS/DHCP.
4. Prepare `templocal.lan:5000` and its HTTP file server on port 5001.
5. Install the pinned k3s control plane using local files and images.
6. Configure `registry.lan:80` and deploy applications using local images.
7. Join agent nodes and test a complete LAN-only update/reinstall.

## Stage 1 lab: base OS VM

This stage deliberately contains no router networking, Pi-hole, registry, or k3s configuration.

Files:

- `Containerfile`: Fedora 45 bootc base with SELinux disabled, shared mirror overrides, and PPPoE packages.
- `blueprint.toml`: disposable `admin`/`fedora` VM login with `wheel` access.
- Root `Makefile`: container, QCOW2, QEMU, SSH, and cleanup commands.

SELinux is disabled through `selinux=0` in `/usr/lib/bootc/kargs.d/`. The base SELinux policy configuration remains readable because bootc needs it while creating the disk deployment.

Run from the **repository root**, not from `router/`:

```bash
make router-qcow2
```

The output is `output/router.qcow2`. The tag `templocal.lan:5000/router:45` is only a local name at this stage; the build does not require the temporary registry to exist.

Either import the QCOW2 file into GNOME Boxes or run:

```bash
make router-run
```

Log in as `admin` with password `fedora` through the QEMU terminal or GNOME Boxes graphical console.

Review the base system:

```bash
getenforce
bootc status
systemctl is-enabled sshd
nmcli general status
nft --version
rpm -q ppp NetworkManager-ppp
```

Expected results include `Disabled` from `getenforce` and `enabled` from the SSH check. Stop here and review before starting network configuration.

Remove all generated VM files, including the generic lab disk, when finished:

```bash
make clean
```

## Stage 2: router networking

Static OS configuration remains in `router/files/`. NetworkManager Eta templates are in `router/templates/`, and `router/generate.ts` renders them **before** Podman builds the image.

The image includes:

- `net.ipv4.ip_forward=1` in `/usr/lib/sysctl.d/50-router.conf`.
- An nftables table for PPPoE MSS clamping and outbound IPv4 masquerade.
- An nftables systemd drop-in that reloads only the router table instead of flushing all k3s/CNI rules.
- Seven generated NetworkManager profiles with static UUIDs and automatic connection at boot.
- IPv6 disabled on all generated profiles.

### Generate machine-specific configuration

Create and edit the values file:

```bash
cp router/env.example.json router/env.json
```

Set the actual onboard, WAN, and four LAN interface names. The addresses default to the planned `192.168.233.2/24` and `192.168.249.1/24`. Add the real PPPoE username and password.

Generate static files from the repository root:

```bash
make router-config
```

This installs the locked Bun/Eta dependencies and writes root-only files to:

```text
output/router/network/onboard.nmconnection
output/router/network/br-lan.nmconnection
output/router/network/br-port-1.nmconnection
output/router/network/br-port-2.nmconnection
output/router/network/br-port-3.nmconnection
output/router/network/br-port-4.nmconnection
output/router/network/isp1.nmconnection
```

`router/env.json` and the generated output are excluded from Git. The resulting image is machine-specific and contains the PPPoE password in NetworkManager's root-only `isp1` profile, as required for automatic connection. Treat the image and any registry copy accordingly.

### Build and review

Run `make router-config` before `make router-image`. The Containerfile only copies the generated static files; it runs no templating script.

Build the configuration, container, and VM disk separately:

```bash
make router-config
make router-image
make router-qcow2
```

Review the static configuration in the VM:

```bash
nmcli connection show
sysctl net.ipv4.ip_forward
systemctl is-enabled nftables
sudo nft list table ip router
```

Expected forwarding is `1`, nftables is `enabled`, and the `ip router` table contains `lan_forward` and `outbound_nat`. Profiles with placeholder or unavailable VM interface names will not activate; use the real physical interface names for the router installation.

Created profiles:

- Onboard interface: static address, no gateway or DNS, never a default route.
- `br-lan`: static LAN address, STP disabled, no default route.
- Four Ethernet ports: bridge members of `br-lan`.
- `isp1`: PPPoE on the selected SFP interface, IPv4 default route, automatic ISP DNS until Pi-hole is configured in Stage 3.

After booting the physical router, verify:

```bash
nmcli connection show --active
ip -br address
ip route
sysctl net.ipv4.ip_forward
sudo nft list table ip router
```

After changing the static nftables files in a later image, reload safely with:

```bash
sudo systemctl reload nftables
```

Stop here for review before adding Pi-hole.

## Stage 3: Pi-hole DNS and DHCP

Pi-hole uses plain static files in `router/files/`; no Eta generation is needed for this stage.

- `pihole.container`: rootful Podman Quadlet using host networking.
- `pihole.conf`: creates the persistent `/var/lib/pihole/etc-pihole` directory.
- `lan-dns.conf`: points resolved at `192.168.249.1` and disables its stub listener.
- `hosts`: bootstrap entries for `templocal.lan` at `192.168.249.5` and `registry.lan` at `192.168.249.1`.
- `lan-registries.conf`: permits plain HTTP for `templocal.lan:5000` and `registry.lan`.

The Quadlet configures:

- DNS upstreams `223.5.5.5` and `119.29.29.29`.
- LAN domain `lan` and local records for the two registry names.
- DNS listens for requests from all sources.
- Web UI listens on all IPv4 interfaces at port `9001`, leaving port 80 available for `registry.lan`.
- DHCP range `192.168.249.101`–`192.168.249.130`.
- Gateway and DNS server `192.168.249.1`, with 12-hour leases.
- No DHCPv6.
- Persistent Pi-hole data under `/var/lib/pihole`.

The image reference is initially `templocal.lan:5000/pihole/pihole:latest`; change it to the mirrored version you want to use. Ensure that registry serves the image before booting the router. The static `/etc/hosts` entries let the router pull it before Pi-hole itself is running; Pi-hole provides the same names to other LAN clients.

Rebuild from the repository root:

```bash
make router-config
make router-image
make router-qcow2
```

Review in the VM or on the router:

```bash
systemctl status pihole --no-pager
sudo podman ps --filter name=pihole
resolvectl status
getent hosts templocal.lan registry.lan
dig @192.168.249.1 templocal.lan
dig @192.168.249.1 registry.lan
```

The Pi-hole admin interface is at `http://192.168.249.1:9001/admin`. Log in with password `password123`. This disposable lab password is stored in plain text in `pihole.container`; do not reuse it elsewhere.

Test DHCP by connecting a LAN client and confirming that its address, gateway, and DNS server come from the planned range and `192.168.249.1`. Stop here for review before preparing the k3s bootstrap files.
