#!/usr/bin/env bash
#
# Block incoming traffic from the AS network blacklists (RKN, VK, ...).
# Idempotent: safe to run repeatedly (e.g. from crontab) to refresh the lists.

set -euo pipefail

BASE_URL="https://raw.githubusercontent.com/C24Be/AS_Network_List/main/blacklists_nftables"
BLACKLIST_FILE="blacklist.nft"   # contains both blacklist_v4 and blacklist_v6 sets
NFT_FAMILY="inet"
NFT_TABLE="filter"
NFT_CHAIN="input"
RULE_TAG="as_blacklist"          # comment used to find our own rules

WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT

SUDO=""
if [[ ${EUID} -ne 0 ]]; then
    SUDO="sudo"
fi

# Download the list into the file name that is used later
echo "Updating AS Network Blocklists..."
wget -q -O "${WORKDIR}/${BLACKLIST_FILE}" "${BASE_URL}/${BLACKLIST_FILE}"
if [[ ! -s "${WORKDIR}/${BLACKLIST_FILE}" ]]; then
    echo "Error: downloaded ${BLACKLIST_FILE} is empty" >&2
    exit 1
fi

# Make sure table, sets and chain exist (no-op if already present)
${SUDO} nft add table "${NFT_FAMILY}" "${NFT_TABLE}"
${SUDO} nft add set "${NFT_FAMILY}" "${NFT_TABLE}" blacklist_v4 '{ type ipv4_addr; flags interval; }'
${SUDO} nft add set "${NFT_FAMILY}" "${NFT_TABLE}" blacklist_v6 '{ type ipv6_addr; flags interval; }'
${SUDO} nft add chain "${NFT_FAMILY}" "${NFT_TABLE}" "${NFT_CHAIN}" \
    '{ type filter hook input priority 0; policy accept; }'

# Remove rules added by previous runs
while read -r handle; do
    ${SUDO} nft delete rule "${NFT_FAMILY}" "${NFT_TABLE}" "${NFT_CHAIN}" handle "${handle}"
done < <(${SUDO} nft -a list chain "${NFT_FAMILY}" "${NFT_TABLE}" "${NFT_CHAIN}" \
    | sed -n "s/.*comment \"${RULE_TAG}\".*# handle \([0-9]\+\)\$/\1/p")

# Replace set contents atomically in a single transaction: stale networks are dropped
{
    echo "flush set ${NFT_FAMILY} ${NFT_TABLE} blacklist_v4"
    echo "flush set ${NFT_FAMILY} ${NFT_TABLE} blacklist_v6"
    cat "${WORKDIR}/${BLACKLIST_FILE}"
} > "${WORKDIR}/apply.nft"
${SUDO} nft -f "${WORKDIR}/apply.nft"

# Protect VM from incoming blacklist sources
${SUDO} nft add rule "${NFT_FAMILY}" "${NFT_TABLE}" "${NFT_CHAIN}" \
    ip saddr @blacklist_v4 counter reject comment "\"${RULE_TAG}\""
${SUDO} nft add rule "${NFT_FAMILY}" "${NFT_TABLE}" "${NFT_CHAIN}" \
    ip6 saddr @blacklist_v6 counter reject comment "\"${RULE_TAG}\""

echo "Done."
