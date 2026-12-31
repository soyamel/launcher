# Spark regression policy

Run `Tests/regression.sh` after each change set and before pushing or publishing a release. Run it from the repository root on an unlocked macOS desktop. One complete run on the final changes covers both push and release.

Always include the optimized stress test in that run. It exercises 10,000 command updates and 625 file watcher cycles. Report the suite totals, p99 dispatch latency, memory footprint and open descriptor counts. If a suite fails, fix the cause and rerun. If the environment prevents a check, clearly report what remains unverified.

Keep destructive system commands and outbound messages isolated in tests. The separate live Chrome test sends a real Google search and requires an idle desktop. Report its result separately from the local suite.
