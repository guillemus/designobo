#!/usr/bin/env bash
set -euo pipefail

site=${SITE:-https://native.designobo.com}
name="Designobo"
benefit_name="Designobo license key"
link_label="Designobo website"
price=8900
description="A license to use Designobo for work: your job, client projects or your company's product. For one person, on up to 3 Macs."
properties='{"prefix":"DESIGNOBO","expires":null,"activations":{"limit":3,"enable_customer_admin":true},"limit_usage":null}'

org=$(polar auth whoami --json)
org_id=$(jq -r .organization.id <<<"$org")
slug=$(jq -r .organization.slug <<<"$org")
env=$(jq -r .organization.environment <<<"$org")
echo "Setting up Designobo in $slug ($env)" >&2
if [[ $env == sandbox ]]; then
  api=https://sandbox-api.polar.sh
  portal=https://sandbox.polar.sh/$slug/portal
else
  api=https://api.polar.sh
  portal=https://polar.sh/$slug/portal
fi

benefit_id=$(polar benefits list --json --limit 100 | jq -r --arg d "$benefit_name" '[.items[] | select(.type=="license_keys" and .description==$d)][0].id // empty')
if [[ -z $benefit_id ]]; then
  benefit_id=$(polar benefits create --json --type license_keys --description "$benefit_name" --properties "$properties" | jq -r .id)
  echo "Created benefit $benefit_id" >&2
else
  polar benefits update "$benefit_id" --json --confirm -d "{\"type\":\"license_keys\",\"properties\":$properties}" >/dev/null
fi

product=$(polar products list --json --limit 100 | jq --arg n "$name" '[.items[] | select(.name==$n and .is_archived==false)][0] // empty')
if [[ -z $product ]]; then
  product_id=$(polar products create --json --name "$name" --description "$description" --recurring-interval year \
    --prices "[{\"amount_type\":\"fixed\",\"price_currency\":\"usd\",\"price_amount\":$price}]" | jq -r .id)
  echo "Created product $product_id" >&2
else
  product_id=$(jq -r .id <<<"$product")
  current=$(jq -r '[.prices[] | select(.is_archived==false)][0].price_amount' <<<"$product")
  [[ $current == "$price" ]] || echo "Warning: $name costs $current cents, not $price" >&2
  polar products update "$product_id" --json --confirm --description "$description" >/dev/null
fi
polar products update_benefits "$product_id" --json --confirm --benefits "$benefit_id" >/dev/null

success="$site/thanks?checkout_id={CHECKOUT_ID}"
link=$(polar checkout_links list --json --limit 100 | jq --arg l "$link_label" '[.items[] | select(.label==$l)][0] // empty')
if [[ -z $link ]]; then
  link=$(polar checkout_links create --json --payment-processor stripe -d "{\"products\":[\"$product_id\"],\"label\":\"$link_label\",\"success_url\":\"$success\",\"return_url\":\"$site/#pricing\",\"allow_discount_codes\":true}")
  echo "Created checkout link" >&2
else
  link=$(polar checkout_links update "$(jq -r .id <<<"$link")" --json -d "{\"products\":[\"$product_id\"],\"success_url\":\"$success\",\"return_url\":\"$site/#pricing\"}")
fi
secret=$(jq -r .client_secret <<<"$link")

cat <<EOF
POLAR_API=$api
POLAR_ORG_ID=$org_id
POLAR_BENEFIT_ID=$benefit_id
POLAR_PRODUCT_ID=$product_id
CHECKOUT_URL=$api/v1/checkout-links/$secret/redirect
PORTAL_URL=$portal
EOF
