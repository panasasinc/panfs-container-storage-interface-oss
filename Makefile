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
	@awk '\
		/^## / {\
			sub(/^## /, "");\
			printf "\n  $(BOLD)%s$(RESET)\n", $$0\
		}\
		/^[a-zA-Z0-9_-]+:.*## / {\
			target = $$0; sub(/:.*/, "", target);\
			text = $$0; sub(/^.*## /, "", text);\
			printf "    $(BLUE)%-40s$(RESET) %s\n", target, text\
		}' Makefile
	@printf "\n$(BOLD)Environment Variables:$(RESET)\n\n"
	@printf "  $(BOLD)$(GREEN)[Build/Deploy Settings]$(RESET)\n"
	@printf "    TEST_IMAGE                               Full image name for the test image (for sanity tests).\n"
	@printf "    CSI_IMAGE                                Full image name for the PanFS CSI Driver (default: $(CSI_IMAGE)).\n"
	@printf "    TENANT_OPERATOR_IMAGE                    Full image name for the PanFS Tenant Operator (default: $(TENANT_OPERATOR_IMAGE)).\n"
	@printf "    DFC_IMAGE                                Full image name for the Kernel Module Management image.\n"
	@printf "    DFC_VERSION                              Version of the DFC to deploy.\n"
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
TENANT_NODE_LABEL_KEY = $(firstword $(subst =, ,$(TENANT_NODE_SELECTOR)))
TENANT_NODE_LABEL_VALUE = $(patsubst $(TENANT_NODE_LABEL_KEY)=%,%,$(TENANT_NODE_SELECTOR))
# The realm Secret of the tenant. Its name differs from the release name, so that it never collides with a Secret
# that an earlier release of the tenant chart created.
TENANT_SECRET_NAME = $(TENANT_NAMESPACE)-realm

STORAGE_CLASS_NAME ?= csi-panfs-storage-class
# With a tenant, the PanfsStorageClass goes into the namespace of the PanfsNetwork and uses its Secret.
# Without one, it gets a namespace and a realm Secret of its own, both named after the StorageClass.
STORAGE_CLASS_NAMESPACE = $(or $(TENANT_NAMESPACE),$(STORAGE_CLASS_NAME))
ifeq ($(STORAGE_CLASS_NAME),csi-panfs-storage-class)
SET_STORAGECLASS_DEFAULT := true
else
SET_STORAGECLASS_DEFAULT := false
endif

CSI_IMAGE  ?= ghcr.io/panasasinc/panfs-container-storage-interface-oss/panfs-csi-driver:2.0.0
TEST_IMAGE ?= ghcr.io/panasasinc/panfs-container-storage-interface-oss/panfs-csi-sanity:stable
TENANT_OPERATOR_IMAGE ?= ghcr.io/panasasinc/panfs-container-storage-interface-oss/panfs-tenant-operator:2.0.0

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

.PHONY: deploy-cert-manager
deploy-cert-manager: ## Deploy Certificate Manager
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
deploy-kmm-engine: deploy-cert-manager ## Deploy Kernel Module Management Engine
	@printf "$(BOLD)Deploying Kernel Module Management Engine...$(RESET)\n"
	kubectl apply -k https://github.com/kubernetes-sigs/kernel-module-management/config/default
	kubectl get crd | grep kmm
	@printf "$(GREEN)Successfully deployed Kernel Module Management Engine$(RESET)\n\n"

.PHONY: deploy-csi
deploy-csi: deploy-driver-info deploy-tenant-info deploy-storageclass-info ## Deploy the driver, the Tenant Operator, the tenant (with TENANT_NAMESPACE) and the storage class, in this order
	@$(MAKE) deploy-driver
	@$(MAKE) deploy-tenant-operator
	@$(MAKE) deploy-tenant
	@$(MAKE) deploy-storageclass

.PHONY: deploy-driver-ns-prereq
deploy-driver-ns-prereq: ## Create namespace and image pull secret for the PanFS CSI Driver
	@printf "$(BOLD)Creating namespace 'csi-panfs' and image pull secret...$(RESET)\n"
	kubectl create namespace csi-panfs --dry-run=client -o yaml | kubectl apply -f -
	@printf "$(GREEN)Created namespace 'csi-panfs'$(RESET)\n\n"
	kubectl label namespace csi-panfs pod-security.kubernetes.io/enforce=privileged --overwrite
	@printf "$(GREEN)Labeled namespace 'csi-panfs' with pod-security.kubernetes.io/enforce=privileged$(RESET)\n\n"

.PHONY: info
info: deploy-driver-info deploy-tenant-info deploy-storageclass-info

.PHONY: deploy-driver-info
deploy-driver-info: ## Display information about the PanFS CSI Driver to be installed
	@printf '$(BOLD)Deployment Method:$(RESET)\n'
	@printf '  %-25s "%s"\n' "USE_HELM:" "$(USE_HELM)"
	@printf '\n$(BOLD)Registry access settings defined through environment variables:$(RESET)\n'
	@printf '  %-25s "%s"\n' "IMAGE_PULL_SECRET_NAME:" "$(shell [ -n '$(IMAGE_PULL_SECRET_NAME)' ] && echo $(IMAGE_PULL_SECRET_NAME) || echo "$(RED)unknown$(RESET)")"
	@printf '\n$(BOLD)Driver settings defined through environment variables:$(RESET)\n'
	@printf '  %-25s "%s"\n' "CSI_IMAGE:" "$(shell [ -n '$(CSI_IMAGE)' ] && echo $(CSI_IMAGE) || echo "$(RED)unknown$(RESET)")"
	@printf '  %-25s "%s"\n' "DFC_VERSION:" "$(shell [ -n '$(DFC_VERSION)' ] && echo $(DFC_VERSION) || echo "$(RED)unknown$(RESET)")"
	@printf '  %-25s "%s"\n' "DFC_REGISTRY:" "$(shell [ -n '$(DFC_REGISTRY)' ] && echo $(DFC_REGISTRY) || echo "$(RED)unknown$(RESET)")"

	@if [ -z "$(CSI_IMAGE)" ] || [ -z "$(DFC_VERSION)" ] || [ -z "$(DFC_REGISTRY)" ]; then \
		printf '\nPlease set the above environment variables before deploying the driver.\n'; \
		exit 1; \
	fi

.PHONY: deploy-driver-with-helm
deploy-driver-with-helm:
	@printf "$(BOLD)Deploying PanFS CSI Driver using Helm chart since USE_HELM is set...$(RESET)\n"
	@if [ '$(DFC_VERSION)' = 'stub' ]; then \
		helm upgrade --install csi-panfs charts/panfs-csi-driver \
			--namespace csi-panfs \
			--set csi.image="$(CSI_IMAGE)" \
			--set csi.pullPolicy="IfNotPresent" \
			--set dfc.version="$(DFC_VERSION)" \
			--set dfc.privateRegistry="$(DFC_REGISTRY)" \
			--set dfc.pullPolicy="IfNotPresent" \
			--set kmm.enabled="false" \
			--set seLinux="false" \
			--wait; \
	else \
		helm upgrade --install csi-panfs charts/panfs-csi-driver \
			--namespace csi-panfs \
			--set csi.image="$(CSI_IMAGE)" \
			--set dfc.version="$(DFC_VERSION)" \
			--set dfc.privateRegistry="$(DFC_REGISTRY)" \
			--set imagePullSecrets[0]="$(IMAGE_PULL_SECRET_NAME)" \
			--wait; \
	fi
	@printf "$(GREEN)Successfully deployed PanFS CSI Driver$(RESET)\n\n"
	@helm get values csi-panfs -n csi-panfs
	@printf "$(GREEN)Successfully displayed values for PanFS CSI Driver$(RESET)\n\n"

.PHONY: deploy-driver-with-manifest
deploy-driver-with-manifest:
	@printf "$(BOLD)Deploying PanFS CSI Driver using manifest file...$(RESET)\n"
	@cat deploy/k8s/csi-driver/template-csi-panfs.yaml | \
	sed 's@<IMAGE_PULL_SECRET_NAME>@$(IMAGE_PULL_SECRET_NAME)@' | \
	sed 's@<DFC_RELEASE_VERSION>@$(DFC_VERSION)@g' | \
	sed 's@<PANFS_DFC_KMM_PRIVATE_REGISTRY>@$(DFC_REGISTRY)@g' | \
	sed 's@[^ ]*panfs-csi-driver:.*@$(CSI_IMAGE)@g' | \
	kubectl apply --server-side -f -
	@printf "$(GREEN)Successfully deployed PanFS CSI Driver using manifest file deploy/k8s/csi-driver/template-csi-panfs.yaml$(RESET)\n\n"

.PHONY: deploy-driver
deploy-driver: deploy-driver-info deploy-driver-ns-prereq ## Deploy PanFS CSI Driver (Includes DFC)
	@if [ "$(USE_HELM)" = "true" ] || [ "$(DFC_VERSION)" = "stub" ]; then \
		$(MAKE) deploy-driver-with-helm; \
	else \
		$(MAKE) deploy-driver-with-manifest; \
	fi
	@printf "$(BOLD)Waiting for PanFS CSI Driver to be enrolled...$(RESET)\n"
	@timeout 15m bash tests/helper/lib/wait.sh
	@printf "$(GREEN)PanFS CSI Driver is successfully enrolled!$(RESET)\n\n"

.PHONY: deploy-storageclass-info
deploy-storageclass-info: ## Display information about the PanFS CSI Storage Class to be deployed
	@printf "$(BOLD)Deployment Method:$(RESET)\n"
	@printf "  %-25s "%s"\n" "USE_HELM:" "$(USE_HELM)"
	@printf "\n$(BOLD)Storage Class settings defined through environment variables:$(RESET)\n"
	@printf "  %-25s "%s"\n" "STORAGE_CLASS_NAME:" "$(shell [ -n '$(STORAGE_CLASS_NAME)' ] && echo $(STORAGE_CLASS_NAME) || echo "$(RED)unknown$(RESET)")"
	@printf "  %-25s "%s"\n" "SET_STORAGECLASS_DEFAULT:" "$(shell [ -n '$(SET_STORAGECLASS_DEFAULT)' ] && echo $(SET_STORAGECLASS_DEFAULT) || echo "$(RED)unknown$(RESET)")"
	@printf "  %-25s "%s"\n" "Namespace:" "$(STORAGE_CLASS_NAMESPACE)"
	@printf "  %-25s "%s"\n" "STORAGESET:" "$(shell [ -n '$(STORAGESET)' ] && echo '$(STORAGESET)' || echo "(the first storageset of the tenant)")"
	@if [ -n "$(TENANT_NAMESPACE)" ]; then \
		printf "  %-25s %s\n" "Realm Secret:" "the Secret of the PanfsNetwork in '$(TENANT_NAMESPACE)'"; \
	else \
		printf "\n$(BOLD)PanFS Realm credentials defined through environment variables:$(RESET)\n"; \
		printf "  %-25s "%s"\n" "REALM_API:" "$(shell [ -n '$(REALM_API)' ] && echo $(REALM_API) || echo "$(RED)unknown$(RESET)")"; \
		printf "  %-25s "%s"\n" "REALM_TOKEN:" "$(shell [ -n '$(REALM_TOKEN)' ] && echo "*****" || echo "$(RED)unknown$(RESET)")"; \
		if [ -z "$(REALM_API)" ] || [ -z "$(REALM_TOKEN)" ]; then \
			printf '\nPlease set the above environment variables before deploying the storage class.\n'; \
			exit 1; \
		fi; \
	fi

	@if [ -z "$(STORAGE_CLASS_NAME)" ] || [ -z "$(SET_STORAGECLASS_DEFAULT)" ]; then \
		printf '\nPlease set the above environment variables before deploying the storage class.\n'; \
		exit 1; \
	fi

.PHONY: deploy-tenant-operator
deploy-tenant-operator: ## Deploy the PanFS Tenant Operator into the namespace of the driver
	@printf "$(BOLD)Deploying PanFS Tenant Operator ($(TENANT_OPERATOR_IMAGE))...$(RESET)\n"
	@if [ "$(USE_HELM)" = "true" ]; then \
		helm upgrade --install panfs-tenant-operator charts/panfs-tenant-operator \
			--namespace csi-panfs \
			--set image="$(TENANT_OPERATOR_IMAGE)" \
			$(if $(IMAGE_PULL_SECRET_NAME),--set imagePullSecrets[0]="$(IMAGE_PULL_SECRET_NAME)") \
			--wait; \
	else \
		sed 's@[^ ]*panfs-tenant-operator:.*@$(TENANT_OPERATOR_IMAGE)@g' deploy/k8s/tenant-operator/panfs-tenant-operator.yaml | \
		kubectl apply --server-side -f -; \
	fi
	@kubectl -n csi-panfs rollout status deployment/panfs-tenant-operator --timeout=5m
	@printf "$(GREEN)Successfully deployed PanFS Tenant Operator$(RESET)\n\n"

# A realm Secret with the keys api and token, in REALM_SECRET_NAMESPACE with the name REALM_SECRET_NAME.
# The values are read from the environment by the shell, so that the token and a certificate of several lines
# are never part of a command line that make expands.
.PHONY: deploy-realm-secret
deploy-realm-secret:
	@printf "$(BOLD)Creating namespace '$(REALM_SECRET_NAMESPACE)' and the realm Secret '$(REALM_SECRET_NAME)'...$(RESET)\n"
	@kubectl create namespace $(REALM_SECRET_NAMESPACE) --dry-run=client -o yaml | kubectl apply -f -
	@set -e; \
	set -- --from-literal=api="$${REALM_API}" --from-literal=token="$${REALM_TOKEN}"; \
	if [ -n "$${REALM_CA_CERT:-}" ]; then set -- "$$@" --from-literal=ca_cert="$${REALM_CA_CERT}"; fi; \
	if [ "$${REALM_INSECURE_SKIP_TLS_VERIFY:-}" = "true" ]; then set -- "$$@" --from-literal=insecure_skip_tls_verify=true; fi; \
	kubectl -n $(REALM_SECRET_NAMESPACE) create secret generic $(REALM_SECRET_NAME) "$$@" --dry-run=client -o yaml | \
	kubectl apply -f -

.PHONY: deploy-tenant-info
deploy-tenant-info: ## Display information about the tenant (PanfsNetwork) to be deployed
	@printf "$(BOLD)Tenant settings defined through environment variables:$(RESET)\n"
	@printf "  %-25s %s\n" "TENANT_NAMESPACE:" "$(if $(TENANT_NAMESPACE),\"$(TENANT_NAMESPACE)\",(not set: no tenant network))"
	@if [ -n "$(TENANT_NAMESPACE)" ]; then \
		printf "  %-25s %s\n" "TENANT_NODE_SELECTOR:" "$(if $(TENANT_NODE_SELECTOR),\"$(TENANT_NODE_SELECTOR)\",(not set: all nodes))"; \
		printf "  %-25s "%s"\n" "REALM_API:" "$(shell [ -n '$(REALM_API)' ] && echo $(REALM_API) || echo "$(RED)unknown$(RESET)")"; \
		printf "  %-25s "%s"\n" "REALM_TOKEN:" "$(shell [ -n '$(REALM_TOKEN)' ] && echo "*****" || echo "$(RED)unknown$(RESET)")"; \
		if [ -z "$(REALM_API)" ] || [ -z "$(REALM_TOKEN)" ]; then \
			printf '\nPlease set the above environment variables before deploying the tenant.\n'; \
			exit 1; \
		fi; \
		if [ -n "$(TENANT_NODE_SELECTOR)" ] && [ "$(TENANT_NODE_LABEL_KEY)=$(TENANT_NODE_LABEL_VALUE)" != "$(TENANT_NODE_SELECTOR)" ]; then \
			printf '\nTENANT_NODE_SELECTOR must have the form key=value.\n'; \
			exit 1; \
		fi; \
	fi
	@printf "\n"

.PHONY: deploy-tenant-with-helm
deploy-tenant-with-helm:
	@printf "$(BOLD)Deploying PanfsNetwork '$(TENANT_NAMESPACE)' with Helm since USE_HELM is set...$(RESET)\n"
	@helm upgrade --install $(TENANT_NAMESPACE) charts/panfs-tenant \
		--namespace $(TENANT_NAMESPACE) \
		--set existingSecret=$(TENANT_SECRET_NAME) \
		$(if $(TENANT_NODE_SELECTOR),--set-string 'nodeSelector.$(subst .,\.,$(TENANT_NODE_LABEL_KEY))=$(TENANT_NODE_LABEL_VALUE)') \
		--wait

.PHONY: deploy-tenant-with-manifest
deploy-tenant-with-manifest:
	@printf "$(BOLD)Deploying PanfsNetwork '$(TENANT_NAMESPACE)' using manifest file...$(RESET)\n"
	@sed -e 's|<NAME>|$(TENANT_NAMESPACE)|g' \
		-e 's|<TENANT_NAMESPACE>|$(TENANT_NAMESPACE)|g' \
		-e 's|<SECRET_NAME>|$(TENANT_SECRET_NAME)|g' \
		$(if $(TENANT_NODE_SELECTOR),-e 's|<LABEL_KEY>: <LABEL_VALUE>|$(TENANT_NODE_LABEL_KEY): "$(TENANT_NODE_LABEL_VALUE)"|',-e '/^  nodeSelector:$$/d' -e '/<LABEL_KEY>/d') \
		deploy/k8s/tenant-operator/template-panfsnetwork.yaml | \
	kubectl apply -f -

.PHONY: deploy-tenant
deploy-tenant: deploy-tenant-info ## Deploy the tenant of TENANT_NAMESPACE: a namespace, a realm Secret and a PanfsNetwork (needs the PanFS Tenant Operator)
	@if [ -z "$(TENANT_NAMESPACE)" ]; then \
		printf "$(YELLOW)TENANT_NAMESPACE is not set: no tenant to deploy$(RESET)\n\n"; \
	else \
		$(MAKE) deploy-realm-secret REALM_SECRET_NAMESPACE=$(TENANT_NAMESPACE) REALM_SECRET_NAME=$(TENANT_SECRET_NAME) && \
		kubectl label namespace $(TENANT_NAMESPACE) pod-security.kubernetes.io/enforce=privileged --overwrite && \
		if [ "$(USE_HELM)" = "true" ]; then \
			$(MAKE) deploy-tenant-with-helm; \
		else \
			$(MAKE) deploy-tenant-with-manifest; \
		fi && \
		printf "$(BOLD)Waiting for PanfsNetwork '$(TENANT_NAMESPACE)' to be Ready...$(RESET)\n" && \
		{ kubectl -n $(TENANT_NAMESPACE) wait panfsnetwork/$(TENANT_NAMESPACE) \
			--for=jsonpath='{.status.phase}'=Ready --timeout=5m || { \
			kubectl -n $(TENANT_NAMESPACE) describe panfsnetwork/$(TENANT_NAMESPACE); \
			exit 1; \
		}; } && \
		kubectl -n $(TENANT_NAMESPACE) get panfsnetwork $(TENANT_NAMESPACE) && \
		printf "$(GREEN)Successfully deployed PanfsNetwork '$(TENANT_NAMESPACE)'$(RESET)\n\n"; \
	fi

.PHONY: deploy-storageclass-with-helm
deploy-storageclass-with-helm:
	@printf "$(BOLD)Deploying PanfsStorageClass '$(STORAGE_CLASS_NAME)' with Helm since USE_HELM is set...$(RESET)\n"
	@helm upgrade --install $(STORAGE_CLASS_NAME) charts/panfs-storageclass \
		--namespace $(STORAGE_CLASS_NAMESPACE) \
		$(if $(TENANT_NAMESPACE),,--set realmSecretName=$(STORAGE_CLASS_NAME)) \
		--set default=$(SET_STORAGECLASS_DEFAULT) \
		$(if $(STORAGESET),--set-string 'parameters.panfs\.csi\.vdura\.com/storageset=$(STORAGESET)') \
		--wait

.PHONY: deploy-storageclass-with-manifest
deploy-storageclass-with-manifest:
	@printf "$(BOLD)Deploying PanfsStorageClass '$(STORAGE_CLASS_NAME)' using manifest file...$(RESET)\n"
	@sed -e 's|<STORAGE_CLASS_NAME>|$(STORAGE_CLASS_NAME)|g' \
		-e 's|<NAMESPACE>|$(STORAGE_CLASS_NAMESPACE)|g' \
		$(if $(TENANT_NAMESPACE),,-e 's|# realmSecretName: <SECRET_NAME>|realmSecretName: $(STORAGE_CLASS_NAME)|') \
		-e 's|default: false|default: $(SET_STORAGECLASS_DEFAULT)|' \
		$(if $(STORAGESET),-e 's|# \(panfs.csi.vdura.com/storageset: \)"<STORAGESET>"|\1"$(STORAGESET)"|') \
		deploy/k8s/storage-class/template-panfsstorageclass.yaml | \
	kubectl apply -f -

.PHONY: deploy-storageclass
deploy-storageclass: deploy-storageclass-info ## Deploy a PanFS StorageClass: a PanfsStorageClass in TENANT_NAMESPACE, or with a realm Secret of its own (needs the PanFS Tenant Operator)
	@if [ -z "$(TENANT_NAMESPACE)" ]; then \
		$(MAKE) deploy-realm-secret REALM_SECRET_NAMESPACE=$(STORAGE_CLASS_NAME) REALM_SECRET_NAME=$(STORAGE_CLASS_NAME); \
	fi
	@if [ "$(USE_HELM)" = "true" ]; then \
		$(MAKE) deploy-storageclass-with-helm; \
	else \
		$(MAKE) deploy-storageclass-with-manifest; \
	fi
	@printf "$(BOLD)Waiting for the PanFS Tenant Operator to create StorageClass '$(STORAGE_CLASS_NAME)'...$(RESET)\n"
	@kubectl -n $(STORAGE_CLASS_NAMESPACE) wait panfsstorageclass/$(STORAGE_CLASS_NAME) \
		--for=jsonpath='{.status.phase}'=Ready --timeout=2m || { \
		kubectl -n $(STORAGE_CLASS_NAMESPACE) describe panfsstorageclass/$(STORAGE_CLASS_NAME); \
		exit 1; \
	}

	@printf "$(BOLD)kubectl get storageclass $(STORAGE_CLASS_NAME)$(RESET)\n"
	@kubectl get storageclass $(STORAGE_CLASS_NAME) | \
		awk '/$(STORAGE_CLASS_NAME)/ {gsub(/$(STORAGE_CLASS_NAME)/, "$(YELLOW)$(STORAGE_CLASS_NAME)$(RESET)"); print; next} {print}'
	@printf "$(GREEN)Successfully verified the deployment of PanFS CSI Storage Class '$(STORAGE_CLASS_NAME)'$(RESET)\n\n"

## [Troubleshooting]

.PHONY: validate verify
validate: verify           ## Alias for verify
verify: deploy-driver-info ## Verify the installation of the PanFS CSI Driver and its components
	@CSI_IMAGE=$(CSI_IMAGE) DFC_VERSION=$(DFC_VERSION) bash tests/helper/lib/validate.sh

## [Uninstall]

# Every uninstall target removes a part with Helm when a Helm release of it exists, and with kubectl otherwise,
# whatever USE_HELM says. It touches only the release of its own part, and it succeeds when the part is absent.
PANFS_CRDS = panfsstorageclasses.panfs.vdura.com panfsnetworks.panfs.vdura.com
UNINSTALL_TIMEOUT ?= 10m

.PHONY: uninstall-check
uninstall-check: ## Check if it is safe to uninstall the PanFS CSI Storage Class
	@if kubectl get pv -o jsonpath='{range .items[?(@.metadata.annotations.pv\.kubernetes\.io/provisioned-by=="com.vdura.csi.panfs")]}{.metadata.name}{end}' | grep -q .; then \
		printf "$(RED)Error: There are Persistent Volumes provisioned with com.vdura.csi.panfs CSI driver.$(RESET)\n"; \
		printf "$(RED)       Please delete them before uninstalling the storage class and driver.$(RESET)\n\n"; \
		printf "The following Persistent Volumes are still present:\n"; \
		kubectl get pv -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.metadata.annotations.pv\.kubernetes\.io/provisioned-by}{"\t"}{.spec.storageClassName}{"\n"}{end}' | grep com.vdura.csi.panfs; \
		exit 1; \
	fi

.PHONY: uninstall-storageclass
uninstall-storageclass: ## Uninstall the PanFS CSI Storage Class (and its namespace and Secret when it has no tenant)
	@printf "$(BOLD)Uninstalling PanfsStorageClass '$(STORAGE_CLASS_NAME)' from namespace '$(STORAGE_CLASS_NAMESPACE)'...$(RESET)\n"
	@if helm status $(STORAGE_CLASS_NAME) --namespace $(STORAGE_CLASS_NAMESPACE) >/dev/null 2>&1; then \
		helm uninstall $(STORAGE_CLASS_NAME) --namespace $(STORAGE_CLASS_NAMESPACE) \
			--wait --cascade foreground --timeout $(UNINSTALL_TIMEOUT); \
	elif kubectl get crd panfsstorageclasses.panfs.vdura.com >/dev/null 2>&1; then \
		kubectl -n $(STORAGE_CLASS_NAMESPACE) delete panfsstorageclass $(STORAGE_CLASS_NAME) \
			--ignore-not-found --timeout=$(UNINSTALL_TIMEOUT); \
	fi
	@if [ -z "$(TENANT_NAMESPACE)" ]; then \
		kubectl delete namespace $(STORAGE_CLASS_NAME) --ignore-not-found --timeout=$(UNINSTALL_TIMEOUT); \
	fi
	@printf "$(GREEN)Successfully uninstalled PanFS CSI Storage Class '$(STORAGE_CLASS_NAME)'$(RESET)\n\n"

.PHONY: uninstall-tenant
uninstall-tenant: ## Uninstall the tenant of TENANT_NAMESPACE: its PanfsNetwork, then its namespace; remove its StorageClasses first
	@if [ -z "$(TENANT_NAMESPACE)" ]; then \
		printf "$(YELLOW)TENANT_NAMESPACE is not set: no tenant to uninstall$(RESET)\n\n"; \
		exit 0; \
	fi; \
	printf "$(BOLD)Uninstalling PanfsNetwork '$(TENANT_NAMESPACE)'...$(RESET)\n"; \
	if helm status $(TENANT_NAMESPACE) --namespace $(TENANT_NAMESPACE) >/dev/null 2>&1; then \
		helm uninstall $(TENANT_NAMESPACE) --namespace $(TENANT_NAMESPACE) \
			--wait --cascade foreground --timeout $(UNINSTALL_TIMEOUT) || exit 1; \
	elif kubectl get crd panfsnetworks.panfs.vdura.com >/dev/null 2>&1; then \
		kubectl -n $(TENANT_NAMESPACE) delete panfsnetwork $(TENANT_NAMESPACE) \
			--ignore-not-found --timeout=$(UNINSTALL_TIMEOUT) || exit 1; \
	fi; \
	kubectl delete namespace $(TENANT_NAMESPACE) --ignore-not-found --timeout=$(UNINSTALL_TIMEOUT) || exit 1; \
	printf "$(GREEN)Successfully uninstalled PanfsNetwork '$(TENANT_NAMESPACE)'$(RESET)\n\n"

# The operator removes the finalizers of the PanfsStorageClasses and the PanfsNetworks. So every one of them that
# is left is deleted first, while the operator runs; deleting the resource definitions afterwards does not hang.
.PHONY: uninstall-tenant-operator
uninstall-tenant-operator: ## Uninstall the PanFS Tenant Operator and its CRDs; deletes every PanfsStorageClass and PanfsNetwork left first
	@printf "$(BOLD)Uninstalling PanFS Tenant Operator...$(RESET)\n"
	@for crd in $(PANFS_CRDS); do \
		kubectl get crd $$crd >/dev/null 2>&1 || continue; \
		kind=$${crd%%.*}; \
		kubectl get $$kind --all-namespaces --no-headers 2>/dev/null | grep -q . || continue; \
		if ! kubectl -n csi-panfs get deployment panfs-tenant-operator >/dev/null 2>&1; then \
			printf "$(RED)Error: $$kind resources are left, and the PanFS Tenant Operator that removes their finalizers is not running.$(RESET)\n"; \
			printf "Deploy the operator again (make deploy-tenant-operator), then run this target again.\n"; \
			exit 1; \
		fi; \
		printf "Deleting every $$kind that is left:\n"; \
		kubectl delete $$kind --all --all-namespaces --timeout=$(UNINSTALL_TIMEOUT) || exit 1; \
	done
	@if helm status panfs-tenant-operator --namespace csi-panfs >/dev/null 2>&1; then \
		helm uninstall panfs-tenant-operator --namespace csi-panfs --wait --timeout $(UNINSTALL_TIMEOUT); \
	else \
		kubectl delete -f deploy/k8s/tenant-operator/panfs-tenant-operator.yaml --ignore-not-found --timeout=$(UNINSTALL_TIMEOUT); \
	fi
	@kubectl delete crd $(PANFS_CRDS) --ignore-not-found --timeout=$(UNINSTALL_TIMEOUT)
	@printf "$(GREEN)Successfully uninstalled PanFS Tenant Operator$(RESET)\n\n"

.PHONY: uninstall-driver
uninstall-driver: ## Uninstall the PanFS CSI Driver
	@printf "$(BOLD)Uninstalling PanFS CSI Driver...$(RESET)\n"
	@if helm status csi-panfs --namespace csi-panfs >/dev/null 2>&1; then \
		helm uninstall csi-panfs --namespace csi-panfs --wait --timeout $(UNINSTALL_TIMEOUT); \
	else \
		kubectl delete -f deploy/k8s/csi-driver/template-csi-panfs.yaml --ignore-not-found --timeout=$(UNINSTALL_TIMEOUT); \
	fi
	@kubectl label node -l node-role.kubernetes.io/worker= node.kubernetes.io/csi-driver.panfs.ready-
	@printf "$(GREEN)Successfully uninstalled PanFS CSI Driver$(RESET)\n\n"

.PHONY: uninstall
uninstall: uninstall-check ## Uninstall in the reverse order of deploy-csi: storage class, tenant (with TENANT_NAMESPACE), Tenant Operator, driver
	@$(MAKE) uninstall-storageclass
	@$(MAKE) uninstall-tenant
	@$(MAKE) uninstall-tenant-operator
	@$(MAKE) uninstall-driver

.PHONY: uninstall-kmm
uninstall-kmm: ## Uninstall the Kernel Module Management Engine
	@kubectl delete -k https://github.com/kubernetes-sigs/kernel-module-management/config/default
	@printf "$(GREEN)Successfully uninstalled Kernel Module Management Engine$(RESET)\n\n"

.PHONY: uninstall-cert-manager
uninstall-cert-manager: ## Uninstall the Certificate Manager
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
