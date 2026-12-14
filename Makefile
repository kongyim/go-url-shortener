.PHONY: run test migrate-up migrate-down terraform-init terraform-apply terraform-plan terraform-destroy

terraform-init:
	terraform -chdir=infrastructure/local init

terraform-apply:
	mkdir -p .local/postgres
	terraform -chdir=infrastructure/local apply

terraform-plan:
	terraform -chdir=infrastructure/local plan

terraform-destroy:
	terraform -chdir=infrastructure/local destroy

run:
	go run ./cmd/api

test:
	go test ./... -v

dbcheck:
	go run ./cmd/dbcheck

migrate-up:
	docker exec -i go-url-shortener-postgres \
		psql -v ON_ERROR_STOP=1 -U app -d urlshortener \
		< migrations/001_create_urls.up.sql

migrate-down:
	docker exec -i go-url-shortener-postgres \
		psql -v ON_ERROR_STOP=1 -U app -d urlshortener \
		< migrations/001_create_urls.down.sql

# Helm / kind (independent of the Docker + Terraform workflow).
HELM ?= helm
KIND_CLUSTER ?= url-shortener
KUBE_CONTEXT ?= kind-$(KIND_CLUSTER)
NAMESPACE ?= url-shortener-helm
RELEASE ?= shortener
CHART := infrastructure/helm/url-shortener
VALUES ?= $(CHART)/values.yaml
IMAGE ?= go-url-shortener:k8s-v1
TIMEOUT ?= 5m
LOCAL_PORT ?= 18080
REVISION ?= 0
KUBECTL := kubectl --context $(KUBE_CONTEXT) -n $(NAMESPACE)
IMAGE_OVERRIDE := $(if $(filter command line environment,$(origin IMAGE)),--set-string api.image=$(IMAGE),)
HELM_SCOPE := --kube-context $(KUBE_CONTEXT) -n $(NAMESPACE)

.PHONY: help dbcheck kind-create k8s-image k8s-secret k8s-up k8s-status k8s-port-forward helm-prepare helm-lint helm-template helm-deploy helm-history helm-rollback helm-uninstall

help:
	@echo "Local Go:       make run | test | dbcheck"
	@echo "Docker data:    make terraform-init terraform-apply migrate-up"
	@echo "Kubernetes:     make k8s-up (create kind, build/load image, secret, deploy)"
	@echo "Preview:        make helm-lint | helm-template"
	@echo "Inspect:        make k8s-status | k8s-port-forward"
	@echo "Update image:   make k8s-image helm-deploy IMAGE=go-url-shortener:k8s-v2"
	@echo "Update config:  make helm-deploy VALUES=path/to/values.yaml"
	@echo "Release:        make helm-history | helm-rollback REVISION=1"
	@echo "Remove release: make helm-uninstall (retains database PVC and Secret)"

kind-create:
	@if ! kind get clusters | grep -Fxq "$(KIND_CLUSTER)"; then \
		kind create cluster --name "$(KIND_CLUSTER)" --config infrastructure/k8s/kind-config.yaml; \
	fi
	kubectl --context "$(KUBE_CONTEXT)" wait --for=condition=Ready nodes --all --timeout=180s

k8s-image:
	docker build -t "$(IMAGE)" .
	kind load docker-image "$(IMAGE)" --name "$(KIND_CLUSTER)"

# Generates a Secret only on first setup; never rotates an existing DB password.
# This helper uses the chart's default database/user/Secret and release-name prefix.
k8s-secret:
	@KUBE_CONTEXT="$(KUBE_CONTEXT)" NAMESPACE="$(NAMESPACE)" RELEASE="$(RELEASE)" sh scripts/k8s-secret.sh

helm-prepare:
	cp migrations/001_create_urls.up.sql $(CHART)/files/001_create_urls.up.sql

helm-lint: helm-prepare
	$(HELM) lint $(CHART) -f "$(VALUES)" $(IMAGE_OVERRIDE) --strict

helm-template: helm-prepare
	$(HELM) template "$(RELEASE)" $(CHART) -n "$(NAMESPACE)" -f "$(VALUES)" $(IMAGE_OVERRIDE)

helm-deploy: helm-prepare
	$(HELM) upgrade --install "$(RELEASE)" $(CHART) $(HELM_SCOPE) \
		--create-namespace -f "$(VALUES)" $(IMAGE_OVERRIDE) --wait --wait-for-jobs --timeout "$(TIMEOUT)"

# Recursive calls deliberately sequence setup, even when make is invoked with -j.
k8s-up:
	$(MAKE) kind-create
	$(MAKE) k8s-image
	$(MAKE) k8s-secret
	$(MAKE) helm-deploy

k8s-status:
	$(HELM) status "$(RELEASE)" $(HELM_SCOPE)
	$(KUBECTL) get pods,services,pvc,jobs

k8s-port-forward:
	$(KUBECTL) port-forward service/$(RELEASE)-api $(LOCAL_PORT):8080

helm-history:
	$(HELM) history "$(RELEASE)" $(HELM_SCOPE)

helm-rollback:
	$(HELM) rollback "$(RELEASE)" "$(REVISION)" $(HELM_SCOPE) --wait --wait-for-jobs --timeout "$(TIMEOUT)"

helm-uninstall:
	$(HELM) uninstall "$(RELEASE)" $(HELM_SCOPE) --wait --timeout "$(TIMEOUT)"
