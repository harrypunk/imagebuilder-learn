REGISTRY ?= quay.io
PAYLOAD_REF ?= $(REGISTRY)/your-username/fedora-bootc-server:latest
OUTPUT_DIR := output
QCOW2 := $(OUTPUT_DIR)/disk.qcow2

.PHONY: image qcow2 run ssh login push clean

image:
	sudo podman build -t "$(PAYLOAD_REF)" -f Containerfile .

qcow2: image
	mkdir -p "$(OUTPUT_DIR)"
	sudo image-builder build \
		--bootc-ref "$(PAYLOAD_REF)" \
		--bootc-default-fs ext4 \
		--blueprint "$(CURDIR)/blueprint.toml" \
		--output-dir "$(CURDIR)/$(OUTPUT_DIR)" \
		qcow2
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

ssh:
	ssh -p 2222 admin@127.0.0.1

login:
	sudo podman login $(REGISTRY)

push: image
	sudo podman push "$(PAYLOAD_REF)"

clean:
	rm -rf "$(OUTPUT_DIR)"
