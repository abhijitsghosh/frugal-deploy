#!/usr/bin/env bash
#
# Frugal in-place upgrade — replaces the app only.
#
#   curl -sL https://frugal.run/upgrade.sh | bash
#   curl -sL https://frugal.run/upgrade.sh | bash -s -- --image-tag 0.6.11
#
# Works for both kinds of install: the Cloud Shell one (Container App) gets the new
# image, and the Azure Marketplace one (App Service) gets the new JAR. The database
# and Key Vault are untouched, and the app runs its Flyway migrations on boot — so code
# AND schema upgrade with zero data loss. It deliberately does NOT re-run the
# install stack, which would mint a new resource suffix and stand up a fresh,
# empty database. Designed for Azure Cloud Shell (Bash), same as install.sh.
#
set -euo pipefail

RG="rg-frugal"
APP="frugal-app"
APP_SET=""; RG_SET=""; JAR=""; OLD=""
JAR_BASE="https://github.com/abhijitsghosh/frugal-deploy/releases/download"
IMAGE_REPO="ghcr.io/abhijitsghosh/frugal"
VERSION_URL="https://raw.githubusercontent.com/abhijitsghosh/frugal-deploy/main/version.json"
TAG=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    -t|--image-tag)      TAG="${2:-}"; shift 2;;
    -g|--resource-group) RG="${2:-}"; RG_SET=1; shift 2;;
    -n|--app)            APP="${2:-}"; APP_SET=1; shift 2;;
    -h|--help) echo "Usage: upgrade.sh [--image-tag <ver>] [--resource-group rg-frugal] [--app frugal-app]"; exit 0;;
    *) echo "Unknown option: $1"; exit 1;;
  esac
done

# Random per start, so it changes once the new copy is the one answering.
start_id() { curl -s -m 10 "https://$FQDN/api/auth/config" 2>/dev/null | jq -r '.startId // empty' 2>/dev/null || true; }

az account show >/dev/null 2>&1 || { echo "ERROR: not signed in. Run 'az login' first (automatic in Cloud Shell)."; exit 1; }

# Target version: explicit --image-tag, else the latest published.
if [[ -z "$TAG" ]]; then
  TAG="$(curl -sL "$VERSION_URL" | (jq -r '.latest' 2>/dev/null || sed -n 's/.*"latest":"\([^"]*\)".*/\1/p'))"
fi
[[ -z "$TAG" || "$TAG" == "null" ]] && { echo "ERROR: couldn't determine the latest version."; exit 1; }

CURRENT="$(az containerapp show -g "$RG" -n "$APP" --query "properties.template.containers[0].image" -o tsv 2>/dev/null || true)"
if [[ -z "$CURRENT" ]]; then
  # No Container App, so look for a Marketplace install (App Service, tagged product=frugal).
  FOUND="$(az webapp list --query "[?tags.product=='frugal'].[name,resourceGroup]" -o tsv 2>/dev/null || true)"
  [[ -n "$APP_SET" ]] && FOUND="$(awk -F'\t' -v a="$APP" '$1==a' <<<"$FOUND")"
  [[ -n "$RG_SET" ]] && FOUND="$(awk -F'\t' -v g="$RG" 'tolower($2)==tolower(g)' <<<"$FOUND")"
  [[ -z "$FOUND" ]] && { echo "ERROR: Frugal not found in this subscription. Switch with 'az account set --subscription <id>' if it's in another one."; exit 1; }
  if [[ "$(wc -l <<<"$FOUND")" -gt 1 ]]; then
    echo "More than one Frugal here. Run this again with --app <name>:"; awk -F'\t' '{print "  " $1 "  (" $2 ")"}' <<<"$FOUND"; exit 1
  fi
  IFS=$'\t' read -r APP RG <<<"$FOUND"
  JAR="$(mktemp -d)/frugal.jar"
  echo "▶ Downloading Frugal $TAG…"
  curl -fsSL -o "$JAR" "$JAR_BASE/v$TAG/frugal.jar" || { echo "ERROR: couldn't download Frugal $TAG. Nothing was changed."; exit 1; }
  echo "▶ Upgrading $APP to $TAG  (your database and settings are preserved)…"
  FQDN="$(az webapp show -g "$RG" -n "$APP" --query defaultHostName -o tsv)"
  OLD="$(start_id)"
  # Upload first, while the old version keeps running from its local copy, then restart.
  # Without --track-status false, az waits for a restart that only comes after it returns.
  az webapp deploy -g "$RG" -n "$APP" --src-path "$JAR" --type jar --restart false --track-status false --only-show-errors -o none
  az webapp stop -g "$RG" -n "$APP" -o none
  az webapp start -g "$RG" -n "$APP" -o none
else

  echo "▶ Current:  $CURRENT"
  echo "▶ Upgrading to: $IMAGE_REPO:$TAG  (image-only — your database is preserved)…"
  az containerapp update -g "$RG" -n "$APP" --image "$IMAGE_REPO:$TAG" -o none
  FQDN="$(az containerapp show -g "$RG" -n "$APP" --query "properties.configuration.ingress.fqdn" -o tsv)"
fi

echo "▶ Waiting for the new version to become healthy (up to 10 minutes)…"
END=$((SECONDS + ${UPGRADE_WAIT:-600}))
while [[ $SECONDS -lt $END ]]; do
  code="$(curl -s -m 10 -o /dev/null -w '%{http_code}' "https://${FQDN}/actuator/health" 2>/dev/null || true)"
  if [[ "$code" == "200" ]]; then
    # App Service keeps the old copy answering for a while after the restart.
    NEW=""; [[ -n "$JAR" ]] && NEW="$(start_id)"
    if [[ -z "$JAR" ]] || [[ -n "$NEW" && "$NEW" != "$OLD" ]]; then
      echo "✅ Upgraded to $TAG — healthy."; echo "   Open: https://${FQDN}"; exit 0
    fi
  fi
  sleep 5
done
echo "⚠ $TAG is installed, but it hasn't come up yet. Check: https://${FQDN}"
exit 1
