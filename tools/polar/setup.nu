#!/usr/bin/env nu

const name = "Designobo"
const benefit_name = "Designobo license key"
const link_label = "Designobo website"
const price = 8900
const description = "A license to use Designobo for work: your job, client projects or your company's product. For one person, on up to 3 Macs."
const properties = {prefix: DESIGNOBO, expires: null, activations: {limit: 3, enable_customer_admin: true}, limit_usage: null}

def --wrapped polar [...args: string] { ^polar ...$args --json | from json }

def main [] {
    let site = $env.SITE? | default https://native.designobo.com
    let org = polar auth whoami | get organization
    print -e $"Setting up Designobo in ($org.slug) \(($org.environment))"

    let api = if $org.environment == sandbox {
        "https://sandbox-api.polar.sh"
    } else {
        "https://api.polar.sh"
    }
    let portal = if $org.environment == sandbox {
        $"https://sandbox.polar.sh/($org.slug)/portal"
    } else {
        $"https://polar.sh/($org.slug)/portal"
    }

    let benefit = polar benefits list --limit 100
        | get items
        | where type == license_keys and description == $benefit_name
        | get -o 0
    let benefit_id = if $benefit == null {
        let body = $properties | to json -r
        let id = polar benefits create --type license_keys --description $benefit_name --properties $body | get id
        print -e $"Created benefit ($id)"
        $id
    } else {
        let body = {type: license_keys, properties: $properties} | to json -r
        polar benefits update $benefit.id --confirm -d $body | ignore
        $benefit.id
    }

    let product = polar products list --limit 100
        | get items
        | where name == $name and is_archived == false
        | get -o 0
    let product_id = if $product == null {
        let prices = [{amount_type: fixed, price_currency: usd, price_amount: $price}] | to json -r
        let id = polar products create --name $name --description $description --recurring-interval year --prices $prices | get id
        print -e $"Created product ($id)"
        $id
    } else {
        let current = $product.prices | where is_archived == false | get 0.price_amount
        if $current != $price {
            print -e $"Warning: ($name) costs ($current) cents, not ($price)"
        }
        polar products update $product.id --confirm --description $description | ignore
        $product.id
    }
    polar products update_benefits $product_id --confirm --benefits $benefit_id | ignore

    let success = $"($site)/thanks?checkout_id={CHECKOUT_ID}"
    let return_to = $"($site)/#pricing"
    let existing = polar checkout_links list --limit 100
        | get items
        | where label == $link_label
        | get -o 0
    let link = if $existing == null {
        let body = {
            products: [$product_id]
            label: $link_label
            success_url: $success
            return_url: $return_to
            allow_discount_codes: true
        }
        let created = polar checkout_links create --payment-processor stripe -d ($body | to json -r)
        print -e "Created checkout link"
        $created
    } else {
        let body = {products: [$product_id], success_url: $success, return_url: $return_to}
        polar checkout_links update $existing.id -d ($body | to json -r)
    }

    print $"POLAR_API=($api)
POLAR_ORG_ID=($org.id)
POLAR_BENEFIT_ID=($benefit_id)
POLAR_PRODUCT_ID=($product_id)
CHECKOUT_URL=($api)/v1/checkout-links/($link.client_secret)/redirect
PORTAL_URL=($portal)"
}
