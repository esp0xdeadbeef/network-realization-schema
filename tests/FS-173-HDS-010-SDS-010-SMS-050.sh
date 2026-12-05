#!/usr/bin/env bash
# GAMP-ID: FS-173-HDS-010-SDS-010-SMS-050
# GAMP-SCOPE: software-module-test
#
# SPEC:   GAMP/SMS/FS-173-HDS-010-SDS-010-SMS-050.md
# OWNER:  network-realization-schema
# MODULE: the schema row of the FS-173 layer boundary contract
#
# positive   the valid bundle validates to the same identity
# negative 1 a raw CPM shape is rejected with NR_SCHEMA_SHAPE_INVALID
# negative 2 a semantic rewrite with the stamp kept is rejected with
#            NR_ARTIFACT_DIGEST_MISMATCH
# negative 3 an unknown schema revision is rejected with NR_SCHEMA_UNKNOWN
set -euo pipefail

repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
tmp_dir="$(mktemp -d)"
trap 'rm -rf "${tmp_dir}"' EXIT

fail() {
  printf 'FAIL realization-schema-boundary: %s\n' "$*" >&2
  exit 1
}

report="${tmp_dir}/report.json"
if ! SCHEMA_REPO="${repo_root}" nix eval --no-write-lock-file --impure --json --expr '
  let
    f = builtins.getFlake ("path:" + builtins.getEnv "SCHEMA_REPO");
    schema = f.lib;
    bundle = import (builtins.getEnv "SCHEMA_REPO" + "/examples/valid-bundle.nix") { inherit schema; };
    validated = schema.validateBundleWith { inherit bundle; expectedIdentity = bundle.bundleIdentity; };
  in
  {
    recomputedIdentityMatches = schema.computeBundleIdentity bundle == bundle.bundleIdentity;
    validatedIdentityMatches = (validated.bundleIdentity or bundle.bundleIdentity) == bundle.bundleIdentity;
    schemaSetIdentity = schema.schemaSetIdentity;
  }
' >"${report}" 2>"${tmp_dir}/positive.err"; then
  fail "the valid bundle did not validate:
$(cat "${tmp_dir}/positive.err")"
fi

jq -e '.recomputedIdentityMatches and .validatedIdentityMatches' "${report}" >/dev/null \
  || fail "validation did not return the identity the bundle carries"
jq -e '(.schemaSetIdentity | length) > 0' "${report}" >/dev/null \
  || fail "the schema set identity is empty, so a consumer cannot decide its pin"

run_negative() {
  local mutation="$1"
  local expected="$2"
  local name="$3"
  local out="${tmp_dir}/${name}.out"
  local err="${tmp_dir}/${name}.err"

  set +e
  SCHEMA_REPO="${repo_root}" SCHEMA_MUTATION="${mutation}" nix eval --no-write-lock-file --impure --json --expr '
    let
      f = builtins.getFlake ("path:" + builtins.getEnv "SCHEMA_REPO");
      schema = f.lib;
      valid = import (builtins.getEnv "SCHEMA_REPO" + "/examples/valid-bundle.nix") { inherit schema; };
      input = {
        raw-cpm = { control_plane_model = { }; };
        semantic-rewrite = valid // {
          sources = valid.sources // {
            cpm = valid.sources.cpm // { identity = "rewritten-cpm"; };
          };
        };
        unknown-revision = valid // { schemaRevision = "999"; };
      }.${builtins.getEnv "SCHEMA_MUTATION"};
      validated = schema.validateBundle input;
    in
    builtins.deepSeq validated true
  ' >"${out}" 2>"${err}"
  local rc=$?
  set -e

  ((rc != 0)) || fail "${name}: the invalid input validated instead of failing"
  grep -Fq "${expected}" "${err}" || fail "${name}: the rejection did not carry ${expected}
$(cat "${err}")"
}

run_negative raw-cpm NR_SCHEMA_SHAPE_INVALID raw-cpm
run_negative semantic-rewrite NR_ARTIFACT_DIGEST_MISMATCH semantic-rewrite
run_negative unknown-revision NR_SCHEMA_UNKNOWN unknown-revision

if ! SCHEMA_REPO="${repo_root}" nix eval --no-write-lock-file --impure --json --expr '
  let
    f = builtins.getFlake ("path:" + builtins.getEnv "SCHEMA_REPO");
    schema = f.lib;
    bundle = import (builtins.getEnv "SCHEMA_REPO" + "/examples/valid-bundle.nix") { inherit schema; };
  in
  builtins.deepSeq (schema.validateBundle bundle) true
' >"${tmp_dir}/recovery.out" 2>"${tmp_dir}/recovery.err"; then
  fail "restoring the original bundle did not validate:
$(cat "${tmp_dir}/recovery.err")"
fi

echo "PASS realization-schema-boundary"
