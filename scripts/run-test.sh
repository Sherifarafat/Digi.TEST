#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Cross-platform Apache JMeter Runner (Linux / macOS / CI-CD)
# Usage:
#   ./scripts/run-test.sh --suite digination-browse --env digination --profile smoke
#   ./scripts/run-test.sh --suite digination-full --env digination --profile load --monitoring
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

SUITE="digination-browse"
ENV_NAME="digination"
PROFILE="smoke"
THREADS=""
RAMPUP=""
DURATION=""
UPLOAD_FILE=""
AUDIT_MAX_ITEMS=""
SKIP_METADATA="false"
ENABLE_MONITORING="false"
SKIP_SLA="false"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --suite)           SUITE="$2"; shift 2 ;;
    --env)             ENV_NAME="$2"; shift 2 ;;
    --profile)         PROFILE="$2"; shift 2 ;;
    --threads)         THREADS="$2"; shift 2 ;;
    --rampup)          RAMPUP="$2"; shift 2 ;;
    --duration)        DURATION="$2"; shift 2 ;;
    --upload-file)     UPLOAD_FILE="$2"; shift 2 ;;
    --audit-max-items) AUDIT_MAX_ITEMS="$2"; shift 2 ;;
    --skip-metadata)   SKIP_METADATA="true"; shift ;;
    --monitoring)      ENABLE_MONITORING="true"; shift ;;
    --skip-sla)        SKIP_SLA="true"; shift ;;
    *)                 echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

# Resolve JMeter binary
if [[ -x "${PROJECT_ROOT}/.tools/jmeter/bin/jmeter" ]]; then
  JMETER_BIN="${PROJECT_ROOT}/.tools/jmeter/bin/jmeter"
elif command -v jmeter >/dev/null 2>&1; then
  JMETER_BIN="$(command -v jmeter)"
else
  echo "ERROR: Apache JMeter not found in .tools/jmeter or PATH." >&2
  exit 1
fi

# Resolve test plan
case "${SUITE}" in
  digination-browse)   TEST_PLAN="${PROJECT_ROOT}/tests/digination/digination-ecm-browse.jmx" ;;
  digination-upload)   TEST_PLAN="${PROJECT_ROOT}/tests/digination/digination-ecm-upload-download.jmx" ;;
  digination-admin)    TEST_PLAN="${PROJECT_ROOT}/tests/digination/digination-admin-load.jmx" ;;
  digination-doctypes) TEST_PLAN="${PROJECT_ROOT}/tests/digination/digination-document-types.jmx" ;;
  digination-full)     TEST_PLAN="${PROJECT_ROOT}/tests/digination/digination-full-suite.jmx" ;;
  rest)              TEST_PLAN="${PROJECT_ROOT}/tests/api/rest-api-load.jmx" ;;
  graphql)           TEST_PLAN="${PROJECT_ROOT}/tests/api/graphql-api-load.jmx" ;;
  web)               TEST_PLAN="${PROJECT_ROOT}/tests/web/web-ui-flow.jmx" ;;
  webdriver)         TEST_PLAN="${PROJECT_ROOT}/tests/web/webdriver-browser-flow.jmx" ;;
  *)
    if [[ -f "${SUITE}" ]]; then
      TEST_PLAN="${SUITE}"
      SUITE="$(basename "${SUITE}" .jmx)"
    else
      echo "ERROR: Unknown suite '${SUITE}'." >&2
      exit 1
    fi
    ;;
esac

TIMESTAMP="$(date +%Y%m%d_%H%M%S)"
RUN_ID="${SUITE}_${ENV_NAME}_${PROFILE}_${TIMESTAMP}"
RESULTS_DIR="${PROJECT_ROOT}/results/${RUN_ID}"
REPORT_DIR="${PROJECT_ROOT}/reports/${RUN_ID}"
LOGS_DIR="${PROJECT_ROOT}/logs"

mkdir -p "${RESULTS_DIR}" "${PROJECT_ROOT}/reports" "${LOGS_DIR}"
JTL_FILE="${RESULTS_DIR}/results.jtl"
LOG_FILE="${LOGS_DIR}/${RUN_ID}.log"

EFFECTIVE_PLAN="${TEST_PLAN}"
if [[ "${ENABLE_MONITORING}" == "true" ]]; then
  EFFECTIVE_PLAN="${RESULTS_DIR}/effective-plan.jmx"
  sed 's/testname="InfluxDB v2 Backend Listener" enabled="false"/testname="InfluxDB v2 Backend Listener" enabled="true"/g' \
    "${TEST_PLAN}" > "${EFFECTIVE_PLAN}"
fi

EXTRA_ARGS=()
[[ -n "${THREADS}" ]]         && EXTRA_ARGS+=("-Jthreads=${THREADS}")
[[ -n "${RAMPUP}" ]]          && EXTRA_ARGS+=("-Jrampup=${RAMPUP}")
[[ -n "${DURATION}" ]]        && EXTRA_ARGS+=("-Jduration=${DURATION}")
[[ -n "${UPLOAD_FILE}" ]]     && EXTRA_ARGS+=("-Jupload.sample.file=${UPLOAD_FILE}")
[[ -n "${AUDIT_MAX_ITEMS}" ]] && EXTRA_ARGS+=("-Jaudit.max.items=${AUDIT_MAX_ITEMS}")
[[ "${SKIP_METADATA}" == "true" ]] && EXTRA_ARGS+=("-Jinclude.metadata=false")
[[ -n "${API_AUTH_TOKEN:-}" ]]      && EXTRA_ARGS+=("-Jauth.token=${API_AUTH_TOKEN}")
[[ -n "${INFLUXDB_INIT_TOKEN:-}" ]] && EXTRA_ARGS+=("-Jinfluxdb.token=${INFLUXDB_INIT_TOKEN}")

export HEAP="${HEAP:--Xms1g -Xmx2g -XX:MaxMetaspaceSize=256m}"

echo "============================================================"
echo " Running JMeter: ${RUN_ID}"
echo " Test Plan : ${TEST_PLAN}"
echo " Report Dir: ${REPORT_DIR}"
echo "============================================================"

"${JMETER_BIN}" -n \
  -t "${EFFECTIVE_PLAN}" \
  -q "${PROJECT_ROOT}/config/user.properties" \
  -q "${PROJECT_ROOT}/config/environments/${ENV_NAME}.properties" \
  -q "${PROJECT_ROOT}/config/profiles/${PROFILE}.properties" \
  -l "${JTL_FILE}" \
  -j "${LOG_FILE}" \
  -e -o "${REPORT_DIR}" \
  "-Jdata.dir=${PROJECT_ROOT}/data" \
  "-Jenv=${ENV_NAME}" \
  "-Jprofile=${PROFILE}" \
  "-Jtest.title=${RUN_ID}" \
  "${EXTRA_ARGS[@]}"

if [[ "${SKIP_SLA}" != "true" ]] && command -v python3 >/dev/null 2>&1; then
  python3 "${SCRIPT_DIR}/check-sla.py" \
    --jtl "${JTL_FILE}" \
    --config "${PROJECT_ROOT}/config/sla-thresholds.json" \
    --profile "${PROFILE}"
fi
