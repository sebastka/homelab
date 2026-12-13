# Bootstrap

Only what Argo CD needs to start is installed by hand; Argo CD then deploys everything else, these components included, from `infrastructure/*/*/overlays/talmox` and `applications/*/*/overlays/talmox`. Run the commands from this directory. `--load-restrictor LoadRestrictionsNone` lets an overlay read its base's values files, as Argo CD does.

1. The Talos cluster: `./bootstrap.sh talmox full` in `../talos` (see its README). It also writes the kubeconfig and the Sealed Secrets keypair (`seal.crt`, `seal.key`) to `$XDG_CONFIG_HOME/kube/talmox/`. The nodes stay NotReady until Cilium runs: Talos installs no CNI and no kube-proxy (`talos/clusters/talmox/all/10-cilium.yaml`).
2. The Gateway API CRDs, before Cilium (its `gatewayAPI` support only starts if they exist). The ones Envoy Gateway's chart bundles, which Argo CD manages afterwards:
   - `kustomize build --enable-helm --load-restrictor LoadRestrictionsNone infrastructure/network/envoy-gateway/overlays/talmox | yq 'select(.kind == "CustomResourceDefinition" and .spec.group == "gateway.networking.k8s.io")' | kubectl apply --server-side -f -`
3. Cilium, applied twice: Cilium registers its own CRDs once running, so the first pass rejects the Cilium policies and pools. Missing kinds from components that aren't installed yet (ServiceMonitor, Certificate, VMRule, GrafanaDashboard) are expected: Argo CD applies them later.
   - `kustomize build --enable-helm --load-restrictor LoadRestrictionsNone infrastructure/network/cilium/overlays/talmox | kubectl apply --server-side -f -`
   - `kubectl -n kube-system rollout status daemonset/cilium`, then the same `kustomize build ... | kubectl apply` again
4. Sealed Secrets, with the cluster's keypair, so the SealedSecrets in this repo decrypt (Argo CD's repository credentials among them). The key goes in before the controller starts, or it generates a new one:
   - `kubectl apply --server-side -f infrastructure/controllers/sealed-secrets/base/Namespace.yaml`
   - `kubectl -n sealed-secrets create secret tls sealed-secrets-key --cert="$XDG_CONFIG_HOME/kube/talmox/seal.crt" --key="$XDG_CONFIG_HOME/kube/talmox/seal.key"`
   - `kubectl -n sealed-secrets label secret sealed-secrets-key sealedsecrets.bitnami.com/sealed-secrets-key=active`
   - `kustomize build --enable-helm --load-restrictor LoadRestrictionsNone infrastructure/controllers/sealed-secrets/overlays/talmox | kubectl apply --server-side -f -`
   - `kubectl -n sealed-secrets rollout status deployment/sealed-secrets-controller`
5. Argo CD (its GrafanaDashboard is rejected until grafana-operator runs: expected):
   - `kustomize build --enable-helm --load-restrictor LoadRestrictionsNone infrastructure/controllers/argocd/overlays/talmox | kubectl apply --server-side -f -`
   - `kubectl -n argocd get secret repo-creds` must exist (unsealed), or Argo CD can't read this repository
6. The app of apps: `kubectl apply --server-side -k sets`. Argo CD deploys `infrastructure` and `applications`, whose ApplicationSets create one Application per overlay. Applications whose CRDs don't exist yet retry until another one installs them (cert-manager, the Prometheus operator CRDs, grafana-operator, ...).
   - Nothing to approve for cert-manager: no approver-policy is installed, so it approves its own CertificateRequests.

# Cheat sheet

Kube overview:
- `watch -n 5 kubectl get nodes -o wide`
- `watch -n 5 kubectl get deployments -o wide -A`
- `watch -n 5 kubectl get daemonsets.apps -o wide -A`
- `watch -n 5 kubectl get pods -o wide -A`
- `watch -n 5 kubectl get svc -o wide -A`

View resource usage:
  - Per pod:
    + `watch -n 5 kubectl top pods --sort-by=memory -A`
    + `watch -n 5 kubectl top pods --sort-by=cpu -A`
  - Per container:
    + `watch -n 5 kubectl top pod --sort-by=memory --containers -A`
    + `watch -n 5 kubectl top pod --sort-by=cpu --containers -A`
  - Per node:
    + `watch -n 5 kubectl top node --sort-by=memory`
    + `watch -n 5 kubectl top node --sort-by=cpu`

Force delete namespace:
- `kubectl delete all --all -n {namespace}`
- `kubectl delete namespace {namespace}`

Clean up failede and completed pods:
- `kubectl delete -A pods --field-selector status.phase=Failed`
- `kubectl delete -A pods --field-selector=status.phase=Succeeded`

Run debug container on node ([siderolabs.com](https://www.siderolabs.com/blog/how-to-ssh-into-talos-linux/)):
- `kubectl debug -n kube-system -it --image alpine:edge node/w01`
- `apk add --no-cache --repository http://dl-cdn.alpinelinux.org/alpine/edge/testing igt-gpu-tools pciutils`

Open container shell:
- `kubectl -n MY_NAMESPACE exec -it pods/MY_POO_ID -c MY_CONTAINER -- /bin/bash`

Copy files to a container:
- `kubectl -n MY_NAMESPACE cp ./ MY_DEPLOYMENT:MY_PATH -c MY_CONTAINER`
