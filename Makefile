REGISTRY ?= templocal.lan:5000
PAYLOAD_REF ?= $(REGISTRY)/fedora-bootc:latest
ROUTER_REF ?= templocal.lan:5000/router:45
OUTPUT_DIR := output
QCOW2 := $(OUTPUT_DIR)/disk.qcow2
ROUTER_QCOW2 := $(OUTPUT_DIR)/router.qcow2

.PHONY: image qcow2 run router-config router-image router-qcow2 router-run clean \
	recovery-raw

image:
	sudo podman build -t "$(PAYLOAD_REF)" -f Containerfile .

qcow2:
	mkdir -p "$(OUTPUT_DIR)"
	sudo image-builder build \
		--bootc-ref "$(PAYLOAD_REF)" \
		--bootc-default-fs ext4 \
		--blueprint "$(CURDIR)/blueprint.toml" \
		--output-dir "$(CURDIR)/$(OUTPUT_DIR)" \
		qcow2
	sudo chown -R "$$(id -u):$$(id -g)" "$(OUTPUT_DIR)"

recovery-raw:
	sudo image-builder build \
		--bootc-ref "$(PAYLOAD_REF)" \
		--bootc-default-fs ext4 \
		--blueprint "$(CURDIR)/blueprint.toml" \
		--output-dir "$(CURDIR)/$(OUTPUT_DIR)" \
		--output-name recovery \
		raw
	sudo chown -R "$$(id -u):$$(id -g)" "$(OUTPUT_DIR)"

run:
	qemu-system-x86_64 \
		-enable-kvm \
		-m 4G \
		-smp 2 \
		-drive file=$(QCOW2),if=virtio,format=qcow2 \
		-netdev user,id=net0,hostfwd=tcp::2222-:22 \
		-device virtio-net-pci,netdev=net0 \
		-nographic

router-config:
	bun run router/generate.ts

router-image:
	sudo podman build --network=host -t "$(ROUTER_REF)" -f router/Containerfile .

router-qcow2:
	mkdir -p "$(OUTPUT_DIR)"
	sudo image-builder build \
		--bootc-ref "$(ROUTER_REF)" \
		--bootc-default-fs ext4 \
		--blueprint "$(CURDIR)/router/blueprint.toml" \
		--output-dir "$(CURDIR)/$(OUTPUT_DIR)" \
		--output-name router \
		qcow2
	sudo chown -R "$$(id -u):$$(id -g)" "$(OUTPUT_DIR)"

router-run:
	qemu-system-x86_64 \
		-enable-kvm \
		-m 4G \
		-smp 2 \
		-drive file=$(ROUTER_QCOW2),if=virtio,format=qcow2 \
		-netdev user,id=net0,hostfwd=tcp::2223-:22 \
		-device virtio-net-pci,netdev=net0 \
		-nographic

clean:
	rm -rf "$(OUTPUT_DIR)"
