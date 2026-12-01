# Copyright 2025 VDURA Inc.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

# Makefile for PanFS CSI Driver
# This Makefile provides targets for building, deploying, and managing the PanFS CSI Driver and its components.

# Define colors for output
GREEN=\033[32m
RESET=\033[0m
YELLOW=\033[33m
RED=\033[31m
BLUE=\033[36m
BOLD=\033[1m

.PHONY: help
help:
	@printf "$(BOLD)Please specify the target to build, deploy, or manage the PanFS CSI Driver and its components:$(RESET)\n\n"
	@printf "$(BOLD)Usage:$(RESET)\n\n"
	@printf "  export <VARIABLE>=<value> ...\n"
	@printf "  make $(BLUE)<targets>$(RESET)\n\n"
	@printf "  Or set the variables for one command only:\n\n"
	@printf "  make $(BLUE)<targets>$(RESET) <VARIABLE>=<value> ...\n\n"
	@printf "  The variables are listed under Environment Variables below.\n\n"
	@printf "$(BOLD)Targets:$(RESET)\n"
	@awk -v bold='$(BOLD)' -v blue='$(BLUE)' -v reset='$(RESET)' -f scripts/make-help.awk Makefile
	@printf "\n$(BOLD)Environment Variables:$(RESET)\n"
	@printf "\n  $(BOLD)$(GREEN)[Images]$(RESET)\n"
	@printf "    %-40s %s\n" "CSI_IMAGE" "Image of the PanFS CSI Driver (default: $(CSI_IMAGE))"
	@printf "    %-40s %s\n" "TENANT_OPERATOR_IMAGE" "Image of the PanFS Tenant Operator (default: $(TENANT_OPERATOR_IMAGE))"
	@printf "    %-40s %s\n" "TEST_IMAGE" "Image of the csi-sanity tests (default: $(TEST_IMAGE))"
	@printf "    %-40s %s\n" "DFC_IMAGE" "Image that build-dfc-image builds from the stub DFC"
	@printf "    %-40s %s\n" "IMAGE_PULL_SECRET_NAME" "Optional Secret that pulls the images from a private registry"
	@printf "\n  $(BOLD)$(GREEN)[Deploy Settings]$(RESET)\n"
	@printf "    %-40s %s\n" "USE_HELM" "true deploys with the Helm charts, false with the manifests (default: $(USE_HELM))"
	@printf "    %-40s %s\n" "KMM_CONFIG" "Kustomize source of the Kernel Module Management Engine (default: $(KMM_CONFIG))"
	@printf "    %-40s %s\n" "DFC_VERSION" "Version of the DFC kernel module; stub deploys a test module with Helm and without KMM"
	@printf "    %-40s %s\n" "DFC_REGISTRY" "Registry of the DFC and KMM module images"
	@printf "    %-40s %s\n" "UNINSTALL_TIMEOUT" "How long an uninstall waits for each part (default: 10m)"
	@printf "\n  $(BOLD)$(GREEN)[Realm Settings]$(RESET)\n"
	@printf "    %-40s %s\n" "REALM_API" "PanAPI address of the realm, for example panfs.example.com or https://panfs.example.com"
	@printf "    %-40s %s\n" "REALM_TOKEN" "PanAPI service account token"
	@printf "    %-40s %s\n" "REALM_CA_CERT" "Optional PEM certificate of the CA that signed the realm certificate"
	@printf "    %-40s %s\n" "REALM_INSECURE_SKIP_TLS_VERIFY" "true skips the check of the realm certificate (test realms only)"
	@printf "\n  $(BOLD)$(GREEN)[Tenant Settings]$(RESET)\n"
	@printf "    %-40s %s\n" "TENANT_NAMESPACE" "Namespace, PanfsNetwork and Helm release of the tenant; empty for a realm without tenant networks"
	@printf "    %-40s %s\n" "TENANT_NODE_SELECTOR" "Optional label key=value that selects the nodes of the tenant (default: all nodes)"
	@printf "\n  $(BOLD)$(GREEN)[Storage Class Settings]$(RESET)\n"
	@printf "    %-40s %s\n" "STORAGE_CLASS_NAME" "Name of the StorageClass (default: csi-panfs-storage-class)"
	@printf "    %-40s %s\n" "SET_STORAGECLASS_DEFAULT" "true makes it the default StorageClass (default: true only for csi-panfs-storage-class)"
	@printf "    %-40s %s\n" "STORAGESET" "Optional id or name of the storageset for new volumes (default: the first one of the tenant)"
	@printf "\n"

# Defaults:
USE_HELM ?= false

# The tenant: its namespace, its PanfsNetwork and its Helm release all have this name.
# Leave it empty for a realm that is reachable without a tenant network.
TENANT_NAMESPACE ?=
# Optional label key=value that selects the nodes of the tenant, for example panfs.vdura.com/tenant=<TENANT_NAMESPACE>.
TENANT_NODE_SELECTOR ?=

STORAGE_CLASS_NAME ?= csi-panfs-storage-class
ifeq ($(STORAGE_CLASS_NAME),csi-panfs-storage-class)
SET_STORAGECLASS_DEFAULT := true
else
SET_STORAGECLASS_DEFAULT := false
endif

CSI_IMAGE  ?= ghcr.io/panasasinc/panfs-container-storage-interface-oss/panfs-csi-driver:2.0.0
TEST_IMAGE ?= ghcr.io/panasasinc/panfs-container-storage-interface-oss/panfs-csi-sanity:stable
TENANT_OPERATOR_IMAGE ?= ghcr.io/panasasinc/panfs-container-storage-interface-oss/panfs-tenant-operator:2.0.0
# Kernel Module Management release, pinned: its main branch changes without notice
KMM_CONFIG ?= https://github.com/kubernetes-sigs/kernel-module-management/config/default?ref=v2.7.0

# The deploy and uninstall scripts in scripts/ read their settings from the environment.
export USE_HELM CSI_IMAGE DFC_VERSION DFC_REGISTRY IMAGE_PULL_SECRET_NAME TENANT_OPERATOR_IMAGE
export TENANT_NAMESPACE TENANT_NODE_SELECTOR STORAGE_CLASS_NAME SET_STORAGECLASS_DEFAULT STORAGESET
export REALM_API REALM_TOKEN REALM_CA_CERT REALM_INSECURE_SKIP_TLS_VERIFY UNINSTALL_TIMEOUT

## [Build]

.PHONY: compile-driver-bin
compile-driver-bin: ## Compile the PanFS CSI Driver binary
	@printf "$(BOLD)Compiling PanFS CSI Driver binary...$(RESET)\n"
	@mkdir -p build
	docker run --rm -v $(shell pwd):$(shell pwd) -w $(shell pwd) golang:1.27 go build -o build/panfs-csi cmd/csi-plugin/main.go
	@printf "$(GREEN)Successfully compiled PanFS CSI Driver binary$(RESET)\n\n"

.PHONY: build
build: build-driver-image build-tenant-operator-image build-dfc-image ## Build the images of the driver, the Tenant Operator and the stub DFC

APP_VERSION ?= $(shell git describe --tags --always --dirty)
BUILD_DATE ?= $(shell date -u +'%Y-%m-%dT%H:%M:%SZ')

.PHONY: build-driver-image
build-driver-image: ##> Build the PanFS CSI Driver image as CSI_IMAGE
	@if [ -z "$(CSI_IMAGE)" ]; then \
		printf "$(RED)CSI_IMAGE is not set$(RESET)\n"; \
		exit 1; \
	fi
	docker build -t $(CSI_IMAGE) \
		--build-arg BUILD_DATE=$(BUILD_DATE) \
		--build-arg APP_VERSION=$(APP_VERSION) \
		--build-arg GIT_COMMIT=$(shell git rev-parse --short HEAD) \
		.
	@printf "$(GREEN)Successfully built PanFS CSI Driver Docker image: $(CSI_IMAGE)$(RESET)\n\n"

.PHONY: build-tenant-operator-image
build-tenant-operator-image: ##> Build the PanFS Tenant Operator image as TENANT_OPERATOR_IMAGE
	@if [ -z "$(TENANT_OPERATOR_IMAGE)" ]; then \
		printf "$(RED)TENANT_OPERATOR_IMAGE is not set$(RESET)\n"; \
		exit 1; \
	fi
	docker build -t $(TENANT_OPERATOR_IMAGE) \
		-f Dockerfile.tenant-operator \
		--platform linux/amd64 \
		--build-arg BUILD_DATE=$(BUILD_DATE) \
		--build-arg APP_VERSION=$(APP_VERSION) \
		--build-arg VERSION=$(APP_VERSION) \
		--build-arg GIT_COMMIT=$(shell git rev-parse --short HEAD) \
		.
	@printf "$(GREEN)Successfully built PanFS Tenant Operator Docker image: $(TENANT_OPERATOR_IMAGE)$(RESET)\n\n"

.PHONY: build-dfc-image
build-dfc-image: ##> Build the stub DFC image (a test kernel module) as DFC_IMAGE
	@printf "$(BOLD)Building the stub DFC image...$(RESET)\n"
	@if [ -z "$(DFC_IMAGE)" ]; then \
		printf "$(RED)DFC_IMAGE is not set$(RESET)\n"; \
		exit 1; \
	fi
	docker build -t $(DFC_IMAGE) -f dfc/Dockerfile.stub dfc/
	@printf "$(GREEN)Successfully built the stub DFC image: $(DFC_IMAGE)$(RESET)\n\n"

## [Test]

.PHONY: build-test-image
build-test-image: ## Build the csi-sanity test image as TEST_IMAGE
	@printf "$(BOLD)Building test image for the PanFS CSI Driver...$(RESET)\n"
	@if [ -z "$(TEST_IMAGE)" ]; then \
		printf "$(RED)Error: TEST_IMAGE is not set$(RESET)\n"; \
		exit 1; \
	fi
	docker build -t $(TEST_IMAGE) \
		-f tests/csi_sanity/Dockerfile \
		tests/csi_sanity/
	@printf "$(GREEN)Successfully built test image for the PanFS CSI Driver$(RESET)\n\n"

.PHONY: run-unit-tests
run-unit-tests: ## Run the unit tests of the driver in a Go container
	@printf "$(BOLD)Running unit tests for the PanFS CSI Driver...$(RESET)\n"
	docker run --rm -v $(shell pwd):$(shell pwd) -w $(shell pwd) golang:1.27 go test -v -race ./pkg/...
	@printf "$(GREEN)Successfully ran unit tests for the PanFS CSI Driver$(RESET)\n\n"

.PHONY: coverage
coverage: ## Run the tests and write a coverage report to coverage.html
	docker run --rm -v $(shell pwd):$(shell pwd) -w $(shell pwd) golang:1.27 bash -c ' \
		go test -coverprofile=coverage.out ./...; \
		go tool cover -html=coverage.out -o coverage.html \
	'
	@printf "$(GREEN)Successfully generated code coverage report$(RESET)\n\n"

.PHONY: sanity-check
sanity-check: ## Run csi-sanity against CSI_IMAGE with Docker Compose (needs TEST_IMAGE)
	@printf '$(BOLD)Smoke tests using csi-sanity:$(RESET)\n'
	@printf '  %-25s "%s"\n' "CSI_IMAGE:" "$(shell [ -n '$(CSI_IMAGE)' ] && echo $(CSI_IMAGE) || echo "$(RED)unknown$(RESET)")"
	@printf '  %-25s "%s"\n' "TEST_IMAGE:" "$(shell [ -n '$(TEST_IMAGE)' ] && echo $(TEST_IMAGE) || echo "$(RED)unknown$(RESET)")"
	@if [ -z "$(CSI_IMAGE)" ] || [ -z "$(TEST_IMAGE)" ]; then \
		printf '\nPlease set the above environment variables before deploying the driver.\n'; \
		exit 1; \
	fi

	@CSI_TEST_IMAGE=$(TEST_IMAGE) \
	CSI_IMAGE=$(CSI_IMAGE) \
	docker compose -f tests/csi_sanity/docker-compose.yaml up \
		--abort-on-container-exit \
		--exit-code-from sanity_tests
	@printf "$(GREEN)Successfully ran smoke tests using csi-sanity$(RESET)\n\n"

## [Provisioning]

.PHONY: deploy-k8s-prereq
deploy-k8s-prereq: deploy-cert-manager deploy-kmm-engine ## Deploy the cluster prerequisites of the driver

.PHONY: deploy-cert-manager
deploy-cert-manager: ##> Deploy Certificate Manager
	@printf "$(BOLD)Deploying Certificate Manager...$(RESET)\n"
	@helm repo add jetstack https://charts.jetstack.io --force-update
	@helm upgrade --install \
		cert-manager jetstack/cert-manager \
		--namespace cert-manager \
		--create-namespace \
		--version v1.18.2 \
		--set crds.enabled=true
	@printf "\n$(BOLD)Checking Resources in 'cert-manager' namespace...$(RESET)\n"
	kubectl get all -n cert-manager
	@printf "$(GREEN)Successfully deployed Certificate Manager$(RESET)\n\n"

.PHONY: deploy-kmm-engine
deploy-kmm-engine: deploy-cert-manager ##> Deploy Kernel Module Management Engine (deploys Certificate Manager first)
	@printf "$(BOLD)Deploying Kernel Module Management Engine...$(RESET)\n"
	kubectl apply --server-side -k "$(KMM_CONFIG)"
	kubectl get crd | grep kmm
	@printf "$(GREEN)Successfully deployed Kernel Module Management Engine$(RESET)\n\n"

# Every part has a script in scripts/ with the commands info, check, deploy and uninstall. A deploy uses Helm when
# USE_HELM=true and the manifests otherwise; an uninstall uses Helm exactly when the part has a Helm release.
# A target marked with "##>" is a step of the target above it; `make help` prints it indented under that target.

.PHONY: deploy-csi-all
deploy-csi-all: ## Check every setting, then deploy the whole stack in this order
	@scripts/driver.sh check
	@scripts/tenant-operator.sh check
	@scripts/tenant.sh check
	@scripts/storageclass.sh check
	@$(MAKE) --no-print-directory deploy-csi-driver
	@$(MAKE) --no-print-directory deploy-tenant-operator
	@$(MAKE) --no-print-directory deploy-tenant
	@$(MAKE) --no-print-directory deploy-storageclass

.PHONY: deploy-csi-driver
deploy-csi-driver: ##> Deploy the PanFS CSI Driver (includes DFC) into the namespace csi-panfs
	@scripts/driver.sh deploy

.PHONY: deploy-tenant-operator
deploy-tenant-operator: ##> Deploy the PanFS Tenant Operator and its CRDs into the namespace csi-panfs
	@scripts/tenant-operator.sh deploy

.PHONY: deploy-tenant
deploy-tenant: ##> Deploy the tenant of TENANT_NAMESPACE: a namespace, a realm Secret and a PanfsNetwork
	@scripts/tenant.sh deploy

.PHONY: deploy-storageclass
deploy-storageclass: ##> Deploy a PanfsStorageClass, in TENANT_NAMESPACE or with a realm Secret of its own
	@scripts/storageclass.sh deploy

## [Troubleshooting]

.PHONY: status
status: ## Show what is deployed in the cluster now, and whether each part is ready
	@scripts/status.sh

# verify compares the images only with the settings that you give, never with the default images of this file.
VERIFY_CSI_IMAGE = $(if $(filter file,$(origin CSI_IMAGE)),,$(CSI_IMAGE))
VERIFY_TENANT_OPERATOR_IMAGE = $(if $(filter file,$(origin TENANT_OPERATOR_IMAGE)),,$(TENANT_OPERATOR_IMAGE))

.PHONY: verify
verify: ## Check the health of the driver and the Tenant Operator, and their images when the image settings are set
	@CSI_IMAGE='$(VERIFY_CSI_IMAGE)' TENANT_OPERATOR_IMAGE='$(VERIFY_TENANT_OPERATOR_IMAGE)' bash tests/helper/lib/validate.sh

## [Uninstall]

.PHONY: uninstall-csi-all
uninstall-csi-all: uninstall-check ## Uninstall the whole stack in the reverse order of deploy-csi-all
	@$(MAKE) --no-print-directory uninstall-storageclass
	@$(MAKE) --no-print-directory uninstall-tenant
	@$(MAKE) --no-print-directory uninstall-tenant-operator
	@$(MAKE) --no-print-directory uninstall-csi-driver

.PHONY: uninstall-check
uninstall-check: ##> Stop while PersistentVolumes of the PanFS CSI Driver exist
	@scripts/driver.sh check-volumes

.PHONY: uninstall-storageclass
uninstall-storageclass: ##> Uninstall the PanfsStorageClass (and its own namespace when it has no tenant)
	@scripts/storageclass.sh uninstall

.PHONY: uninstall-tenant
uninstall-tenant: ##> Uninstall the tenant of TENANT_NAMESPACE: its PanfsNetwork, then its namespace
	@scripts/tenant.sh uninstall

.PHONY: uninstall-tenant-operator
uninstall-tenant-operator: ##> Uninstall the PanFS Tenant Operator and its CRDs, after the resources left
	@scripts/tenant-operator.sh uninstall

.PHONY: uninstall-csi-driver
uninstall-csi-driver: ##> Uninstall the PanFS CSI Driver
	@scripts/driver.sh uninstall

.PHONY: uninstall-k8s-prereq
uninstall-k8s-prereq: ## Uninstall the cluster prerequisites in the reverse order of deploy-k8s-prereq
	@$(MAKE) --no-print-directory uninstall-kmm
	@$(MAKE) --no-print-directory uninstall-cert-manager

.PHONY: uninstall-kmm
uninstall-kmm: ##> Uninstall the Kernel Module Management Engine
	@kubectl delete -k "$(KMM_CONFIG)"
	@printf "$(GREEN)Successfully uninstalled Kernel Module Management Engine$(RESET)\n\n"

.PHONY: uninstall-cert-manager
uninstall-cert-manager: ##> Uninstall the Certificate Manager
	@helm uninstall cert-manager --namespace cert-manager --wait
	@printf "$(GREEN)Successfully uninstalled Certificate Manager$(RESET)\n\n"

## [Prepare to Release]

.PHONY: manifests
manifests: manifest-driver manifest-tenant-operator ## Generate both sets of manifests, then the chart readmes (needs helm-docs)
	@if command -v helm-docs >/dev/null 2>&1; then \
		helm-docs --template-files Readme.md.gotmpl --output-file Readme.md; \
	else \
		printf "$(RED)Error: helm-docs not found, skipping documentation generation$(RESET)\n"; \
		exit 1; \
	fi
	@printf "$(GREEN)Successfully generated documentation for the charts$(RESET)\n\n"

.PHONY: manifest-driver
manifest-driver: ##> Generate the manifests of the PanFS CSI Driver into deploy/k8s/csi-driver
	@printf "$(BOLD)Generating manifests for the PanFS CSI Driver...$(RESET)\n"
	@mkdir -p deploy/k8s/csi-driver/
	helm template csi-panfs charts/panfs-csi-driver --namespace csi-panfs --set dfc.version="1.2.3-4 # Update with the desired DFC release version" > deploy/k8s/csi-driver/example-csi-panfs.yaml
	helm template csi-panfs charts/panfs-csi-driver --namespace csi-panfs --set imagePullSecrets[0]="<IMAGE_PULL_SECRET_NAME>" > deploy/k8s/csi-driver/template-csi-panfs.yaml
	helm template csi-panfs charts/panfs-csi-driver --namespace csi-panfs --set seLinux=false > deploy/k8s/csi-driver/template-csi-panfs-without-selinux.yaml
	helm template csi-panfs charts/panfs-csi-driver --namespace csi-panfs --set kmm.enabled=false > deploy/k8s/csi-driver/template-csi-panfs-without-kmm.yaml
	sed -i $(shell sed -h 2>&1 | grep GNU >/dev/null || echo "''") '/^# Source:/d' deploy/k8s/csi-driver/*.yaml
	@printf "$(GREEN)Successfully generated manifests for the PanFS CSI Driver$(RESET)\n\n"

.PHONY: manifest-tenant-operator
manifest-tenant-operator: ##> Generate the manifest of the PanFS Tenant Operator into deploy/k8s/tenant-operator
	@printf "$(BOLD)Generating manifests for the PanFS Tenant Operator...$(RESET)\n"
	@mkdir -p deploy/k8s/tenant-operator/
	helm template panfs-tenant-operator charts/panfs-tenant-operator --include-crds \
		--namespace csi-panfs --set test.enabled=false | \
		grep -v '^# Source:' > deploy/k8s/tenant-operator/panfs-tenant-operator.yaml
	@printf "$(GREEN)Successfully generated manifests for the PanFS Tenant Operator$(RESET)\n\n"

.PHONY: check-version
check-version: ## Check that charts, manifests and docs use one version (VERSION=X.Y.Z, default: chart appVersion)
	@bash tests/helper/lib/check-version.sh '$(VERSION)'
