# Router plan: bootc, k3s, and an air-gapped LAN

## Goals

Build a Fedora 45 bootc router with a single k3s control plane. Agent nodes may join later.

Preferred design:

- Keep OS, provisioning, k3s, and application definitions in this repository.
- Do not require Ansible initially; use blueprints and small bootc-native provisioning scripts where appropriate.
- Do not depend on public registries, download APIs, or hosted installation scripts at runtime.
- Use a local release bundle and registry for OS, k3s, and application artifacts.
- Keep large registry/application data off the router NVMe.

## Network layout

| Interface | Purpose | Planned configuration |
| --- | --- | --- |
| Onboard Ethernet | Management network | `192.168.233.2/24`; existing gateway appears to be `192.168.233.1` |
| Four-port PCIe NIC | LAN bridge | `br-lan`, `192.168.249.1/24`, four Ethernet bridge ports |
| SFP PCIe NIC | ISP/WAN | PPPoE; confirm ISP VLAN, MTU, and parent interface |

The management network is `192.168.233.0/24`, not `192.168.233.1/24`.

Only PPPoE should normally provide the Internet default route. Disable default-gateway/DNS use on the management connection unless multi-WAN routing is intentionally designed.

Discover interface names and MAC addresses before writing NetworkManager profiles. Do not assume that names are stable across replacement hardware.

## What belongs in the bootc image

Good candidates for the container image:

- NetworkManager PPPoE support and required network tools.
- nftables and its enabled systemd service.
- `net.ipv4.ip_forward=1` through a sysctl drop-in.
- Common firewall configuration and scripts.
- SSH and common administration tools.
- Version-pinned k3s artifacts when that stage is reached.
- An internal registry CA certificate if HTTPS is selected.

Machine-specific or sensitive data should not be baked into a reusable image:

- PPPoE username/password.
- Interface MAC addresses discovered on a particular machine.
- k3s node tokens and private keys.
- Registry credentials.
- Per-node hostnames and addresses.

Persistent k3s state belongs under `/var/lib/rancher`. Registry storage and release archives should normally live on the infrastructure host at `192.168.249.5`, not on the router.

## Can a blueprint replace Ansible?

**Not completely.** A blueprint can replace simple image-customization tasks, but it is not a general configuration-management system.

A bootc disk blueprint can currently handle items such as users, groups, files, directories, kernel arguments, and supported disk customizations. It can write static NetworkManager or nftables files into images produced by `image-builder`.

Important limitations:

1. **Direct installation does not consume the blueprint.** `bootc install to-disk` installs the OCI container. A blueprint passed to an earlier QCOW2/raw build is not automatically applied to that installation.
2. **No native bootc firstboot customization.** The OSBuild firstboot documentation marks `customizations.firstboot` as unsupported for bootc. The installed image-builder's bootc disk options also omit it.
3. **No templating or inventory.** A TOML blueprint does not replace Jinja variables, loops, per-host inventory, secret lookup, or conditional tasks.
4. **No ongoing lifecycle management.** Image build and first boot do not handle configuration drift, repeatable re-provisioning, registry population, k3s upgrades, or application reconciliation.
5. **Secrets do not belong in Git or an OCI image.** This applies equally to a blueprint and a Containerfile.

### Decision

Start without Ansible and keep one repository:

- `Containerfile` for common OS content and enabled services.
- Blueprint files for VM/raw-image customization where supported.
- Static configuration files copied into the image.
- A small, versioned bootstrap script and systemd oneshot service for tasks that genuinely require first boot.
- Per-machine values supplied separately from install media or a local protected file, never embedded as image secrets.

A custom firstboot service should be implemented and tested as part of the bootc image rather than relying on the unsupported blueprint `customizations.firstboot` feature. It should be idempotent and record completion under `/var`, not merely assume that every boot is the first boot.

This is enough for one router. Reconsider Ansible inside this same repository if multiple nodes later need recurring drift correction or coordinated changes.

References:

- <https://osbuild.org/docs/user-guide/firstboot/>
- <https://osbuild.org/docs/user-guide/blueprint-reference/>

## Air-gapped design

“Air-gapped” here means no runtime dependency on public Internet APIs. LAN services may still use local protocols and a local OCI registry.

```text
Connected build/staging machine
        |
        | controlled download, verification, and release export
        v
Versioned release bundle / removable media
        |
        v
Infrastructure host: 192.168.249.5
  - local OCI registry
  - initial static-file service
  - eventually DNS record for tempregistry.lan
        |
        +----------------+----------------+
        |                |                |
        v                v                v
   bootc router      k3s agents       application pulls
```

The registry and bootstrap DNS must not depend on the same k3s cluster that needs them to start. Run the registry outside k3s, on an independent host or directly under systemd/Podman.

### Release bundle

Each release should contain pinned versions and checksums for:

- The router bootc OCI image.
- k3s binary and installation/service files.
- Matching k3s air-gap images for the target architecture.
- k3s SELinux requirements when applicable.
- Application manifests and configuration.
- All application, CNI, pause, Pi-hole, and supporting OCI images.
- Internal CA certificates and registry configuration where applicable.

Prefer the local private-registry method for normal operation. Keep k3s air-gap archives as an initial import and recovery mechanism.

Application manifests should use explicit local image names. Avoid implicit Docker Hub references and unpinned `latest` dependencies.

References:

- <https://docs.k3s.io/installation/airgap>
- <https://docs.k3s.io/installation/private-registry>

## DNS and registry bootstrap

Planned record:

```text
tempregistry.lan -> 192.168.249.5
```

If the registry listens on port 5000, image references should look like:

```text
tempregistry.lan:5000/router:latest
```

Do not put `http://` or `https://` in the image reference itself.

Bootstrap order:

1. Give `192.168.249.5` a static LAN address.
2. Start the registry independently of k3s.
3. Until Pi-hole DNS is available, distribute a temporary `/etc/hosts` entry to the router and every agent.
4. Configure registry access before starting k3s.
5. Import/push the pinned OS, k3s, and application images.
6. Start k3s and deploy local manifests.
7. Add the permanent Pi-hole DNS record and remove temporary host entries only after resolution is verified.

Podman/bootc and k3s/containerd have separate registry trust configuration:

- Configure Podman/bootc registry trust through the containers registry configuration.
- Configure every k3s node through `/etc/rancher/k3s/registries.yaml` before k3s starts or restarts.
- For HTTP containerd endpoints, k3s requires an explicit `http://` endpoint in `registries.yaml`; otherwise it defaults to HTTPS.

HTTP is acceptable only as an isolated-lab choice with explicit insecure-registry configuration. It provides no transport authentication or encryption. Prefer HTTPS with an internal CA for the long-lived design.

After all required mirrors are configured, consider k3s's `--disable-default-registry-endpoint` option to prevent silent fallback to upstream registries in a true air gap.

## DNS, DHCP, and Pi-hole

Do not point the router's DNS at `192.168.249.1` unless a resolver actually listens there.

If Pi-hole is at another address, such as `192.168.249.5`, configure that address explicitly. Decide whether Pi-hole and the registry share the infrastructure host.

Disabling the systemd-resolved stub is only needed when a DNS server on the router itself conflicts with local port 53. A remote Pi-hole does not require this change. If the stub is disabled locally, also verify `/etc/resolv.conf` so applications do not continue querying `127.0.0.53`.

Pi-hole DHCP needs layer-2 broadcast access. Running DHCP as an ordinary k3s NodePort service is not sufficient; host networking or a non-Kubernetes deployment is simpler for initial infrastructure.

## Firewall requirements

The existing nftables template contains only PPPoE MSS clamping and outbound masquerade. Before exposing the router to the ISP:

- Add an explicit input policy that protects SSH, k3s, DNS, and registry services from the WAN.
- Add forward filtering for LAN-to-WAN traffic and established/related return traffic.
- Keep the PPPoE MSS clamp and IPv4 masquerade.
- Decide whether IPv6 will be disabled, routed, or firewalled; PPPoE IPv6 alone is not a complete LAN IPv6 design.
- Avoid a global `flush ruleset` once k3s is running because it can remove k3s/CNI rules. Manage only the router's own table where possible.

PPPoE connection profiles containing credentials must be root-only and excluded from Git.

## Implementation stages

1. **Base OS:** build and boot a minimal bootc VM; verify SSH, update, and rollback.
2. **Router networking:** test management, LAN bridge, forwarding, nftables, and PPPoE without k3s.
3. **Provisioning:** implement the minimal no-Ansible bootstrap path and test reinstall reproducibility.
4. **Local infrastructure:** establish the independent registry, static files, and temporary DNS/hosts entries.
5. **Air-gapped k3s:** install a pinned control plane and import its matching images.
6. **Applications:** deploy from local manifests and local images; then add Pi-hole and permanent DNS.
7. **Agents and upgrades:** join agents using local artifacts and rehearse a complete offline upgrade/rollback.

Keep a local console or recovery path available. A bad network image or bootc update can otherwise remove both remote access and Internet connectivity.

## Open decisions

- Is the onboard connection management-only, or a second WAN?
- Which SFP interface, ISP VLAN, and MTU are required?
- Where will Pi-hole run, and what will its LAN address be?
- Will the registry use HTTP temporarily or HTTPS with an internal CA from the start?
- Which registry port and storage path will `192.168.249.5` use?
- Which k3s version and upgrade policy will be pinned?
- Will IPv6 be supported initially or explicitly disabled/filtered?
