#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-run}"
if [[ "$MODE" != "run" && "$MODE" != "--record-baseline" ]]; then
  echo "usage: $0 [--record-baseline]" >&2
  exit 2
fi

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RESULT_DIRECTORY="$PROJECT_ROOT/build/PerformanceResults"
BASELINE_PATH="$PROJECT_ROOT/script/baselines/subscription-analytics.json"
RESULT_PATH="$RESULT_DIRECTORY/$(date +%Y%m%d-%H%M%S)-$$.xcresult"
METRICS_PATH="${RESULT_PATH%.xcresult}-metrics.json"
ARCHITECTURE="$(uname -m)"
OS_VERSION="$(sw_vers -productVersion)"
XCODE_BUILD="$(xcodebuild -version | awk '/Build version/ { print $3}')"
SUBSCRIPTION_TEST="SubscriptionPerformanceTests/testThousandSubscriptionAnalyticsPerformance()"
PAYMENT_TEST="SubscriptionPerformanceTests/testTenThousandPaymentReportPerformance()"

mkdir -p "$RESULT_DIRECTORY"

set +e
xcodebuild -quiet \
  -project "$PROJECT_ROOT/Periodic.xcodeproj" \
  -scheme Periodic \
  -configuration Release \
  -destination "platform=macOS,arch=$ARCHITECTURE" \
  -derivedDataPath "$PROJECT_ROOT/build/DerivedData-Performance" \
  -resultBundlePath "$RESULT_PATH" \
  -parallel-testing-enabled NO \
  -enableCodeCoverage NO \
  -only-testing:PeriodicTests/SubscriptionPerformanceTests/testThousandSubscriptionAnalyticsPerformance \
  -only-testing:PeriodicTests/SubscriptionPerformanceTests/testTenThousandPaymentReportPerformance \
  ENABLE_TESTABILITY=YES \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS=TEST_SUPPORT \
  ENABLE_HARDENED_RUNTIME=NO \
  ONLY_ACTIVE_ARCH=YES \
  CODE_SIGN_IDENTITY=- \
  DEVELOPMENT_TEAM= \
  test
TEST_STATUS=$?
set -e

echo "Performance results: $RESULT_PATH"
if [[ $TEST_STATUS -ne 0 ]]; then
  exit "$TEST_STATUS"
fi

xcrun xcresulttool get test-results metrics --path "$RESULT_PATH" > "$METRICS_PATH"

metric_average() {
  local test_identifier="$1"
  local metric_identifier="$2"
  jq -er --arg test_identifier "$test_identifier" --arg metric_identifier "$metric_identifier" '
    [
      .[]
      | select(.testIdentifier == $test_identifier)
      | .testRuns[]
      | .metrics[]
      | select(.identifier == $metric_identifier)
      | .measurements[]
    ]
    | if length == 0
      then error("missing metric: " + $test_identifier + " / " + $metric_identifier)
      else add / length
      end
  ' "$METRICS_PATH"
}

SUBSCRIPTION_CLOCK="$(metric_average "$SUBSCRIPTION_TEST" com.apple.dt.XCTMetric_Clock.time.monotonic)"
SUBSCRIPTION_INSTRUCTIONS="$(metric_average "$SUBSCRIPTION_TEST" com.apple.dt.XCTMetric_CPU.instructions_retired)"
PAYMENT_CLOCK="$(metric_average "$PAYMENT_TEST" com.apple.dt.XCTMetric_Clock.time.monotonic)"
PAYMENT_INSTRUCTIONS="$(metric_average "$PAYMENT_TEST" com.apple.dt.XCTMetric_CPU.instructions_retired)"

record_baseline() {
  local baseline_directory
  local temporary_path
  baseline_directory="$(dirname "$BASELINE_PATH")"
  mkdir -p "$baseline_directory"
  temporary_path="$(mktemp "$baseline_directory/.subscription-analytics.XXXXXX")"
  jq -n \
    --arg architecture "$ARCHITECTURE" \
    --arg operatingSystem "$OS_VERSION" \
    --arg xcodeBuild "$XCODE_BUILD" \
    --argjson subscriptionClock "$SUBSCRIPTION_CLOCK" \
    --argjson subscriptionInstructions "$SUBSCRIPTION_INSTRUCTIONS" \
    --argjson paymentClock "$PAYMENT_CLOCK" \
    --argjson paymentInstructions "$PAYMENT_INSTRUCTIONS" \
    '{
      schemaVersion: 2,
      configuration: "Release",
      environment: {
        architecture: $architecture,
        operatingSystem: $operatingSystem,
        xcodeBuild: $xcodeBuild
      },
      tests: {
        subscriptionAnalytics: {
          testIdentifier: "SubscriptionPerformanceTests/testThousandSubscriptionAnalyticsPerformance()",
          metrics: {
            clockMonotonicSeconds: { average: $subscriptionClock, maximumRegressionPercent: 25 },
            cpuInstructionsRetiredKiloInstructions: { average: $subscriptionInstructions, maximumRegressionPercent: 15 }
          }
        },
        paymentReport: {
          testIdentifier: "SubscriptionPerformanceTests/testTenThousandPaymentReportPerformance()",
          metrics: {
            clockMonotonicSeconds: { average: $paymentClock, maximumRegressionPercent: 25 },
            cpuInstructionsRetiredKiloInstructions: { average: $paymentInstructions, maximumRegressionPercent: 15 }
          }
        }
      }
    }' > "$temporary_path"
  mv "$temporary_path" "$BASELINE_PATH"
  echo "Recorded performance baseline: $BASELINE_PATH"
}

if [[ "$MODE" == "--record-baseline" ]]; then
  record_baseline
  exit 0
fi

if [[ ! -f "$BASELINE_PATH" ]]; then
  echo "缺少性能基线。确认结果后运行 $0 --record-baseline。" >&2
  exit 2
fi

BASELINE_ARCHITECTURE="$(jq -er '.environment.architecture' "$BASELINE_PATH")"
BASELINE_OS_VERSION="$(jq -er '.environment.operatingSystem' "$BASELINE_PATH")"
BASELINE_XCODE_BUILD="$(jq -er '.environment.xcodeBuild' "$BASELINE_PATH")"
if [[ "$ARCHITECTURE" != "$BASELINE_ARCHITECTURE" \
  || "$OS_VERSION" != "$BASELINE_OS_VERSION" \
  || "$XCODE_BUILD" != "$BASELINE_XCODE_BUILD" ]]; then
  echo "当前环境与性能基线不一致，不能直接比较。" >&2
  echo "Current:  $ARCHITECTURE / macOS $OS_VERSION / Xcode $XCODE_BUILD" >&2
  echo "Baseline: $BASELINE_ARCHITECTURE / macOS $BASELINE_OS_VERSION / Xcode $BASELINE_XCODE_BUILD" >&2
  echo "确认新环境结果后运行 $0 --record-baseline。" >&2
  exit 2
fi

check_metric() {
  local label="$1"
  local current="$2"
  local test_key="$3"
  local metric_key="$4"
  local baseline
  local regression_percent
  local limit

  baseline="$(jq -er ".tests.$test_key.metrics.$metric_key.average" "$BASELINE_PATH")"
  regression_percent="$(jq -er ".tests.$test_key.metrics.$metric_key.maximumRegressionPercent" "$BASELINE_PATH")"
  limit="$(awk -v baseline="$baseline" -v percent="$regression_percent" 'BEGIN { printf "%.12f", baseline * (1 + percent / 100) }')"

  printf '%s: current %.6f, baseline %.6f, limit %.6f\n' "$label" "$current" "$baseline" "$limit"
  awk -v current="$current" -v limit="$limit" 'BEGIN { exit !(current <= limit) }'
}

FAILED=0
if ! check_metric "Subscription clock seconds" "$SUBSCRIPTION_CLOCK" subscriptionAnalytics clockMonotonicSeconds; then FAILED=1; fi
if ! check_metric "Subscription CPU retired kI" "$SUBSCRIPTION_INSTRUCTIONS" subscriptionAnalytics cpuInstructionsRetiredKiloInstructions; then FAILED=1; fi
if ! check_metric "Payment report clock seconds" "$PAYMENT_CLOCK" paymentReport clockMonotonicSeconds; then FAILED=1; fi
if ! check_metric "Payment report CPU retired kI" "$PAYMENT_INSTRUCTIONS" paymentReport cpuInstructionsRetiredKiloInstructions; then FAILED=1; fi

if [[ $FAILED -ne 0 ]]; then
  echo "Performance regression exceeded the recorded tolerance." >&2
  exit 1
fi

echo "Performance baseline check passed."
