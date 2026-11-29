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
	@printf "  make $(BLUE)<targets>$(RESET)\n\n"
	@printf "$(BOLD)Targets:$(RESET)\n"
	@awk -v bold='$(BOLD)' -v blue='$(BLUE)' -v reset='$(RESET)' -f scripts/make-help.awk Makefile
	@printf "\n$(BOLD)Environment Variables:$(RESET)\n\n"
	@printf "  $(BOLD)$(GREEN)[Build/Deploy Settings]$(RESET)\n"
	@printf "    TEST_IMAGE                               Full image name for the test image (for sanity tests).\n"
	@printf "    CSI_IMAGE                                Full image name for the PanFS CSI Driver (default: $(CSI_IMAGE)).\n"
	@printf "    TENANT_OPERATOR_IMAGE                    Full image name for the PanFS Tenant Operator (default: $(TENANT_OPERATOR_IMAGE)).\n"
	@printf "    DFC_IMAGE                                Full image name for the Kernel Module Management image.\n"
	@printf "    DFC_VERSION                              Version of the DFC to deploy (stub: test module, deployed with Helm, without KMM).\n"
	@printf "    DFC_REGISTRY                             Registry of the DFC and KMM module images.\n"
	@printf "    USE_HELM                                 Use Helm for deployment (true) or manifest (false) (default: $(USE_HELM)).\n"
	@printf "    IMAGE_PULL_SECRET_NAME                   Name of the image pull secret for the registry (default: $(IMAGE_PULL_SECRET_NAME)).\n\n"
	@printf "  $(BOLD)$(GREEN)[Realm Settings]$(RESET)\n"
	@printf "    REALM_API                                PanAPI address of the PanFS realm (e.g., "panfs.example.com" or "https://panfs.example.com").\n"
	@printf "    REALM_TOKEN                              PanAPI service account token.\n"
	@printf "    REALM_CA_CERT                            Optional PEM certificate of the CA that signed the realm certificate.\n"
	@printf "    REALM_INSECURE_SKIP_TLS_VERIFY           Set to true to skip the verification of the realm certificate (test realms only).\n"
	@printf "    STORAGESET                               Optional id or name of the storageset that holds new volumes (default: the first one of the tenant).\n\n"
	@printf "  $(BOLD)$(GREEN)[Tenant Settings]$(RESET)\n"
	@printf "    TENANT_NAMESPACE                         Namespace, name and Helm release of the PanfsNetwork of the tenant. Leave it empty for a realm without tenant networks.\n"
	@printf "    TENANT_NODE_SELECTOR                     Optional label key=value that selects the nodes of the tenant (default: all nodes).\n\n"
	@printf "  $(BOLD)$(GREEN)[Storage Class Settings]$(RESET)\n"
	@printf "    STORAGE_CLASS_NAME                       Name of the storage class to deploy (default: $(STORAGE_CLASS_NAME)).\n"
	@printf "    SET_STORAGECLASS_DEFAULT                 Boolean indicating if the storage class is set as default (default: true if STORAGE_CLASS_NAME is $(STORAGE_CLASS_NAME)).\n\n"

# Defaults:
USE_HELM ?= false

# The tenant: its namespace, its PanfsNetwork and its Helm release all have this name.
# Leave it empty for a realm that is reachable without a tenant network.
TENANT_NAMESPACE ?=
# Optional label key=value that selects the nodes of the tenant, for example panfs.vdura.com/tenant=acme.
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

# The deploy and uninstall scripts in scripts/ read their settings from the environment.
export USE_HELM CSI_IMAGE DFC_VERSION DFC_REGISTRY IMAGE_PULL_SECRET_NAME TENANT_OPERATOR_IMAGE
export TENANT_NAMESPACE TENANT_NODE_SELECTOR STORAGE_CLASS_NAME SET_STORAGECLASS_DEFAULT STORAGESET
export REALM_API REALM_TOKEN REALM_CA_CERT REALM_INSECURE_SKIP_TLS_VERIFY

## [Build Driver and DFC Images]

.PHONY: compile-driver-bin
compile-driver-bin: ## Compile the PanFS CSI Driver binary
	@printf "$(BOLD)Compiling PanFS CSI Driver binary...$(RESET)\n"
	@mkdir -p build
	docker run --rm -v $(shell pwd):$(shell pwd) -w $(shell pwd) golang:1.27 go build -o build/panfs-csi cmd/csi-plugin/main.go
	@printf "$(GREEN)Successfully compiled PanFS CSI Driver binary$(RESET)\n\n"

.PHONY: build
build: build-driver-image build-dfc-image ## Build both the PanFS CSI Driver and DFC images

APP_VERSION ?= $(shell git describe --tags --always --dirty)
BUILD_DATE ?= $(shell date -u +'%Y-%m-%dT%H:%M:%SZ')

.PHONY: build-driver-image
build-driver-image: ## Build the PanFS CSI Driver Docker image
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
build-tenant-operator-image: ## Build the PanFS Tenant Operator Docker image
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
build-dfc-image: ## Build the Kernel Module Management Docker image
	@printf "$(BOLD)Building Kernel Module Management Docker image...$(RESET)\n"
	@if [ -z "$(DFC_IMAGE)" ]; then \
		printf "$(RED)DFC_IMAGE is not set$(RESET)\n"; \
		exit 1; \
	fi
	docker build -t $(DFC_IMAGE) -f dfc/Dockerfile.stub dfc/
	@printf "$(GREEN)Successfully built Kernel Module Management Docker image: $(DFC_IMAGE)$(RESET)\n\n"

.PHONY: build-test-image
build-test-image: ## Build the test image for the PanFS CSI Driver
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
run-unit-tests: ## Run unit tests for the PanFS CSI Driver
	@printf "$(BOLD)Running unit tests for the PanFS CSI Driver...$(RESET)\n"
	docker run --rm -v $(shell pwd):$(shell pwd) -w $(shell pwd) golang:1.27 go test -v -race ./pkg/...
	@printf "$(GREEN)Successfully ran unit tests for the PanFS CSI Driver$(RESET)\n\n"

.PHONY: coverage
coverage: ## Get code coverage report
	docker run --rm -v $(shell pwd):$(shell pwd) -w $(shell pwd) golang:1.27 bash -c ' \
		go test -coverprofile=coverage.out ./...; \
		go tool cover -html=coverage.out -o coverage.html \
	'
	@printf "$(GREEN)Successfully generated code coverage report$(RESET)\n\n"

.PHONY: sanity-check
sanity-check: ## Run smoke tests using csi-sanity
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
	kubectl apply -k https://github.com/kubernetes-sigs/kernel-module-management/config/default
	kubectl get crd | grep kmm
	@printf "$(GREEN)Successfully deployed Kernel Module Management Engine$(RESET)\n\n"

# Every part has a script in scripts/ with the commands info, check, deploy and uninstall. A deploy uses Helm when
# USE_HELM=true and the manifests otherwise; an uninstall uses Helm exactly when the part has a Helm release.
# A target marked with "##>" is a step of the target above it; `make help` prints it indented under that target.

.PHONY: deploy-csi-all
deploy-csi-all: ## Check every setting, then deploy these four parts in this order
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

.PHONY: info
info: ## Display the settings of every part, and check them
	@scripts/driver.sh info
	@scripts/tenant-operator.sh info
	@scripts/tenant.sh info
	@scripts/storageclass.sh info

.PHONY: validate verify
validate: verify           ## Alias for verify
verify: ## Verify the installation of the PanFS CSI Driver and its components
	@scripts/driver.sh info
	@CSI_IMAGE=$(CSI_IMAGE) DFC_VERSION=$(DFC_VERSION) bash tests/helper/lib/validate.sh

## [Uninstall]

.PHONY: uninstall-csi-all
uninstall-csi-all: uninstall-check ## Stop while PersistentVolumes of the driver exist, then uninstall in the reverse order of deploy-csi-all
	@$(MAKE) --no-print-directory uninstall-storageclass
	@$(MAKE) --no-print-directory uninstall-tenant
	@$(MAKE) --no-print-directory uninstall-tenant-operator
	@$(MAKE) --no-print-directory uninstall-csi-driver

.PHONY: uninstall-storageclass
uninstall-storageclass: ##> Uninstall the PanfsStorageClass (and its own namespace when it has no tenant)
	@scripts/storageclass.sh uninstall

.PHONY: uninstall-tenant
uninstall-tenant: ##> Uninstall the tenant of TENANT_NAMESPACE: its PanfsNetwork, then its namespace
	@scripts/tenant.sh uninstall

.PHONY: uninstall-tenant-operator
uninstall-tenant-operator: ##> Uninstall the PanFS Tenant Operator and its CRDs (deletes every PanfsStorageClass and PanfsNetwork left first)
	@scripts/tenant-operator.sh uninstall

.PHONY: uninstall-csi-driver
uninstall-csi-driver: ##> Uninstall the PanFS CSI Driver
	@scripts/driver.sh uninstall

.PHONY: uninstall-check
uninstall-check: ## Check that no PersistentVolume of the PanFS CSI Driver exists
	@scripts/driver.sh check-volumes

.PHONY: uninstall-k8s-prereq
uninstall-k8s-prereq: ## Uninstall the cluster prerequisites of the driver, in the reverse order of deploy-k8s-prereq
	@$(MAKE) --no-print-directory uninstall-kmm
	@$(MAKE) --no-print-directory uninstall-cert-manager

.PHONY: uninstall-kmm
uninstall-kmm: ##> Uninstall the Kernel Module Management Engine
	@kubectl delete -k https://github.com/kubernetes-sigs/kernel-module-management/config/default
	@printf "$(GREEN)Successfully uninstalled Kernel Module Management Engine$(RESET)\n\n"

.PHONY: uninstall-cert-manager
uninstall-cert-manager: ##> Uninstall the Certificate Manager
	@helm uninstall cert-manager --namespace cert-manager --wait
	@printf "$(GREEN)Successfully uninstalled Certificate Manager$(RESET)\n\n"

## [Prepare to Release]

.PHONY: manifest-driver
manifest-driver: ## Generate manifests for the PanFS CSI Driver
	@printf "$(BOLD)Generating manifests for the PanFS CSI Driver...$(RESET)\n"
	@mkdir -p deploy/k8s/csi-driver/
	helm template csi-panfs charts/panfs-csi-driver --namespace csi-panfs --set dfc.version="1.2.3-4 # Update with the desired DFC release version" > deploy/k8s/csi-driver/example-csi-panfs.yaml
	helm template csi-panfs charts/panfs-csi-driver --namespace csi-panfs --set imagePullSecrets[0]="<IMAGE_PULL_SECRET_NAME>" > deploy/k8s/csi-driver/template-csi-panfs.yaml
	helm template csi-panfs charts/panfs-csi-driver --namespace csi-panfs --set seLinux=false > deploy/k8s/csi-driver/template-csi-panfs-without-selinux.yaml
	helm template csi-panfs charts/panfs-csi-driver --namespace csi-panfs --set kmm.enabled=false > deploy/k8s/csi-driver/template-csi-panfs-without-kmm.yaml
	sed -i $(shell sed -h 2>&1 | grep GNU >/dev/null || echo "''") '/^# Source:/d' deploy/k8s/csi-driver/*.yaml
	@printf "$(GREEN)Successfully generated manifests for the PanFS CSI Driver$(RESET)\n\n"

.PHONY: manifest-tenant-operator
manifest-tenant-operator: ## Generate manifests for the PanFS Tenant Operator
	@printf "$(BOLD)Generating manifests for the PanFS Tenant Operator...$(RESET)\n"
	@mkdir -p deploy/k8s/tenant-operator/
	helm template panfs-tenant-operator charts/panfs-tenant-operator --include-crds \
		--namespace csi-panfs --set test.enabled=false | \
		grep -v '^# Source:' > deploy/k8s/tenant-operator/panfs-tenant-operator.yaml
	@printf "$(GREEN)Successfully generated manifests for the PanFS Tenant Operator$(RESET)\n\n"

.PHONY: manifests
manifests: manifest-driver manifest-tenant-operator ## Generate manifests for the PanFS CSI Driver and the Tenant Operator, and the chart readmes
	@if command -v helm-docs >/dev/null 2>&1; then \
		helm-docs --template-files Readme.md.gotmpl --output-file Readme.md; \
	else \
		printf "$(RED)Error: helm-docs not found, skipping documentation generation$(RESET)\n"; \
		exit 1; \
	fi
	@printf "$(GREEN)Successfully generated documentation for the charts$(RESET)\n\n"

.PHONY: check-version
check-version: ## Check that charts, manifests and docs use one driver version (VERSION=X.Y.Z, default: chart appVersion)
	@bash tests/helper/lib/check-version.sh '$(VERSION)'
