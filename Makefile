SHELL := /bin/bash
.DEFAULT_GOAL := help

IMAGE ?= ghcr.io/codewithmmui/gitops-platform-demo
TAG ?= local
VENV ?= .venv
PY ?= python3
KUBECTL ?= kubectl

.PHONY: help install test lint build run tf-validate k8s-validate local-up local-down

help: ## Show available targets
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | sort | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-15s\033[0m %s\n", $$1, $$2}'

install: ## Create a venv and install app + dev dependencies
	$(PY) -m venv $(VENV)
	$(VENV)/bin/pip install --upgrade pip
	$(VENV)/bin/pip install -r app/requirements-dev.txt

test: ## Run pytest with coverage
	cd app && ../$(VENV)/bin/pytest

lint: ## Run ruff and shellcheck
	cd app && ../$(VENV)/bin/ruff check . && ../$(VENV)/bin/ruff format --check .
	shellcheck scripts/*.sh

build: ## Build the container image locally
	docker build \
		--build-arg APP_VERSION=$(TAG) \
		--build-arg GIT_SHA=$$(git rev-parse --short HEAD) \
		-t $(IMAGE):$(TAG) app

run: build ## Run the container on http://localhost:8080
	docker run --rm -p 8080:8080 $(IMAGE):$(TAG)

tf-validate: ## terraform fmt, init -backend=false and validate
	cd terraform && terraform fmt -check -recursive -diff
	cd terraform && terraform init -backend=false -input=false
	cd terraform && terraform validate -no-color
	cd terraform && tflint --init && tflint --recursive --format compact

k8s-validate: ## Render both overlays and validate the manifests
	$(KUBECTL) kustomize k8s/overlays/dev > /dev/null
	$(KUBECTL) kustomize k8s/overlays/prod > /dev/null
	@echo "Both overlays render successfully."

local-up: ## Create the kind demo (ArgoCD + observability)
	./scripts/local-up.sh

local-down: ## Delete the kind demo
	./scripts/local-down.sh
