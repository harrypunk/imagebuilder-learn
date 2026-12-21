REGISTRY ?= templocal.lan:5000
PAYLOAD_REF ?= $(REGISTRY)/fedora-bootc:latest
ROUTER_REF ?= templocal.lan:5000/router:45
OUTPUT_DIR := output
QCOW2 := $(OUTPUT_DIR)/disk.qcow2
ROUTER_QCOW2 := $(OUTPUT_DIR)/router.qcow2

# $(1): container reference, $(2): blueprint, $(3): output name, $(4): image type
define build_image
mkdir -p "$(OUTPUT_DIR)"
sudo image-builder build \
	--bootc-ref "$(1)" \
	--bootc-default-fs ext4 \
	--blueprint "$(2)" \
	--output-dir "$(CURDIR)/$(OUTPUT_DIR)" \
	--output-name "$(3)" \
	$(4)
sudo chown -R "$$(id -u):$$(id -g)" "$(OUTPUT_DIR)"
endef

# $(1): disk path, $(2): host SSH-forwarding port
define run_qemu
qemu-system-x86_64 \
	-enable-kvm \
	-m 4G \
	-smp 2 \
	-drive file=$(1),if=virtio,format=qcow2 \
	-netdev user,id=net0,hostfwd=tcp::$(2)-:22 \
	-device virtio-net-pci,netdev=net0 \
	-nographic
endef

.PHONY: image qcow2 run router-config router-image router-qcow2 router-run clean \
	recovery-raw

image:
	sudo podman build -t "$(PAYLOAD_REF)" -f Containerfile .

qcow2:
	$(call build_image,$(PAYLOAD_REF),$(CURDIR)/blueprint.toml,disk,qcow2)

recovery-raw:
	$(call build_image,$(PAYLOAD_REF),$(CURDIR)/blueprint.toml,recovery,raw)

run:
	$(call run_qemu,$(QCOW2),2222)

router-config:
	bun run router/generate.ts

router-image:
	sudo podman build --network=host -t "$(ROUTER_REF)" -f router/Containerfile .

router-qcow2:
	$(call build_image,$(ROUTER_REF),$(CURDIR)/router/blueprint.toml,router,qcow2)

router-run:
	$(call run_qemu,$(ROUTER_QCOW2),2223)

clean:
	rm -rf "$(OUTPUT_DIR)"
