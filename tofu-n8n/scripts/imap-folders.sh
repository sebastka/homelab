#!/bin/sh
set -eu

# imap-folders.sh: the folders of an IMAP mailbox from a root folder down, for an `external` data
# source. Reads {"host": "...", "root": "INBOX/Travels"} on stdin and prints
# {"folders": "<JSON array of names>"}: the root, then every selectable folder below it.
#
# The login comes from the environment (TF_VAR_imap_user, TF_VAR_imap_password, exported by
# .envrc): tofu cannot pass the write-only variables to a data source. Any failure fails the plan,
# rather than returning fewer folders, which would remove their triggers.

main()
{
    query=$(cat)
    host=$(printf -- '%s' "$query" | jq -er '.host')
    root=$(printf -- '%s' "$query" | jq -er '.root')

    : "${TF_VAR_imap_user:?not set: run from tofu-n8n/ with direnv allowed}"
    : "${TF_VAR_imap_password:?not set: run from tofu-n8n/ with direnv allowed}"

    netrc=$(mktemp)
    trap 'rm -f -- "$netrc"' EXIT INT TERM
    chmod 600 "$netrc"
    printf -- 'machine %s login %s password %s\n' "$host" "$TF_VAR_imap_user" "$TF_VAR_imap_password" >"$netrc"

    # LIST lines: * LIST (<flags>) "<delimiter>" <name>, the name quoted when it needs to be.
    curl --silent --show-error --fail --netrc-file "$netrc" "imaps://$host/" -X "LIST \"\" \"$root*\"" |
        tr -d '\r' |
        jq -R -s -c --arg root "$root" '
            [ split("\n")[]
              | capture("^\\* LIST \\((?<flags>[^)]*)\\) \"(?<delim>[^\"]*)\" (?<name>.+)$")
              | select(.flags | test("\\\\Noselect"; "i") | not)
              | .name |= (if startswith("\"") then .[1:-1] | gsub("\\\\(?<c>.)"; .c) else . end)
              | select(.name == $root or (.delim as $d | .name | startswith($root + $d)))
              | .name ]
            | if index($root) == null then error("\($root): no such folder") else . end
            | (["\($root)"] + (map(select(. != $root)) | sort))
            | {folders: tojson}'
}

main "$@"
