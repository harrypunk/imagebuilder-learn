REGISTRY ?= templocal.lan:5000
PAYLOAD_REF ?= $(REGISTRY)/fedora-bootc:45
ROUTER_TAG ?= 3.0.0
WORKER_TAG ?= 2.0.0
ROUTER_REF ?= $(REGISTRY)/router:$(ROUTER_TAG)
WORKER_REF ?= $(REGISTRY)/worker:$(WORKER_TAG)
K3S_ARTIFACT_REF ?= $(REGISTRY)/k3s-artifacts:v1.37.4-k3s1
NODE ?= worker-1
WORKER_BLUEPRINT ?= $(CURDIR)/worker/blueprints/$(NODE).toml
OUTPUT_DIR := output
QCOW2 := $(OUTPUT_DIR)/disk.qcow2
ROUTER_QCOW2 := $(OUTPUT_DIR)/router.qcow2
WORKER_QCOW2 := $(OUTPUT_DIR)/$(NODE).qcow2

# $(1): container reference, $(2): blueprint, $(3): output name, $(4): image type
define build_image
mkdir -p "$(OUTPUT_DIR)"
image-builder build \
	--in-vm \
	--bootc-ref "$(1)" \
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

# $(1): container reference to copy from rootless storage to the registry
define push_image
skopeo copy --dest-tls-verify=false \
	containers-storage:$(1) \
	docker://$(1)
endef

# $(1): selected local image reference, $(2): role repository to clean
# Keep the selected tag and latest; remove other tags for that role only.
# Named <none> entries are removed by ID to avoid ambiguous references.
define release_latest
set -e; \
if [ "$(1)" != "$(2):latest" ]; then \
	podman tag "$(1)" "$(2):latest"; \
fi; \
for entry in $$(podman images --format '{{.ID}}|{{.Repository}}:{{.Tag}}'); do \
	id=$${entry%%|*}; \
	ref=$${entry#*|}; \
	case "$$ref" in \
		"$(1)"|"$(2):latest") ;; \
		"$(2):<none>") podman image rm "$$id" ;; \
		"$(2):"*) podman image rm "$$ref" ;; \
	esac; \
done
endef

.PHONY: image qcow2 raw run login push k3s-artifacts-image k3s-artifacts-push \
	router-config router-image router-qcow2 router-raw router-run router-push \
	router-latest worker-image worker-qcow2 worker-raw worker-push worker-latest \
	prune-dangling clean

image:
	podman build --pull=never -t "$(PAYLOAD_REF)" -f Containerfile .

qcow2:
	$(call build_image,$(PAYLOAD_REF),$(CURDIR)/blueprint.toml,disk,qcow2)

raw:
	$(call build_image,$(PAYLOAD_REF),$(CURDIR)/blueprint.toml,disk,raw)

run:
	$(call run_qemu,$(QCOW2),2222)

login:
	skopeo login --tls-verify=false $(REGISTRY)

push:
	$(call push_image,$(PAYLOAD_REF))

k3s-artifacts-image:
	podman build --pull=never --network=host -t "$(K3S_ARTIFACT_REF)" -f k3s/Containerfile .

k3s-artifacts-push:
	$(call push_image,$(K3S_ARTIFACT_REF))

router-config:
	bun run router/generate.ts

router-image:
	podman build --pull=never --network=host \
		--build-arg K3S_ARTIFACT_IMAGE="$(K3S_ARTIFACT_REF)" \
		-t "$(ROUTER_REF)" -f router/Containerfile .

router-qcow2:
	$(call build_image,$(ROUTER_REF),$(CURDIR)/router/blueprint.toml,router,qcow2)

router-raw:
	$(call build_image,$(ROUTER_REF),$(CURDIR)/router/blueprint.toml,router,raw)

router-run:
	$(call run_qemu,$(ROUTER_QCOW2),2223)

router-push:
	$(call push_image,$(ROUTER_REF))

router-latest:
	$(call release_latest,$(ROUTER_REF),$(REGISTRY)/router)

worker-image:
	podman build --pull=never --network=host \
		--build-arg K3S_ARTIFACT_IMAGE="$(K3S_ARTIFACT_REF)" \
		-t "$(WORKER_REF)" -f worker/Containerfile .

worker-qcow2:
	$(call build_image,$(WORKER_REF),$(WORKER_BLUEPRINT),$(NODE),qcow2)

worker-raw:
	$(call build_image,$(WORKER_REF),$(WORKER_BLUEPRINT),$(NODE),raw)

worker-push:
	$(call push_image,$(WORKER_REF))

worker-latest:
	$(call release_latest,$(WORKER_REF),$(REGISTRY)/worker)

prune-dangling:
	podman images --filter dangling=true
	podman image prune

clean:
	rm -rf "$(OUTPUT_DIR)"
