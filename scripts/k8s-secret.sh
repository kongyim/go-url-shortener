#!/bin/sh
# Local kind bootstrap. Custom database settings require a manually created Secret.
set -eu
set +x
: "${KUBE_CONTEXT:?}" "${NAMESPACE:?}" "${RELEASE:?}"
kubectl --context "$KUBE_CONTEXT" create namespace "$NAMESPACE" --dry-run=client -o yaml |
    kubectl --context "$KUBE_CONTEXT" apply -f -
if kubectl --context "$KUBE_CONTEXT" -n "$NAMESPACE" get secret url-shortener-db -o name --ignore-not-found | grep -q .; then
    echo "Reusing url-shortener-db; credentials unchanged."
else
    # Verify API access before generating credentials.
    kubectl --context "$KUBE_CONTEXT" -n "$NAMESPACE" get secrets >/dev/null
    db_password=$(openssl rand -hex 24)
    service_prefix=$(printf %.40s "$RELEASE" | sed 's/-$//')
    printf 'POSTGRES_PASSWORD=%s\nDATABASE_URL=postgres://app:%s@%s-postgres:5432/urlshortener?sslmode=disable\n' \
        "$db_password" "$db_password" "$service_prefix" |
        kubectl --context "$KUBE_CONTEXT" -n "$NAMESPACE" create secret generic url-shortener-db --from-env-file=/dev/stdin
    unset db_password
fi
