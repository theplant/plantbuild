#!/usr/bin/env bash

# Write the IPv4 ranges that CloudFront uses to connect to origins to
# jsonnetlib/cloudfront-origin-facing.json. The data comes from the AWS
# ip-ranges.json, service CLOUDFRONT_ORIGIN_FACING. The full CLOUDFRONT
# service also has the ranges that viewers connect to, and an origin
# must not trust those.
#
# The output is sorted, so a diff shows only a real change of the ranges.
# The scheduled workflow cloudfront-ips.yaml runs this script and fails
# when the file in the repository is not current.

set -o errexit
set -o nounset
set -o pipefail

out="$(dirname "$0")/../jsonnetlib/cloudfront-origin-facing.json"

tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT

curl -fsSL https://ip-ranges.amazonaws.com/ip-ranges.json |
  jq '[.prefixes[] | select(.service == "CLOUDFRONT_ORIGIN_FACING") | .ip_prefix] | unique' >"$tmp"

if [ "$(jq length "$tmp")" -eq 0 ]; then
  echo "ERROR: ip-ranges.json has no CLOUDFRONT_ORIGIN_FACING prefixes" >&2
  exit 1
fi

mv "$tmp" "$out"
