CHART := charts/scyther
CLUSTER ?= scyther
NAMESPACE ?= scyther
KIND ?= kind
KEDA_VERSION ?= 2.21.1
SERVICES ?= worker notification

.PHONY: sync check deps lint template kind-up kind-images kind-install kind-down

sync:
	python3 scripts/sync.py

check:
	python3 scripts/sync.py --check

deps:
	helm repo add prometheus-community https://prometheus-community.github.io/helm-charts --force-update >/dev/null
	helm repo add grafana https://grafana.github.io/helm-charts --force-update >/dev/null
	helm dependency build $(CHART)

lint: check deps
	helm lint $(CHART)
	helm lint $(CHART) -f $(CHART)/values-kind.yaml

template:
	helm template scyther $(CHART) --api-versions keda.sh/v1alpha1

# Cluster local com KEDA, S3 (RustFS) e o chart. Os serviços são construídos dos repositórios
# irmãos (../scyther-worker, ../scyther-notification, ...).
kind-up:
	$(KIND) get clusters | grep -qx $(CLUSTER) || $(KIND) create cluster --name $(CLUSTER)
	helm repo add kedacore https://kedacore.github.io/charts >/dev/null
	helm upgrade --install keda kedacore/keda --version $(KEDA_VERSION) -n keda --create-namespace --wait
	$(MAKE) kind-images kind-install

kind-images:
	for s in $(SERVICES); do \
		docker build -t scyther-$$s:local ../scyther-$$s && \
		$(KIND) load docker-image scyther-$$s:local --name $(CLUSTER); \
	done

kind-install:
	kubectl create namespace $(NAMESPACE) --dry-run=client -o yaml | kubectl apply -f -
	kubectl -n $(NAMESPACE) create configmap rustfs-init --from-file=local/s3 --dry-run=client -o yaml | kubectl apply -f -
	kubectl -n $(NAMESPACE) apply -f local/kind/rustfs.yaml
	$(MAKE) deps
	helm upgrade --install scyther $(CHART) -n $(NAMESPACE) -f $(CHART)/values-kind.yaml --wait --timeout 10m

kind-down:
	$(KIND) delete cluster --name $(CLUSTER)
