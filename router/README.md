# Router setup

A local machine is to be used as router of LAN devices.
fedora-bootc 45 has builtin OpenSSH server and NetworkManager. nftables to be enabled.

1. Only one nvme disk. Not to be used as large file/data storage.
2. Should be single k3s control plane. Other agent nodes join later.
3. Set ip 192.168.233.2 to Onboard ethernet port, which is connected to subnet 192.168.233.1/24.
4. A PCIe NIC with 4 ethernet ports installed. Create bridge br-lan with ip 192.168.249.1/24.
5. A PCIe NIC with SFP port installed. Setup PPPOE for ISP internet connection. Enable linux kernel ipv4 forward. Setup nftables packet clamp.
6. Disable system-resolved stub listener, for a pihole to manage LAN DNS/DHCP.
7. How to bootstrap DNS tempregistry.lan 192.168.249.5 for initial static image/data/files? Check if http registry ok for bootc/k3s/containerd.
