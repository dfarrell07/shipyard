#!/usr/bin/env bash
# Run CVE fix script unit tests inside dapper
set -e
"${SCRIPTS_DIR}"/../../scripts/cve/test-lib.sh
