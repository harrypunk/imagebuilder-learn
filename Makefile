-include .env

REGISTRY ?= templocal.lan:5000
K3S_TOKEN_URL ?= http://localdata.lan/k3sdata/node-token
export LOCALDATA_AWS_ACCESS_KEY_ID
export LOCALDATA_AWS_SECRET_ACCESS_KEY
PAYLOAD_REF ?= localhost/fedora-bootc:45
ROUTER_TAG ?= 3.0.2
WORKER_TAG ?= 2.0.2
ROUTER_REF ?= localhost/router:$(ROUTER_TAG)
WORKER_REF ?= localhost/worker:$(WORKER_TAG)
K3S_ARTIFACT_REF ?= localhost/k3s-artifacts:v1.37.4-k3s1
NODE ?= worker-1
WORKER_BLUEPRINT ?= $(CURDIR)/worker/blueprints/$(NODE).toml
OUTPUT_DIR := output
QCOW2 := $(OUTPUT_DIR)/disk.qcow2
ROUTER_QCOW2 := $(OUTPUT_DIR)/router.qcow2
WORKER_QCOW2 := $(OUTPUT_DIR)/$(NODE).qcow2

# $(1): local source ref, $(2): blueprint, $(3): output name, $(4): image type,
# $(5): remote ref recorded for bootc updates
define build_image
mkdir -p "$(OUTPUT_DIR)"
image-builder build \
	--in-vm \
	--bootc-ref "$(1)" \
	--bootc-target-ref "$(5)" \
	--bootc-default-fs ext4 \
	--blueprint "$(2)" \
	--output-dir "$(CURDIR)/$(OUTPUT_DIR)" \
	--output-name "$(3)" \
	$(4)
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

# $(1): local source reference, $(2): remote destination reference
define push_image
skopeo copy --dest-tls-verify=false \
	containers-storage:$(1) \
	docker://$(2)
endef

# $(1): local source ref, $(2): remote repository, $(3): version tag
# Publish the version and latest without creating a local latest tag.
define push_release
set -e; \
$(call push_image,$(1),$(2):$(3)); \
$(call push_image,$(1),$(2):latest)
endef

.PHONY: image qcow2 raw run login push k3s-artifacts-image k3s-artifacts-push \
	router-config router-image router-qcow2 router-raw router-run router-push \
	worker-token worker-image worker-qcow2 worker-raw worker-push compress-raw \
	prune-dangling clean

image:
	podman build --pull=never -t "$(PAYLOAD_REF)" -f Containerfile .

qcow2:
	$(call build_image,$(PAYLOAD_REF),$(CURDIR)/blueprint.toml,disk,qcow2,$(REGISTRY)/fedora-bootc:latest)

raw:
	$(call build_image,$(PAYLOAD_REF),$(CURDIR)/blueprint.toml,disk,raw,$(REGISTRY)/fedora-bootc:latest)

run:
	$(call run_qemu,$(QCOW2),2222)

login:
	skopeo login --tls-verify=false $(REGISTRY)

push:
	$(call push_release,$(PAYLOAD_REF),$(REGISTRY)/fedora-bootc,45)

k3s-artifacts-image:
	podman build --pull=never --network=host -t "$(K3S_ARTIFACT_REF)" -f k3s/Containerfile .

k3s-artifacts-push:
	$(call push_image,$(K3S_ARTIFACT_REF),$(REGISTRY)/k3s-artifacts:v1.37.4-k3s1)

router-config:
	bun run router/generate.ts

router-image: router-config
	podman build --pull=never --network=host \
		--build-arg K3S_ARTIFACT_IMAGE="$(K3S_ARTIFACT_REF)" \
		--build-arg LOCALDATA_AWS_ACCESS_KEY_ID \
		--build-arg LOCALDATA_AWS_SECRET_ACCESS_KEY \
		-t "$(ROUTER_REF)" -f router/Containerfile .

router-qcow2:
	$(call build_image,$(ROUTER_REF),$(CURDIR)/router/blueprint.toml,router,qcow2,$(REGISTRY)/router:latest)

router-raw:
	$(call build_image,$(ROUTER_REF),$(CURDIR)/router/blueprint.toml,router,raw,$(REGISTRY)/router:latest)

router-run:
	$(call run_qemu,$(ROUTER_QCOW2),2223)

router-push:
	$(call push_release,$(ROUTER_REF),$(REGISTRY)/router,$(ROUTER_TAG))

worker-token:
	@mkdir -p "$(OUTPUT_DIR)/worker"
	@curl --aws-sigv4 "aws:amz:us-east-1:s3" \
		--user "$${LOCALDATA_AWS_ACCESS_KEY_ID}:$${LOCALDATA_AWS_SECRET_ACCESS_KEY}" \
		-f "$(K3S_TOKEN_URL)" -o "$(OUTPUT_DIR)/worker/node-token"

worker-image: worker-token
	podman build --pull=never --network=host \
		--build-arg K3S_ARTIFACT_IMAGE="$(K3S_ARTIFACT_REF)" \
		-t "$(WORKER_REF)" -f worker/Containerfile .

worker-qcow2:
	$(call build_image,$(WORKER_REF),$(WORKER_BLUEPRINT),$(NODE),qcow2,$(REGISTRY)/worker:latest)

worker-raw:
	$(call build_image,$(WORKER_REF),$(WORKER_BLUEPRINT),$(NODE),raw,$(REGISTRY)/worker:latest)

worker-push:
	$(call push_release,$(WORKER_REF),$(REGISTRY)/worker,$(WORKER_TAG))

compress-raw:
	set -e; \
	for image in "$(OUTPUT_DIR)"/*.raw; do \
		test -f "$$image" || continue; \
		zstd -f "$$image" -o "$$image.zst"; \
	done

prune-dangling:
	podman images --filter dangling=true
	podman image prune

clean:
	rm -rf "$(OUTPUT_DIR)"
