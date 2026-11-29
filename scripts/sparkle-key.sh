#!/bin/zsh
# One time: makes the Sparkle key that signs Glide updates, stores it in OpenBao at apps/glide-release
# (SPARKLE_ED_KEY), deletes it from the login keychain, and prints the public key for SUPublicEDKey in project.yml.
# Takes one Touch ID tap for the OpenBao root token. Losing the key means installed copies can't take updates.
# Run after a build has fetched Sparkle (build/dd/SourcePackages).
set -euo pipefail
cd "${0:A:h}/.."
infra=${INFRA:-$PWD/../../platform/infra}
bin=build/dd/SourcePackages/artifacts/sparkle/Sparkle/bin
account=glide-release

"$infra/scripts/bao-root-token.sh"
trap '"$infra/scripts/bao-root-token.sh" --revoke' EXIT
if "$infra/scripts/trust-bao" kv get -mount=apps glide-release >/dev/null 2>&1; then
  echo "apps/glide-release already exists in OpenBao; not replacing it." >&2; exit 1
fi
"$bin/generate_keys" --account $account >/dev/null
public=$("$bin/generate_keys" --account $account -p)
security find-generic-password -s https://sparkle-project.org -a $account -w | jq -Rn '{SPARKLE_ED_KEY: input}' |
  "$infra/scripts/trust-bao" kv put -mount=apps glide-release - >/dev/null
# Only drop the keychain copy once OpenBao gives back the same key.
[[ "$("$infra/scripts/trust-bao" kv get -mount=apps -field=SPARKLE_ED_KEY glide-release)" == \
   "$(security find-generic-password -s https://sparkle-project.org -a $account -w)" ]]
security delete-generic-password -s https://sparkle-project.org -a $account >/dev/null
echo "Stored in OpenBao at apps/glide-release. SUPublicEDKey: $public"
