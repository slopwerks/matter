//! Privacy-safe timings for search work; never records keywords or event IDs.

use std::{collections::BTreeMap, time::Instant};

use serde::Serialize;

pub(super) fn start() -> Option<Instant> {
    cfg!(feature = "diagnostic-logging").then(Instant::now)
}

pub(super) fn elapsed_us(started: Option<Instant>) -> u64 {
    started.map_or(0, |start| {
        start.elapsed().as_micros().min(u64::MAX as u128) as u64
    })
}

#[derive(Clone, Debug, Serialize)]
pub(super) struct SearchReport {
    pub(super) operation: &'static str,
    pub(super) room_scoped: bool,
    pub(super) total_us: u64,
    pub(super) phases_us: BTreeMap<&'static str, u64>,
    pub(super) counts: BTreeMap<&'static str, usize>,
}

pub(super) struct SearchMetrics {
    report: Option<(Instant, SearchReport)>,
}

impl SearchMetrics {
    pub(super) fn new(operation: &'static str, room_scoped: bool) -> Self {
        Self {
            report: cfg!(feature = "diagnostic-logging").then(|| {
                (
                    Instant::now(),
                    SearchReport {
                        operation,
                        room_scoped,
                        total_us: 0,
                        phases_us: BTreeMap::new(),
                        counts: BTreeMap::new(),
                    },
                )
            }),
        }
    }

    pub(super) fn phase(&mut self, name: &'static str, started: Option<Instant>) {
        let Some((_, report)) = self.report.as_mut() else {
            return;
        };
        let elapsed = elapsed_us(started);
        *report.phases_us.entry(name).or_default() += elapsed;
    }

    pub(super) fn accumulated_us(&mut self, name: &'static str, elapsed: u64) {
        let Some((_, report)) = self.report.as_mut() else {
            return;
        };
        *report.phases_us.entry(name).or_default() += elapsed;
    }

    pub(super) fn count(&mut self, name: &'static str, count: usize) {
        let Some((_, report)) = self.report.as_mut() else {
            return;
        };
        *report.counts.entry(name).or_default() += count;
    }
}

impl Drop for SearchMetrics {
    fn drop(&mut self) {
        let Some((started, report)) = self.report.as_mut() else {
            return;
        };
        report.total_us = started.elapsed().as_micros().min(u64::MAX as u128) as u64;
        if let Ok(json) = serde_json::to_string(report) {
            super::app_log("debug", "search_perf", json);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn search_metrics_are_only_collected_when_enabled() {
        let mut metrics = SearchMetrics::new("test", false);
        metrics.phase("lookup", start());
        assert_eq!(start().is_some(), cfg!(feature = "diagnostic-logging"));
        metrics.accumulated_us("lookup", 12);
        metrics.count("hits", 3);
        if cfg!(feature = "diagnostic-logging") {
            let (_, report) = metrics.report.as_ref().expect("diagnostics enabled");
            assert!(report.phases_us["lookup"] >= 12);
            assert_eq!(report.counts["hits"], 3);
        } else {
            assert!(
                metrics.report.is_none(),
                "normal searches must not collect a report"
            );
        }
    }
}
